// InboxUI: the iPhone app's screens over a view-facing `MailService`, with demo mail.
//
// Nothing here depends on InboxAPI or InboxAuth; an integration step adapts the real client
// to `MailService` (Model/MailService.swift).

/// The one place the visible app name lives. Every sentence that names the app (the Connect
/// wordmark, upstream's "The server has refused Inbox…" wording) reads it from here. Mailbox and
/// place names ("All inboxes", an account's "Inbox") are the mail's, not the app's, and don't.
public enum AppIdentity {
    public static let displayName = "Box Mail"
}
