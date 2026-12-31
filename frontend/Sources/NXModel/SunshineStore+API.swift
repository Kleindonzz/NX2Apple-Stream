import Foundation
import NXCore

/// Sunshine's local web API (loopback HTTPS, Basic auth) for SunshineStore:
/// paired clients, PIN posting support and launcher-app registration all go
/// through these two calls. Split out of SunshineStore.swift, which is over
/// the source-size limit and may only shrink.
extension SunshineStore {
    /// An API answer told apart: refused credentials are a reason to take
    /// the bundled host over, an unreachable API is not.
    enum APIResult {
        case ok(Data)
        case authFailed
        case unreachable
    }

    static func apiRequest(path: String, method: String, body: Data?,
                           credentials: SunshineCredentials) async -> Data? {
        if case .ok(let data) = await apiRequestResult(path: path, method: method,
                                                       body: body, credentials: credentials) {
            return data
        }
        return nil
    }

    static func apiRequestResult(path: String, method: String, body: Data?,
                                 credentials: SunshineCredentials) async -> APIResult {
        guard let url = URL(string: "https://127.0.0.1:47990\(path)") else { return .unreachable }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request) else {
            return .unreachable
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return .ok(data)
        case 401, 403: return .authFailed
        default: return .unreachable
        }
    }
}

/// Sunshine serves its API with a self-signed certificate. The PIN request goes to 127.0.0.1 only,
/// so trusting that one loopback host is the whole exception; anything else gets the default check.
final class LoopbackTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.host == "127.0.0.1",
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
