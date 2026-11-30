import Foundation
import InboxUI

/// What Settings › Acknowledgements says. Kept here, where it builds and is tested, rather than in
/// the app target.
public enum Acknowledgements {
    public static var statement: String {
        "\(AppIdentity.displayName) is an unofficial client for Crypt by the Anomaly team. Crypt's Inbox engine, service protocol, Rune UI framework and visual style are theirs. It isn't affiliated with or endorsed by them. "
            + "Custom-domain accounts use Nightmail (nightmail.dev) over IMAP and SMTP; it isn't affiliated either."
    }

    public static let projectName = "Crypt"
    public static let source = URL(string: "https://github.com/anomalyco/crypt")!
    public static let licenseName = "MIT License"

    /// TODO(license): Crypt declares `license = "MIT"` in its Cargo workspace
    /// (upstream/Cargo.toml) but ships no LICENSE file yet, so there is no copyright line to
    /// reproduce. When it publishes one, paste its full MIT notice here, word for word. Don't
    /// write a notice in its name.
    public static let cryptLicenseNotice: String? = nil

    /// What shows until the notice is filled in.
    public static var noticePending: String {
        "Crypt is published under the \(licenseName). Its full notice will be shown here once the project includes one."
    }
}
