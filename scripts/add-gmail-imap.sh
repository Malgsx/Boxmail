#!/bin/zsh
# Adds a Gmail account over IMAP (read-only) to the mail profile on this Mac, then syncs it.
# Usage: add-gmail-imap.sh you@gmail.com
# The app password is typed at the prompt (not echoed) and kept in this Mac's Keychain.
set -e
R="${0:A:h:h}"; CTL="$R/upstream/target/debug/inboxctl"; P="$R/profiles/mail"
A="${1:?usage: add-gmail-imap.sh you@gmail.com}"
[[ "$A" == *@*.* ]] || { echo "That doesn't look like an email address."; exit 2; }
mkdir -p "$R/profiles"; chmod 700 "$R/profiles"
"$CTL" --profile "$P" service stop >/dev/null 2>&1 || true
echo "Paste the 16-character app password for $A, then press Return (nothing shows as you type)."
"$CTL" --profile "$P" account add imap --name gmail --host imap.gmail.com --port 993 --tls implicit --user "$A" --address "$A" --read-only
echo "Added. Syncing the first pages of mail..."
"$CTL" --profile "$P" sync gmail --once --pages 3
"$CTL" --profile "$P" list gmail --scope inbox --counts-only --offline
echo "Done."
