# Acknowledgements

## Crypt, by the Anomaly team

Box Mail is an unofficial iPhone client for **Crypt** (https://github.com/anomalyco/crypt). Crypt's **Inbox engine**, its **service protocol**, the **Rune UI framework** (https://github.com/anomalyco/rune) and Crypt's **visual style**, which Box Mail's screens follow, are the work of the Anomaly team. Box Mail is not affiliated with or endorsed by Anomaly.

This repository contains no Crypt source code. Box Mail talks to a Crypt service running on the user's own Mac through Crypt's documented API (`docs/api.md` in the Crypt repository). Some protocol shapes and test fixtures in `InboxKit/Tests` mirror that documentation.

**Licence.** Crypt declares `license = "MIT"` in its Cargo workspace but does not yet ship a LICENSE file with a copyright line. The in-app Acknowledgements screen (Settings › Acknowledgements, from `InboxKit/Sources/InboxLive/Acknowledgements.swift`) credits Crypt and will reproduce Crypt's MIT notice word for word once Crypt publishes one. No notice is written here in Anomaly's name.

## Rune

Rune (https://github.com/anomalyco/rune), also by the Anomaly team, is Crypt's UI framework. Box Mail doesn't use Rune's code (it's SwiftUI), but its look follows Crypt's Rune-based design.

## Nightmail

Nightmail (https://nightmail.dev) is the email provider used for the custom-domain account, reached by Crypt over IMAP and SMTP. Box Mail is not affiliated with or endorsed by Nightmail.

## Trademarks

Crypt, Rune, Anomaly, Nightmail, Gmail, iPhone and other names belong to their owners and are used here only to describe compatibility.
