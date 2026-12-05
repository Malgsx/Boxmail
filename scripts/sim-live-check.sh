#!/bin/zsh
# The app in the iPhone simulator against a real Inbox service on a throwaway TEST profile.
# The UI test pairs with a fresh link and reads, opens, marks done and undoes; meanwhile this
# script watches the service itself (curl with the local secret: no code shared with the app)
# and writes both sides to evidence/sim-live-<UTC>.log. Secrets and codes are never logged.
set -u
R="${0:A:h:h}"; U="$R/upstream"; P="$R/.lab/profile"; PORT=49790
CTL="$U/target/debug/inboxctl"; SIM="${BOXMAIL_SIM:-Box Mail iPhone}"
STAMP=$(date -u +%Y%m%dT%H%M%SZ); LOG="$R/evidence/sim-live-$STAMP.log"; mkdir -p "$R/evidence" "$R/.lab"
say() { print -r -- "$@" | tee -a "$LOG"; }

[[ "$P" == */.lab/profile ]] || { echo "refusing: not the test profile"; exit 2; }
if ! [[ "$("$CTL" --profile "$P" service status 2>/dev/null)" == running* ]]; then
  (cd "$R/.lab" && INBOX_PROFILE="$P" INBOX_DEMO=1 INBOX_TEST_SERVICE_PORT=$PORT nohup "$U/target/debug/inbox" --serve > serve.out 2>&1 &)
  for i in {1..40}; do [[ "$("$CTL" --profile "$P" service status 2>/dev/null)" == running* ]] && break; sleep 0.5; done
fi
say "upstream commit: $(git -C "$U" rev-parse HEAD)"
STATUS=$("$CTL" --profile "$P" service status 2>/dev/null); say "service: ${STATUS%%$'\n'*}"
say "xcode: $(xcodebuild -version | tr '\n' ' ')  simulator: $SIM"

inbox() { python3 - "$P/service.json" <<'PY'
import json,sys,urllib.request
r=json.load(open(sys.argv[1]))
def get(path,body=None):
    q=urllib.request.Request(r["url"]+path,data=body and json.dumps(body).encode(),headers={"Authorization":"Bearer "+r["secret"],"Content-Type":"application/json"})
    return json.load(urllib.request.urlopen(q,timeout=5))
d=get("/api/command",{"command":"Directory"})["answer"]["Directory"]
try:
    dv=get("/api/devices"); dv=dv.get("devices",dv) if isinstance(dv,dict) else dv
    n=len([x for x in dv if not x.get("removed_ms")])
except Exception as e: n="?"
print(f'inbox total={d["inbox"]["total"]} unread={d["inbox"]["unread"]} devices={n}')
PY
}
BEFORE=$(inbox); say "service before: $BEFORE"

LINK=$("$CTL" --profile "$P" pair 2>/dev/null | grep -Eo 'https?://[^ ]+/auth/connect/[A-Za-z0-9_-]+' | head -1)
[[ -n "$LINK" ]] || { say "FAIL no pairing link"; exit 1; }
say "pairing link: ${LINK%/*}/<code redacted, ${#LINK##*/} chars>"

# The watcher: the service's own counts, five times a second, each change with its time.
W=""
T=""
cleanup() {
  [[ -n "$W" ]] && kill "$W" 2>/dev/null || true
  [[ -n "$T" ]] && rm -rf "$T" || true
  rm -f "$LOG.watch"
}
trap cleanup EXIT INT TERM

( last=""; while :; do now=$(inbox 2>/dev/null); [[ -n "$now" && "$now" != "$last" ]] && { ts=$(python3 -c 'import time; print(f"{time.time():.3f}")'); print -r -- "service $ts: $now" >> "$LOG.watch"; last="$now"; }; sleep 0.2; done ) &
W=$!
rm -rf "$R/.live.xcresult"
(cd "$R/App" && xcodegen generate >/dev/null && TEST_RUNNER_BOXMAIL_PAIRING_LINK="$LINK" xcodebuild test -project BoxMail.xcodeproj -scheme BoxMail \
  -destination "name=$SIM" -derivedDataPath "$R/.dd" -resultBundlePath "$R/.live.xcresult" \
  -only-testing:BoxMailUITests/LiveFlowTests CODE_SIGNING_ALLOWED=NO) > "$R/.lab/sim-live-xcodebuild.log" 2>&1
RC=$?
sleep 1; kill $W 2>/dev/null
say "--- app side (UI test in the simulator) ---"
grep -E "^LIVE |Test Case .*(passed|failed|skipped)|error: |TEST (SUCCEEDED|FAILED)" "$R/.lab/sim-live-xcodebuild.log" | sed -E 's#/auth/connect/[A-Za-z0-9_-]+#/auth/connect/<redacted>#g' | tee -a "$LOG"
say "--- service side (curl, local secret; independent of the app) ---"
cat "$LOG.watch" | tee -a "$LOG"; 
AFTER=$(inbox); say "service after: $AFTER"

# Screenshots out of the result bundle.
D="$R/evidence/sim-live-$STAMP"; T=$(mktemp -d); mkdir -p "$D"
xcrun xcresulttool export attachments --path "$R/.live.xcresult" --output-path "$T" >/dev/null 2>&1
python3 - "$T" "$D" <<'PY'
import json,shutil,sys,os
t,d=sys.argv[1:]
for x in json.load(open(os.path.join(t,"manifest.json"))):
    for a in x["attachments"]:
        shutil.copy(os.path.join(t,a["exportedFileName"]),os.path.join(d,a["suggestedHumanReadableName"].split("_0_")[0]+".png"))
PY
rm -rf "$T"

ok=1
[[ $RC -eq 0 ]] && grep -q "TEST SUCCEEDED" "$R/.lab/sim-live-xcodebuild.log" && ! grep -Eq "Test Case .* skipped" "$R/.lab/sim-live-xcodebuild.log" || ok=0
# The service must have shown one fewer in the inbox while the row was done, and be back after.
T0=${${BEFORE#*total=}%% *}; grep -q "total=$((T0-1)) " "$LOG.watch" || ok=0
[[ "${AFTER% devices*}" == "${BEFORE% devices*}" ]] || ok=0
D0=${BEFORE##*devices=}; D1=${AFTER##*devices=}
say "devices known to the service: $D0 -> $D1 (the simulator paired as a new device)"
rm -f "$LOG.watch"
if [[ $ok -eq 1 ]]; then say "RESULT: PASS  (inbox $T0 -> $((T0-1)) -> $T0 seen by the service; mailbox left as found)"; else say "RESULT: FAIL"; exit 1; fi
