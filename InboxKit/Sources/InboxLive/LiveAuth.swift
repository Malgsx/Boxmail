import Foundation
import InboxAPI
import InboxAuth

/// Where the service's bearer comes from, and how a rejected one is replaced.
public protocol LiveAuth: Sendable {
    /// The bearer to send now.
    func token() async throws -> String
    /// `rejected` was answered 401: a replacement, or throw when there can be none.
    func renew(rejected: String) async throws -> String
}

/// The app's: the session manager's key session for one endpoint. A token for another Mac's
/// endpoint is never handed to this client (`token(for:)`).
public struct SessionAuth: LiveAuth {
    public let manager: SessionManager
    public let endpoint: AuthEndpoint

    public init(manager: SessionManager, endpoint: AuthEndpoint) {
        self.manager = manager
        self.endpoint = endpoint
    }

    public func token() async throws -> String {
        try await manager.token(for: endpoint)
    }

    public func renew(rejected: String) async throws -> String {
        try await manager.token(for: endpoint, afterUnauthorized: rejected)
    }
}

/// A fixed bearer that cannot be renewed (one errand on a standby Mac, tests and the live smoke run).
public struct StaticTokenAuth: LiveAuth {
    private let bearer: String
    public init(_ bearer: String) { self.bearer = bearer }
    public func token() async throws -> String { bearer }
    public func renew(rejected: String) async throws -> String { throw AuthError.notSignedIn }
}

/// Whether a failure means this device is no longer let in, so only pairing again can help.
enum Admission {
    static func lost(_ error: any Error) -> Bool {
        switch error {
        case InboxError.unauthorized:
            return true
        case InboxError.tokenUnavailable(let inner), InboxError.transport(let inner):
            return lost(inner)
        case let auth as AuthError:
            switch auth {
            case .unknownOrRemovedDevice, .signedOutEverywhere, .notSignedIn, .invalidSignature:
                return true
            default:
                return false
            }
        default:
            return false
        }
    }
}

/// Whether a failure means nothing answered at the Mac's address (or only a tunnel with no Mac
/// behind it): the app checks, then may move to another of the person's Macs. A refusal (401,
/// 403), a fault, a phone with no network at all, and a request that was cancelled are not.
enum Reach {
    static func lost(_ error: any Error) -> Bool {
        switch error {
        case InboxError.transport(let inner), InboxError.tokenUnavailable(let inner):
            return lost(inner)
        case InboxError.unavailable:
            return true
        case InboxError.httpStatus(let status, _):
            return status >= 502 && status <= 599
        case AuthError.networkFailure:
            return true
        case let url as URLError:
            return [.timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed,
                    .badServerResponse, .secureConnectionFailed, .resourceUnavailable].contains(url.code)
        default:
            return false
        }
    }
}

/// Wraps the HTTP so a 401 is answered once: the rejected bearer goes to `LiveAuth.renew` and the
/// same request is sent again with the replacement. A 401 means the service refused the request
/// before running it (api.md, "Ending a session"), so sending it again does nothing twice. A second
/// 401, or a renewal that fails, is passed on as it is.
final class RenewingTransport: HTTPTransport {
    let inner: any HTTPTransport
    let auth: any LiveAuth

    init(inner: any HTTPTransport, auth: any LiveAuth) {
        self.inner = inner
        self.auth = auth
    }

    static func bearer(of request: URLRequest) -> String? {
        guard let value = request.value(forHTTPHeaderField: "Authorization"), value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }

    private func renewed(_ request: URLRequest) async throws -> URLRequest? {
        guard let rejected = Self.bearer(of: request) else { return nil }
        let fresh = try await auth.renew(rejected: rejected)
        guard fresh != rejected else { return nil }
        var again = request
        again.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
        return again
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let first = try await inner.data(for: request)
        guard first.1.status == 401, let again = try await renewed(request) else { return first }
        return try await inner.data(for: again)
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) {
        let first = try await inner.download(for: request)
        guard first.1.status == 401 else { return first }
        try? FileManager.default.removeItem(at: first.0)
        guard let again = try await renewed(request) else { return first }
        return try await inner.download(for: again)
    }

    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> {
        let inner = self.inner
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var current = request
                    var retried = false
                    attempt: while true {
                        for try await part in inner.stream(for: current) {
                            if case .head(let head) = part, head.status == 401, !retried {
                                retried = true
                                do {
                                    if let again = try await self.renewed(current) {
                                        current = again
                                        continue attempt
                                    }
                                } catch where Admission.lost(error) {
                                    // No session to be had: let the client see the 401, which it
                                    // treats as final, rather than a network error it retries.
                                } catch {
                                    throw InboxError.transport(error)
                                }
                            }
                            continuation.yield(part)
                        }
                        break
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The HTTP for one endpoint: its own ephemeral session, held to the endpoint's trust (a pinned
/// key, the system's certificate check, or plain loopback in a DEBUG build), with no cookies,
/// cache or redirects.
public enum LiveTransport {
    public static func urlSession(for endpoint: AuthEndpoint?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        if endpoint?.trust == .key {
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        }
        let delegate = endpoint.map(InboxTLSDelegate.init(endpoint:))
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}
