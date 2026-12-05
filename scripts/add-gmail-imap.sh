#!/bin/zsh
# Adds a Gmail account over IMAP (read-only) to the mail profile on this Mac, then syncs it.
# Usage: add-gmail-imap.sh you@gmail.com
# The app password is typed at the prompt (not echoed) and kept in this Mac's Keychain.
set -e
R="${0:A:h:h}"; CTL="$R/upstream/target/debug/inboxctl"; P="$R/profiles/mail"
A="${1:?usage: add-gmail-imap.sh you@gmail.com}"
[[ "$A" == *@*.* ]] || { echo "That doesn't look like an email address."; exit 2; }
mkdir -p "$R/profiles"; chmod 700 "$R/profiles"
WAS_RUNNING=0
if [[ "$("$CTL" --profile "$P" service status 2>/dev/null)" == running* ]]; then
  WAS_RUNNING=1
  "$CTL" --profile "$P" service stop >/dev/null 2>&1 || true
fi
restart_service() {
  if [[ "$WAS_RUNNING" -eq 1 ]]; then
    "$CTL" --profile "$P" service start >/dev/null 2>&1 || true
  fi
}
trap restart_service EXIT
echo "Paste the 16-character app password for $A, then press Return (nothing shows as you type)."
"$CTL" --profile "$P" account add imap --name gmail --host imap.gmail.com --port 993 --tls implicit --user "$A" --address "$A" --read-only
echo "Added. Syncing the first pages of mail..."
"$CTL" --profile "$P" sync gmail --once --pages 3
"$CTL" --profile "$P" list gmail --scope inbox --counts-only --offline
echo "Done."
