# Box Mail

An unofficial iPhone app for [Crypt](https://github.com/anomalyco/crypt). Box Mail doesn't fetch mail itself: it's a window onto Crypt running on your own Mac. Your Mac keeps the accounts, the passwords and the mail; the phone pairs with it, signs in with a key that never leaves the device, and reads and sends through Crypt's service API.

> **Unofficial and early.** Box Mail is not made, affiliated with or endorsed by Anomaly, the makers of Crypt. See [Credits](#credits).

<p>
  <img src="docs/screenshots/long-press-preview.png" width="240" alt="All inboxes with a long-press preview (demo mail)">
  <img src="docs/screenshots/swipe-left-red-delete.png" width="240" alt="Swipe left to delete (demo mail)">
  <img src="docs/screenshots/long-press-preview-dark.png" width="240" alt="Dark mode (demo mail)">
</p>

<sub>Screenshots show the built-in demo mail; every name and address in them is made up.</sub>

## Features

- **Unified and per-account inboxes**: All inboxes, or one account at a time, with Crypt's Important / Other split and pinned label tabs.
- **Accounts**: Gmail over IMAP, and custom-domain accounts on [Nightmail](https://nightmail.dev) over IMAP/SMTP, as set up in Crypt on your Mac.
- **Reading**: thread-style conversations (with optional classic layout), plain-text and sanitized HTML mail, read receipts, and link cards.
- **Actions**: swipe actions on every row (mark done, delete, with undo), multi-select bulk actions, and a **long-press preview** with quick actions.
- **Compose**: **sender picker** (with default-sender preference and per-account signatures), **reply**, **reply all**, **forward**, quick thread replies, and **attachments** (files and photos).
- **Ask**: prompt bar and thread sheet that send natural-language mail requests to your Mac.
- **Folders**: reorderable drawer with collapsible folder trees and per-account profile pictures.
- **Notifications**: configurable per-account alerts and VIP senders (requires an external Mac notifier and Apple Push Notifications).
- **Pairing**: scan the QR code your Mac shows, or paste the pairing link. The phone makes a P-256 **device key** (kept in the Keychain) and uses it to sign in from then on; you can sign a device out from the Mac.

## Connect another machine

Both machines need a running, compatible Crypt service with mesh access to each other. The phone uses the same trusted mail network for primary and fallback connections. The helper requires Python 3 and runs locally on each machine.

1. On the existing server, run `python3 scripts/join-machine.py invite`. The invitation works once and expires in five minutes.
2. On the new machine, run `python3 scripts/join-machine.py join`. Paste the invitation at the prompt, review the account plan and type `join` to confirm. Use `preview` instead of `join` to inspect only. For a custom profile, put `--profile PATH` before the command.
3. In **Settings → Machines → Connect a machine**, refresh the list. Choose a machine and tap **Connect** to make it primary. An optional direct address must present the machine's own TLS key unless it is already a trusted tunnel.
4. In **Settings → Machines → Fallback**, pick a different machine or leave it on **Automatic**. Box Mail tries your pick first, then other available machines. It switches back when the primary is reachable, caught up and idle.

## How it fits together

```
iPhone (Box Mail)  ──https──▶  Crypt's Inbox service on your Mac  ──IMAP/SMTP──▶  Gmail, Nightmail, …
                      (Crypt remote access, or an allowed host)
```

The code is a Swift package, `InboxKit/`, plus a small app shell, `App/`:

| Module | What it does |
| --- | --- |
| `InboxAPI` | Crypt's service protocol: commands, answers, faults and the event stream (SSE), with a client over HTTPS. |
| `InboxAuth` | Pairing links, the device's P-256 key, key sessions and the Keychain. |
| `InboxUI` | The SwiftUI screens and view models, over a `MailService` protocol, plus the demo mail. |
| `InboxLive` | The real service behind the screens: `InboxAPI` and `InboxAuth` adapted to `InboxUI`'s `MailService`. |
| `InboxPush` | Push notification preferences, rules, and payload keys shared with a companion Mac notifier. |
| `LiveCheck` | A command-line run of pairing and the protocol against a real Inbox service on a test profile. |
| `App/` | The iOS app target (`BoxMailApp`, Settings, Notifications, the QR scanner) and UI tests. Generated with XcodeGen. |

`scripts/` holds development helpers (see below).

## Requirements

- A Mac running **Crypt** (https://github.com/anomalyco/crypt) with your accounts set up and **remote access turned on** (or an allowed host), so the phone can reach it. See Crypt's `docs/api.md`.
- For Nightmail accounts that send, and for the send check with providers that rewrite Message-IDs, a **modified Crypt** is currently needed (see [Status](#status-and-limitations)).
- **Xcode 26** or later (Swift 6, iOS 26 SDK for Liquid Glass), deploying to iOS 17 or later on the phone.
- **XcodeGen** (`brew install xcodegen`).

## Build and run

```sh
# The package: builds and tests on macOS
cd InboxKit
swift build
swift test

# The app
cd ../App
xcodegen generate
open BoxMail.xcodeproj
```

Before running on a device, set your own signing in `App/project.yml` (or in Xcode):

- `PRODUCT_BUNDLE_IDENTIFIER`: replace the placeholder `com.example.boxmail` with your own bundle id.
- `DEVELOPMENT_TEAM`: your Apple team id (left empty here). Note: the `aps-environment` push entitlement requires a paid Apple Developer team; remove it from the entitlements files if building with a free Personal Team.

### Demo mode (no Mac needed)

A DEBUG build reads these launch arguments (Edit Scheme › Run › Arguments; they're listed there, unticked):

- `-BoxMailDemo`: made-up mail, no Mac and no network. Other scenarios: `offline`, `empty`, `firstSync`, `signInNeeded`, `listFails`, `notPaired`, `twoSenders`, `links`, `ask`, `receipts`.
- `-BoxMailEphemeral`: keep the device key and session in memory instead of the Keychain.
- `-BoxMailPairingLink <url>`: pair with this link at launch (a DEBUG build also accepts `http://127.0.0.1:<port>/auth/connect/<code>` for a simulator talking to a local test service).

### Pairing with your Mac

1. In Crypt on your Mac, turn on remote access and add a device; it shows a QR code and a link (codes last five minutes).
2. In Box Mail, scan the code or paste the link. The phone registers its device key and signs in.

### Development scripts

`scripts/live-check.sh`, `scripts/sim-live-check.sh` and `InboxKit/Sources/LiveCheck` run the app and the protocol against a **throwaway test profile** of Crypt, using Crypt's own fixtures; they expect a Crypt checkout built at `./upstream` (not part of this repository), `python3`, `bun`, Xcode Command Line Tools, and a simulator named `Box Mail iPhone`, and write logs to `evidence/` (git-ignored). `scripts/add-gmail-imap.sh` adds a read-only Gmail account over IMAP to a local Crypt profile with `inboxctl`.

## Status and limitations

- **Unofficial.** Built against Crypt's documented service API; a change upstream can break it.
- **Early.** It works day to day for its author, but expect rough edges. Attachments on a real device are lightly tested.
- **Depends on a modified Crypt for some things.** Stock Crypt (at the time of writing) treats IMAP accounts as read-only for some writes, and its post-send check can fail with providers that rewrite the Message-ID (such as SES-based ones) or when a filter moves the check message out of the inbox. Box Mail's author runs a modified Crypt with opt-in IMAP writes for Nightmail, those send-check fixes and a few reliability fixes; with stock Crypt, those accounts may be read-only in Box Mail and sends may report as unconfirmed.
- Notifications need your own Apple Push Notifications key and a companion Mac notifier service (not included in this repository), because Crypt has no push of its own.
- iPhone only, portrait.

## Credits

**Crypt** and its **Inbox engine**, **service protocol**, **Rune UI framework** and **visual style** are by the **Anomaly team**:

- Crypt: https://github.com/anomalyco/crypt
- Rune: https://github.com/anomalyco/rune

Box Mail only talks to Crypt's documented service API and follows Crypt's look. All credit for the mail engine, the protocol and the design language belongs to Crypt's authors.

**Box Mail is an unofficial client. It is not affiliated with or endorsed by Anomaly.**

**Nightmail** (https://nightmail.dev) is the email provider used for the custom-domain account, over IMAP and SMTP. Box Mail is not affiliated with or endorsed by Nightmail either.

See [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md) for licence notes.

## Licence

Box Mail is released under the [MIT License](LICENSE). Crypt is a separate project under its own licence; this repository contains none of its code.
