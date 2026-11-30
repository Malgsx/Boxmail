// InboxLive: the real service behind the screens. InboxAPI's client and InboxAuth's sessions,
// adapted to InboxUI's `MailService`.
//
// Both InboxAPI and InboxUI name an `AccountID`, `ConversationID`, `Draft` and so on. Inside this
// target the wire's types go by `Wire…` and the screens' by `UI…` (Bridge.swift); nothing here
// uses the bare names.
