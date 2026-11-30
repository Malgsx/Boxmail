import Foundation

public struct AuthHTTPResponse: Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }
}

public protocol AuthHTTPClient: Sendable {
    /// A nil endpoint means bootstrap with ordinary web trust (or a DEBUG loopback).
    /// Implementations must enforce the size limit and must not follow redirects or log requests.
    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse
}

public struct URLSessionAuthHTTPClient: AuthHTTPClient {
    public init() {}

    public func send(
        _ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int
    ) async throws -> AuthHTTPResponse {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let origin = ServiceOrigin(components),
              url.scheme?.lowercased() == origin.url.scheme,
              endpoint.map({ $0.origin == origin }) ?? true, maxResponseBytes > 0 else {
            throw AuthError.noUsableEndpoint
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        if endpoint?.trust == .key {
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        }
        let delegate = endpoint.map(InboxTLSDelegate.init(endpoint:)) ?? InboxTLSDelegate(pairingOrigin: origin)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
            guard http.expectedContentLength <= Int64(maxResponseBytes) else { throw AuthError.responseTooLarge }
            var body = Data()
            for try await byte in bytes {
                guard body.count < maxResponseBytes else { throw AuthError.responseTooLarge }
                body.append(byte)
            }
            return AuthHTTPResponse(status: http.statusCode, body: body)
        } catch let error as AuthError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            // A URLError can contain the pairing URL; never propagate it.
            throw AuthError.networkFailure
        }
    }
}
