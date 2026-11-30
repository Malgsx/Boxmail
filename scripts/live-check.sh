#!/bin/bash
set -euo pipefail
unset CDPATH
root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
exec python3 - "$root" <<'PY'
import base64
from collections import Counter
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shlex
import subprocess
import sys
import tempfile
import time
import uuid

root = Path(sys.argv[1])
lab = root / ".lab"
profile = lab / "profile"
upstream = root / "upstream"
server = upstream / "target/debug/inbox"
ctl = upstream / "target/debug/inboxctl"
scratch = lab / "build-live"
product = scratch / "debug/LiveCheck"
store = profile / "service.json"
base = "http://127.0.0.1:49790"
stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
device = f"Box Mail LiveCheck {stamp}"
draft_id = str(uuid.uuid4())
draft_body = "LiveCheck synthetic reply — draft only."
# Also prevent environment-configured proxies from taking Swift URLSession traffic off host.
for key in tuple(os.environ):
    if key.lower().endswith("_proxy") or key == "INBOX_PROFILE":
        del os.environ[key]
os.environ["NO_PROXY"] = "127.0.0.1"
os.umask(0o077)
evidence = root / "evidence"
evidence.mkdir(exist_ok=True)
log_path = evidence / f"live-check-{stamp}.log"
log = log_path.open("x", encoding="utf-8")
tally = Counter()
secrets = set()
secret = None
target = None
baseline = None
baseline_devices = None
baseline_drafts = None
state = None
paired_attempted = False
draft_attempted = False
provider_process = None
provider_name = f"LiveCheck {stamp}"
provider_account = None
provider_client_config = None
baseline_clients = None
baseline_secret_files = None

def emit(line):
    for value in secrets:
        line = line.replace(value, "[redacted]")
    print(line, flush=True)
    print(line, file=log, flush=True)
    match = re.match(r"^(PASS|FAIL|SKIPPED) ", line)
    if match:
        tally[match[1]] += 1

class CheckError(Exception):
    pass

def need(condition, message):
    if not condition:
        raise CheckError(message)

def run(args, *, display=None, stdin=None, timeout=30, required=True, env=None):
    emit("$ " + shlex.join(str(word) for word in (args if display is None else display)))
    result = subprocess.run(args, input=stdin, text=True, capture_output=True, timeout=timeout, cwd=root, env=env)
    if required and result.returncode != 0:
        raise CheckError(f"command exited {result.returncode}; see preceding redacted invocation")
    return result

def http(method, path, *, body=None, bearer=None, expected=200, label=None):
    credential = secret if bearer is None else bearer
    # curl reads the credential from stdin; no request or response dump, no redirects/proxy.
    args = ["/usr/bin/curl", "-q", "-sS", "--noproxy", "*", "--max-time", "10", "-X", method,
            "-w", r"\n%{http_code}"]
    headers = "Authorization: Bearer " + credential + "\n" if credential else ""
    if headers:
        args += ["-H", "@-"]
    if body is not None:
        args += ["-H", "Content-Type: application/json", "--data-binary", json.dumps(body, ensure_ascii=False)]
    args.append(base + path)
    result = run(args, stdin=headers, display=label, timeout=12)
    raw, status = result.stdout.rsplit("\n", 1)
    need(status == str(expected), f"independent {method} {path} returned HTTP {status}, expected {expected}")
    return json.loads(raw) if raw and expected == 200 else None

def command(variant, *, field=None):
    payload = http("POST", "/api/command", body={"command": variant})
    if field is None:
        return payload
    need(field in payload.get("answer", {}), f"independent {field} command returned no {field} answer")
    return payload["answer"][field]

def service_metadata():
    need(not store.is_symlink(), "service.json is a symlink")
    data = json.loads(store.read_text())
    need(data["url"] == base and data["protocol"] == 1, "service.json has unexpected listener or protocol")
    return data

def start_or_verify():
    global secret
    need(profile.is_dir() and profile.resolve() == profile and root == root.resolve(),
         "the lab profile must be a real directory beneath this project")
    data = service_metadata() if store.exists() else None
    running = data and run(["/bin/ps", "-p", str(data["pid"]), "-o", "comm="], required=False).returncode == 0
    if not running:
        # Check whether the expected port is already serving another process before starting.
        probe = run(["/usr/bin/curl", "-q", "-sS", "--noproxy", "*", "--max-time", "2", base + "/api/health"], required=False)
        need(probe.returncode == 7, "lab port already in use or health probe was inconclusive")
        invocation = ["nohup", str(server), "--serve"]
        settings = {"INBOX_PROFILE": str(profile), "INBOX_DEMO": "1", "INBOX_TEST_SERVICE_PORT": "49790"}
        emit("$ " + shlex.join([f"{k}={v}" for k, v in settings.items()] + invocation) + " >> .lab/serve.out 2>&1 &")
        with (lab / "serve.out").open("ab") as output:
            subprocess.Popen(invocation, cwd=lab, env=os.environ | settings, stdin=subprocess.DEVNULL,
                             stdout=output, stderr=output, start_new_session=True)
        for _ in range(30):
            time.sleep(0.2)
            if store.exists():
                data = service_metadata()
                if run(["/bin/ps", "-p", str(data["pid"]), "-o", "comm="], required=False).returncode == 0:
                    break
        else:
            raise CheckError("lab service did not start")
    data = service_metadata()
    pid = str(data["pid"])
    executable = run(["/bin/ps", "-p", pid, "-o", "comm="]).stdout.strip()
    process = run(["/bin/ps", "eww", "-p", pid, "-o", "command="]).stdout.split()
    need(executable == str(server) and "--serve" in process and
         f"INBOX_PROFILE={profile}" in process and "INBOX_DEMO=1" in process and
         "INBOX_TEST_SERVICE_PORT=49790" in process, "PID is not the requested upstream demo service")
    secret = data["secret"]
    need(re.fullmatch(r"[A-Za-z0-9_-]{32,128}", secret) is not None, "malformed local bearer")
    secrets.add(secret)
    need(http("GET", "/api/health", bearer="") == {"healthy": True}, "lab service is unhealthy")
    info = http("GET", "/api/info")
    need(info["local"] is True and info["protocol"] == data["protocol"] and info["version"] == data["version"],
         "live service identity disagrees with service.json")
    remote = http("GET", "/api/remote")
    hosts = http("GET", "/api/hosts")
    need(remote["enabled"] is False and remote["state"] == "off" and remote["url"] is None and hosts["hosts"] == [],
         "lab profile has a route beyond loopback")
    emit(f"PASS lab-service: pid={pid}, version={info['version']}, protocol={info['protocol']}, remote=off, hosts=[]")

def ensure_pairing_capacity():
    # Upstream keeps revoked vouchers. Only an isolated mesh containing our own revoked
    # test devices may be retired. Archive the old identity and its signed list intact;
    # never alter a signed list, resurrect a key or reset a mesh with any other member.
    mesh_file = profile / "mesh.json"
    key_file = profile / "mesh-key"
    need(mesh_file.is_file() and key_file.is_file() and not (mesh_file.is_symlink() or key_file.is_symlink()),
         "lab mesh files are missing or not regular")
    encoded = json.loads(mesh_file.read_text())["list"]
    signed = json.loads(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)))
    device_rows = [row["body"] for row in signed["devices"]]
    mesh = http("GET", "/api/mesh")
    own = mesh["self"]
    vouchers = [row for row in device_rows if row["added_by"] == own]
    if len(vouchers) < 8:
        return
    ids = {row["id"] for row in vouchers}
    retired = {row["id"] for row in signed["tombstones"]}
    need(
        len(mesh["servers"]) == len(signed["servers"]) == 1 and mesh["servers"][0]["id"] == own
        and not signed["prefer"] and not mesh["devices"] and not http("GET", "/api/devices")
        and len(vouchers) == len(device_rows) == len(ids) == 8 and ids == retired
        and all(re.fullmatch(r"Box Mail LiveCheck \d{8}T\d{6}\.\d{6}Z", row["name"]) for row in vouchers),
        "mesh voucher cap reached; refusing to rotate an identity with non-test devices, peers or settings",
    )
    emit("Eight revoked LiveCheck vouchers reached upstream's permanent per-member cap "
         "(upstream/crates/inbox-mesh/src/list.rs:92,326). Retiring the isolated lab identity.")
    stopped = run([ctl, "--profile", profile, "service", "stop"])
    need(stopped.stdout.strip().startswith("stopped pid="), "test service did not confirm it stopped")
    archive = Path(tempfile.mkdtemp(prefix=f"retired-live-mesh-{stamp}-", dir=lab))
    emit(f"$ mv {shlex.quote(str(mesh_file))} {shlex.quote(str(key_file))} {shlex.quote(str(archive))} # isolated retired identity")
    mesh_file.rename(archive / mesh_file.name)
    try:
        key_file.rename(archive / key_file.name)
    except OSError:
        (archive / mesh_file.name).rename(mesh_file)
        start_or_verify()
        raise
    start_or_verify()
    replacement = http("GET", "/api/mesh")
    need(replacement["self"] != own and len(replacement["servers"]) == 1 and replacement["devices"] == [],
         "replacement test mesh did not have a fresh isolated identity")
    emit(f"PASS lab-mesh-rotation: new standalone test mesh; retired key and signed list archived under {archive}")

def swift(phase, *args, pair=False):
    invocation = [product, phase, state, *args]
    view = [product, phase, state, base + "/auth/connect/[redacted]", args[1]] if pair else invocation
    result = run(invocation, display=view, timeout=80, required=False)
    if state.exists():
        private = json.loads(state.read_text())
        secrets.update(private[key] for key in ("bearer", "keyBearer") if private.get(key))
    # Swift emits fixed observations; do not reproduce shell/OS diagnostics from stderr.
    for line in result.stdout.splitlines():
        if line.startswith(("PASS ", "FAIL ", "SKIPPED ", "HTTP Swift ")):
            emit(line)
    need(result.returncode == 0, f"Swift {phase} exited {result.returncode}")
    return result.stdout

def view_query(limit=100, after=None, revision=None):
    return {"preset": "column", "route": {"scope": "Inboxes", "stack": None, "all": True,
                                          "tab": None, "more": False, "open": []},
            "epoch": 1, "limit": limit, "after": after, "at_revision": revision}

def draft_rows():
    return command({"DraftRows": {"account": None, "limit": 500}}, field="DraftRows")

def mail_snapshot():
    directory = command("Directory", field="Directory")
    read = command({"Reader": {"key": target, "after": None}}, field="Reader")
    messages = {m["header"]["id"]: (m["header"]["unread"], m["header"]["starred"]) for m in read["messages"]}
    need(messages and read["key"] == target, "independent Reader did not return the target messages")
    cursor = revision = None
    while True:
        page = command({"View": view_query(after=cursor, revision=revision)}, field="View")
        found = any(row.get("Thread", {}).get("key") == target for row in page["rows"] if isinstance(row, dict))
        cursor, revision = page["next"], page["revision"]
        if found or cursor is None:
            break
    return {"inbox": directory["inbox"], "starred": directory["starred"], "member": found, "messages": messages}

def observe(snapshot):
    inbox = snapshot["inbox"]
    starred = snapshot["starred"]
    flags = ", ".join(f"{k}:unread={u}/starred={s}" for k, (u, s) in snapshot["messages"].items())
    return (f"inbox membership={snapshot['member']} total={inbox['total']} unread={inbox['unread']}; "
            f"starred total={starred['total']} unread={starred['unread']}; {flags}")

def mail_phase(phase, *, unread=True, starred=False, member=True, inbox_total=0, inbox_unread=0, star_delta=0):
    swift(phase)
    snapshot = mail_snapshot()
    expected = {"inbox": {"total": baseline["inbox"]["total"] + inbox_total,
                           "unread": baseline["inbox"]["unread"] + inbox_unread},
                "starred": {"total": baseline["starred"]["total"] + star_delta,
                            "unread": baseline["starred"]["unread"] + star_delta},
                "member": member, "messages": {key: (unread, starred) for key in baseline["messages"]}}
    need(snapshot == expected, f"{phase} independent mismatch: {observe(snapshot)}; expected {observe(expected)}")
    emit(f"PASS independent/{phase}: curl {observe(snapshot)}")

def start_provider():
    global provider_process, provider_account, provider_client_config, baseline_clients, baseline_secret_files
    baseline_clients = {row["id"] for row in command("ListGoogleClients", field="GoogleClients")}
    baseline_secret_files = {path.name for path in profile.glob("secret-*")}
    provider_dir = state.parent / "gmail"
    provider_client_config = provider_dir / "alpha.env"
    invocation = ["bun", "run", "--no-install", upstream / "scripts/gmail-fixture.ts", provider_dir]
    emit("$ " + shlex.join(str(word) for word in invocation) + " # loopback Gmail fixture")
    provider_process = subprocess.Popen(invocation, cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, text=True)
    ready, _, _ = select.select([provider_process.stdout], [], [], 12)
    need(ready, "upstream Gmail fixture did not start")
    line = provider_process.stdout.readline()
    need(bool(line), "upstream Gmail fixture exited before listening")
    origin = json.loads(line)["origin"]
    need(re.fullmatch(r"http://127\.0\.0\.1:[1-9][0-9]{0,4}", origin) is not None,
         "fixture origin is not on loopback")
    result = run(["bun", "run", "--no-install", root / "scripts/live-check-provider.js",
                  origin, provider_client_config, provider_name], stdin=secret + "\n", required=False)
    need(result.returncode == 0 and result.stdout.strip() == "fixture seeded and connected",
         "failed to add the temporary loopback Gmail account")
    directory = command("Directory", field="Directory")
    rows = [row for row in directory["accounts"] if row["info"]["name"] == provider_name]
    need(len(rows) == 1 and rows[0]["info"]["kind"] == "google" and
         rows[0]["info"]["address"] == "alpha@inbox-fixture.invalid", "fixture account did not appear with the expected identity")
    provider_account = rows[0]["info"]["id"]
    emit(f"PASS independent/provider: same Inbox service loaded temporary {provider_account} from {origin}")
    for attempt in range(20):
        page = command({"View": view_query()}, field="View")
        if any(row.get("Thread", {}).get("key", {}).get("account") == provider_account for row in page["rows"] if isinstance(row, dict)):
            return
        if attempt == 0:
            answer = command({"Sync": provider_account})
            emit("Provider Sync: " + (answer.get("fault") or ", ".join(answer.get("answer", {}))))
        time.sleep(0.25)
    raise CheckError("the seeded fixture inbox did not sync")

def provider_membership(phase, in_inbox, labeled):
    current = json.loads(state.read_text())
    key, label = current["providerTarget"], current["label"]
    inbox = command({"View": view_query()}, field="View")
    query = view_query()
    query["route"]["scope"] = {"Mailbox": label}
    custom = command({"View": query}, field="View")
    def contains(page):
        return any(row.get("Thread", {}).get("key") == key for row in page["rows"] if isinstance(row, dict))
    found_inbox, found_label = contains(inbox), contains(custom)
    need((found_inbox, found_label) == (in_inbox, labeled),
         f"{phase}: provider inbox={found_inbox}, label={found_label}")
    emit(f"PASS independent/{phase}: curl provider inbox={found_inbox}, label {label}={found_label}")

def await_provider_write(op):
    for _ in range(30):
        summary = command({"MailSummary": op}, field="ActionSummary")
        if summary["pending"] == 0:
            need(summary["done"] == 1 and not any(summary[key] for key in ("refused", "gone", "changed_elsewhere")),
                 "provider write did not settle as applied")
            emit(f"Provider MailSummary {op}: done=1 pending=0 refused=0")
            return
        time.sleep(0.2)
    raise CheckError("provider write did not settle")

def remove_provider():
    if provider_process is None:
        return
    try:
        directory = command("Directory", field="Directory")
        for row in directory["accounts"]:
            info = row["info"]
            if info["name"] == provider_name and info["address"] == "alpha@inbox-fixture.invalid":
                outgoing = command({"ListOutgoing": info["id"]}, field="OutgoingList")
                for item in outgoing:
                    if item["draft"]["id"] == draft_id and item["state"] in ("held", "scheduled"):
                        command({"UndoSend": item["id"]}, field="Draft")
                drafts = command({"DraftRows": {"account": info["id"], "limit": 500}}, field="DraftRows")
                for draft in drafts:
                    if draft["id"] == draft_id:
                        result = command({"DiscardDraft": {"id": draft_id, "revision": draft["revision"]}})
                        need(result.get("answer") == "Removed", "cleanup DiscardDraft on fixture account failed")
                result = command({"Remove": info["id"]})
                need(result.get("answer") == "Removed", "could not remove temporary fixture account")
        if provider_client_config.is_file():
            public_client_id = next(line.partition("=")[2] for line in provider_client_config.read_text().splitlines()
                                    if line.startswith("GOOGLE_CLIENT_ID="))
            for client in command("ListGoogleClients", field="GoogleClients"):
                if client["id"] not in baseline_clients and client.get("client_id") == public_client_id:
                    result = command({"RemoveGoogleClient": {"client": client["id"]}})
                    need(result.get("answer") == "Removed", "temporary fixture OAuth client was not removed")
        need({row["id"] for row in command("ListGoogleClients", field="GoogleClients")} == baseline_clients and
             {path.name for path in profile.glob("secret-*")} == baseline_secret_files,
             "fixture OAuth clients or credential files differ from baseline")
        directory = command("Directory", field="Directory")
        need(len(directory["accounts"]) == 5 and all(row["info"]["kind"] == "synthetic" for row in directory["accounts"]),
             "directory did not return to original five synthetic accounts")
        emit("PASS cleanup/provider: original demo accounts, OAuth registrations and credential files restored")
    finally:
        if provider_process.poll() is None:
            emit(f"$ kill -TERM {provider_process.pid} # temporary loopback Gmail fixture only")
            provider_process.terminate()
        provider_process.wait(timeout=5)

def cleanup():
    global secret
    if secret is None:
        return
    problems = []
    try:
        remove_provider()
    except (CheckError, KeyError, subprocess.SubprocessError) as error:
        problems.append(str(error))
    if baseline is not None:
        try:
            now = mail_snapshot()
            if not now["member"] and state.exists():
                archive = json.loads(state.read_text()).get("archive")
                if archive is not None:
                    result = command({"Undo": archive})
                    need(result.get("answer") == "Undone", "cleanup Undo failed")
                    now = mail_snapshot()
            # On failure, use the independent channel to restore the original uniform flags.
            need(now["member"], "target is still archived and no usable archive operation was saved")
            settings = [("Read", False, 0, True), ("Star", False, 1, False)]
            for flag, value, position, original in settings:
                if any(pair[position] != original for pair in now["messages"].values()):
                    view = view_query(limit=12)
                    revision = command({"View": view}, field="View")["revision"]
                    result = command({"Act": {"target": {"Thread": target}, "view": view, "revision": revision,
                                              "edit": {flag: value}}})
                    need("Action" in result.get("answer", {}), f"cleanup {flag} failed")
            final = mail_snapshot()
            need(final == baseline, f"mail baseline not restored: {observe(final)}")
            emit(f"PASS cleanup/mail: {observe(final)}")
        except (CheckError, KeyError) as error:
            problems.append(str(error))
    if draft_attempted:
        try:
            rows = draft_rows()
            row = next((row for row in rows if row["id"] == draft_id), None)
            if row is not None:
                result = command({"DiscardDraft": {"id": draft_id, "revision": row["revision"]}})
                need(result.get("answer") == "Removed", "cleanup DiscardDraft failed")
            need(draft_rows() == baseline_drafts, "draft rows differ from baseline")
            emit("PASS cleanup/drafts: original DraftRows restored")
        except (CheckError, KeyError) as error:
            problems.append(str(error))
    if paired_attempted:
        try:
            for row in http("GET", "/api/devices"):
                if row["name"] == device and row["id"] not in baseline_devices:
                    http("DELETE", "/api/devices/" + row["id"], expected=204)
            need({row["id"] for row in http("GET", "/api/devices")} == baseline_devices, "active devices differ from baseline")
            mesh = http("GET", "/api/mesh")
            need(not any(row["name"] == device and row["removed_ms"] is None for row in mesh["devices"]),
                 "test key is still active in mesh")
            emit("PASS cleanup/device: original active devices restored; test key no longer active in mesh")
        except (CheckError, KeyError) as error:
            problems.append(str(error))
    need(not problems, "; ".join(problems))

def checks():
    global baseline_devices, baseline_drafts, baseline, target, paired_attempted, draft_attempted
    rev = run(["git", "-C", upstream, "rev-parse", "HEAD"]).stdout.strip()
    dirty = run(["git", "-C", upstream, "status", "--short"]).stdout.strip()
    need(re.fullmatch(r"[0-9a-f]{40}", rev) is not None and not dirty, "upstream commit/worktree could not be verified")
    emit(f"Upstream commit: {rev} (clean)")
    start_or_verify()
    build = run(["swift", "build", "--package-path", "InboxKit", "--product", "LiveCheck", "--scratch-path", scratch],
                timeout=240, required=False)
    for line in (build.stdout + build.stderr).splitlines():
        emit("build | " + line)
    need(build.returncode == 0, "Swift build failed")
    directory = command("Directory", field="Directory")
    need(len(directory["accounts"]) == 5 and all(a["info"]["kind"] == "synthetic" and
         not a["rights"]["can_send"] for a in directory["accounts"]), "expected five unsendable synthetic accounts")
    original_inbox = directory["inbox"]
    original_starred = directory["starred"]
    ensure_pairing_capacity()
    directory = command("Directory", field="Directory")
    need(directory["inbox"] == original_inbox and directory["starred"] == original_starred,
         "demo mailbox totals differ from the preflight baseline")
    baseline_drafts = draft_rows()
    mesh_before = {row["id"] for row in http("GET", "/api/mesh")["devices"]}
    baseline_devices = {row["id"] for row in http("GET", "/api/devices")}
    need(len(baseline_devices) < 99, "not enough device slots for test without evicting existing sessions")
    pair = run([ctl, "--profile", profile, "pair"])
    lines = pair.stdout.splitlines()
    pattern = re.escape(base) + r"/auth/connect/([A-Za-z0-9_-]{22})"
    match = re.fullmatch(pattern, lines[0]) if lines else None
    need(match and lines[1:] == ["works once, for 300 s"], "CLI did not return one plain loopback pairing URL")
    secrets.add(match[1])
    emit(f"PASS independent/pair-link: inboxctl returned exactly 1 URL, {base}/auth/connect/[redacted], 300 s")
    paired_attempted = True
    swift("auth", lines[0], device, pair=True)
    auth = json.loads(state.read_text())
    key_info = http("GET", "/api/info", bearer=auth["keyBearer"])
    need(auth["bearer"] != auth["keyBearer"] and key_info["local"] is False and key_info["protocol"] == 1,
         "independent request with second bearer did not authenticate as the non-local device")
    emit("PASS independent/key-session: curl accepted the distinct key-session bearer; protocol=1 local=false")
    id_ = auth["deviceID"]
    mesh = http("GET", "/api/mesh")
    device_rows = http("GET", "/api/devices")
    found = [row for row in mesh["devices"] if row["id"] == id_ and row["name"] == device and row["removed_ms"] is None]
    need(id_ not in mesh_before and id_ not in baseline_devices and len(found) == 1 and
         any(row["id"] == id_ and row["name"] == device and row["kind"] == "token" for row in device_rows),
         "device is not a new, active registration in both listings")
    key = found[0]["key"]
    point = base64.urlsafe_b64decode(key + "=" * (-len(key) % 4))
    need(len(point) == 65 and point[0] == 4 and hashlib.sha256(point).hexdigest()[:16] == id_,
         "registered device ID does not derive from the mesh's public key")
    emit(f"PASS independent/device-registration: curl /api/mesh + /api/devices, new active {id_}, 65-byte P-256 point hashes to ID")
    issued = http("POST", "/api/pair", body={}, bearer=auth["bearer"])
    # This code is never redeemed; revoking the test device invalidates its basis.
    need(re.fullmatch(r"[A-Za-z0-9_-]{22}", issued["code"]) is not None and issued["expires_in"] == 300 and
         issued["path"] == "/auth/connect/" + issued["code"] and issued["urls"] == [base + issued["path"]],
         "device bearer did not receive the expected loopback-only urls")
    secrets.add(issued["code"])
    emit(f"PASS independent/device-issues-pair: non-local bearer POST /api/pair HTTP 200, urls=[{base}/auth/connect/[redacted]], 300 s")
    swift("read")
    target = json.loads(state.read_text())["target"]
    snapshot = mail_snapshot()
    need(snapshot["member"] and all(pair == (True, False) for pair in snapshot["messages"].values()),
         f"write target not uniformly unread/unstarred: {observe(snapshot)}")
    baseline = snapshot
    emit(f"PASS independent/write-baseline: curl {target['account']}/{target['id']}; {observe(baseline)}")
    mail_phase("mark-read", unread=False, inbox_unread=-1)
    mail_phase("mark-unread")
    mail_phase("star", starred=True, star_delta=1)
    mail_phase("unstar")
    mail_phase("archive", member=False, inbox_total=-1, inbox_unread=-1)
    mail_phase("undo-archive")
    mail_phase("events", unread=False, inbox_unread=-1)
    mail_phase("mark-unread")
    swift("fault")
    swift("synthetic-reply", draft_id)
    current = json.loads(state.read_text())
    before = command({"BeginDraft": {"from": None, "account": target["account"], "mode": "Reply",
                                    "parent": current["parent"], "id": draft_id}})
    need(before.get("fault") == "Invalid" and draft_rows() == baseline_drafts,
         "independent synthetic draft refusal did not match")
    emit("PASS independent/synthetic-reply: curl also received Invalid; original DraftRows unchanged")
    start_provider()
    swift("fixture-target", provider_account)
    provider_membership("provider-baseline", True, False)
    for phase, in_inbox, undo in (("label-add", True, "undo-label"), ("move", False, "undo-move")):
        swift(phase)
        provider_membership(phase, in_inbox, True)
        await_provider_write(json.loads(state.read_text())["providerAction"])
        output = swift(undo)
        inverse = re.search(r"^HTTP Swift UndoMail → Action\((\d+)\)$", output, re.MULTILINE)
        need(inverse is not None, "settled provider write did not return a compensating Action")
        provider_membership(undo, True, False)
        await_provider_write(int(inverse[1]))
    draft_attempted = True
    fixture_drafts = draft_rows()
    swift("begin-reply", draft_id)
    draft = command({"GetDraft": draft_id}, field="Draft")
    need(draft["id"] == draft_id and draft["mode"] == "Reply" and
         draft["quote"] and draft["fields"]["body"] == "\n\n" + draft["quote"] and draft["fields"]["to"], "independent draft did not match new reply")
    emit(f"PASS independent/begin-reply: curl GetDraft {draft_id}, mode=Reply, revision={draft['revision']}, quote present, no authored text")
    swift("save-reply", draft_id)
    saved = command({"GetDraft": draft_id}, field="Draft")
    need(saved["revision"] > draft["revision"] and saved["fields"]["body"] == draft_body + draft["fields"]["body"] and saved["quote"] == draft["quote"], "independent draft did not contain saved text")
    emit(f"PASS independent/save-reply: curl GetDraft {draft_id}, revision={saved['revision']}, exact body matched")
    swift("stale-save", draft_id)
    unchanged = command({"GetDraft": draft_id}, field="Draft")
    need(unchanged["revision"] == saved["revision"] and unchanged["fields"] == saved["fields"],
         "stale save overwrote the draft")
    emit("PASS independent/stale-save: original text and revision unchanged")
    swift("send-held", draft_id)
    submission = json.loads(state.read_text())["submission"]
    outgoing = command({"Outgoing": submission}, field="Submission")
    need(outgoing["state"] == "held" and outgoing["draft"]["id"] == draft_id and draft_rows() == fixture_drafts,
         "independent Outgoing did not show expected held submission and draft removal")
    emit(f"PASS independent/send-held: curl Outgoing {submission}=held and {draft_id} absent from DraftRows")
    swift("undo-send", draft_id)
    outgoing = command({"Outgoing": submission}, field="Submission")
    restored = command({"GetDraft": draft_id}, field="Draft")
    need(outgoing["state"] == "canceled" and restored["fields"] == saved["fields"] and restored["revision"] == saved["revision"],
         "independent Outgoing/GetDraft did not show canceled send and restored draft")
    emit(f"PASS independent/undo-send: curl Outgoing {submission}=canceled; original draft text and revision restored")
    swift("discard-reply", draft_id)
    need(draft_rows() == fixture_drafts, "draft was not discarded or unrelated draft rows changed")
    emit(f"PASS independent/discard-reply: curl DraftRows restored to baseline, {draft_id} absent")
    emit("SKIPPED demo-send/undo-send: built-in synthetic accounts have can_send=false; no sending transport "
         "(upstream/crates/inbox-store/src/submission.rs:433; upstream/crates/inbox-engine/src/worker/submission.rs:46)")

def unit_tests():
    clt = Path("/Library/Developer/CommandLineTools")
    plugin = clt / "usr/lib/swift/host/plugins/testing"
    helper = clt / "usr/libexec/swift/pm/swiftpm-testing-helper"
    framework_dir = clt / "Library/Developer/Frameworks"
    library_dir = clt / "Library/Developer/usr/lib"
    loader = {"DYLD_FRAMEWORK_PATH": str(framework_dir), "DYLD_LIBRARY_PATH": str(library_dir)}
    # swift test --filter still builds every package product. Build and load only these two
    # real test bundles, using the Command Line Tools runner that SwiftPM itself invokes.
    for suite in ("InboxAPITests", "InboxAuthTests"):
        run(["swift", "build", "--package-path", "InboxKit", "--scratch-path", scratch,
             "-Xswiftc", "-plugin-path", "-Xswiftc", plugin, "--product", suite], timeout=240)
        bundle = scratch / "debug" / f"{suite}.xctest" / "Contents/MacOS" / suite
        args = [helper, "--test-bundle-path", bundle, bundle, "--testing-library", "swift-testing"]
        result = run(args, display=[f"{key}={value}" for key, value in loader.items()] + args,
                     env=os.environ | loader, timeout=60, required=False)
        count = re.findall(r"Test run with (\d+) tests? in \d+ suites? passed", result.stdout + result.stderr)
        need(result.returncode == 0 and len(count) == 1 and int(count[0]) > 0, f"{suite} failed or had no tests")
        emit(f"PASS unit/{suite}: {count[0]} tests passed")

emit(f"Live Inbox check, UTC {stamp}")
emit(f"Transcript: {log_path}")
lock = (lab / "live-check.lock").open("a")
try:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    emit("FAIL harness: another live check holds this profile's lock")
else:
    with tempfile.TemporaryDirectory(prefix="live-check-", dir=lab) as temporary:
        state = Path(temporary) / "remote-session.json"
        try:
            checks()
        except CheckError as error:
            emit(f"FAIL harness: {error}")
        except (OSError, ValueError, KeyError, subprocess.SubprocessError, KeyboardInterrupt) as error:
            # Subprocess exceptions can carry the unredacted invocation.
            emit(f"FAIL harness: {type(error).__name__}; see preceding redacted invocation")
        finally:
            try:
                cleanup()
            except CheckError as error:
                emit(f"FAIL cleanup: {error}")
            except (OSError, ValueError, KeyError, subprocess.SubprocessError, KeyboardInterrupt) as error:
                emit(f"FAIL cleanup: {type(error).__name__}; see preceding redacted invocation")
        if not tally["FAIL"]:
            try:
                unit_tests()
            except CheckError as error:
                emit(f"FAIL unit tests: {error}")
            except (OSError, subprocess.SubprocessError, KeyboardInterrupt) as error:
                emit(f"FAIL unit tests: {type(error).__name__}; see preceding invocation")
emit(f"Tally: PASS={tally['PASS']} FAIL={tally['FAIL']} SKIPPED={tally['SKIPPED']}")
sys.exit(1 if tally["FAIL"] else 0)
PY
