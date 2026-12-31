import Foundation
#if canImport(Security)
import Security
#endif
#if os(iOS) || os(tvOS)
import MoonlightCommonC
#endif

/// The pairing exchange with Sunshine (kk 2), driven by the vendored
/// moonlight-common-c pairing state machine (`LiNextPairingStep`, GPL-3.0,
/// see MoonlightCommonC/LICENSE.txt). The C core owns the protocol crypto:
/// salt plus PIN key derivation, the AES client/server challenge exchange and
/// the pairing-secret signatures. This file owns everything around it that
/// the C core deliberately leaves to the caller: the client identity and its
/// Keychain storage, performing each HTTP/HTTPS request the state machine
/// emits (mTLS with the client identity, the server certificate pinned from
/// `unverifiedCertPem`), persisting the paired host record, and mapping the
/// terminal `LI_PS_*` status onto the kk `PairingOutcome` contract.
///
/// Flow adapted from moonlight-ios (NXStream `Limelight/Network/PairManager`,
/// `Limelight/Crypto/CryptoManager` and `KeychainManager`, GPL-3.0): fetch
/// server-info, generate the client keypair once and keep it in the
/// Keychain, run the state machine feeding each response body back, and on
/// success keep the server certificate from the final HTTPS pairchallenge
/// request as the pinned certificate for this host. No code is copied
/// verbatim; the Keychain identity layout (certificate item plus key item
/// sharing a label/tag, queried back as `kSecClassIdentity`) follows theirs
/// because `SecIdentity` cannot be assembled from PEM directly on iOS.
///
/// The C core only links on iOS/tvOS (no macOS OpenSSL/expat slices, see
/// Package.swift), so identity generation and the exchange engine return nil
/// on macOS and the transport honestly reports `.pairingUnavailable` there.

// MARK: - Stored credentials

/// This device's Moonlight client identity, generated once and reused for
/// every host. Sunshine pairs against `clientCertPem`; losing it means
/// pairing again, so it lives in the Keychain, never in UserDefaults.
public struct PairingClientIdentity: Codable, Equatable, Sendable {
    public var clientCertPem: String
    public var clientKeyPem: String
    /// Stable alphanumeric client id sent as `uniqueid` (the C core rejects
    /// anything else). Sixteen hex digits, like moonlight-ios' IdManager.
    public var uniqueId: String

    public init(clientCertPem: String, clientKeyPem: String, uniqueId: String) {
        self.clientCertPem = clientCertPem
        self.clientKeyPem = clientKeyPem
        self.uniqueId = uniqueId
    }

    public static func generateUniqueId() -> String {
        String(UUID().uuidString.lowercased().filter { $0.isHexDigit }.prefix(16))
    }
}

/// What a successful pairing leaves behind for one host: the pinned server
/// certificate (PEM, from the final pairchallenge request) and the HTTPS
/// port server-info reported. The next connect proves pairing with an mTLS
/// HTTPS server-info against this pin instead of pairing again.
public struct PairedHostRecord: Codable, Equatable, Sendable {
    public var address: String
    public var serverId: String?
    public var serverCertPem: String
    public var httpsPort: UInt16
    public var pairedAt: Date

    public init(address: String, serverId: String?, serverCertPem: String,
                httpsPort: UInt16, pairedAt: Date = Date()) {
        self.address = address
        self.serverId = serverId
        self.serverCertPem = serverCertPem
        self.httpsPort = httpsPort
        self.pairedAt = pairedAt
    }
}

/// Credential storage seam. Production is the Keychain; tests inject memory.
public protocol PairingCredentialStore: Sendable {
    func loadIdentity() -> PairingClientIdentity?
    func saveIdentity(_ identity: PairingClientIdentity) -> Bool
    func loadRecord(address: String) -> PairedHostRecord?
    func saveRecord(_ record: PairedHostRecord) -> Bool
    func deleteRecord(address: String)
}

/// Keychain-backed store: one generic-password item for the client identity
/// JSON and one per paired host record, following the sideload certificate
/// store's pattern in ShellHost (delete then add, this-device-only).
public struct KeychainPairingCredentialStore: PairingCredentialStore {
    public static let service = "org.nxnative.shell.moonlight-pairing"
    private static let identityAccount = "client-identity"

    public init() {}

    public func loadIdentity() -> PairingClientIdentity? {
        load(account: Self.identityAccount)
    }

    public func saveIdentity(_ identity: PairingClientIdentity) -> Bool {
        save(identity, account: Self.identityAccount)
    }

    public func loadRecord(address: String) -> PairedHostRecord? {
        load(account: Self.recordAccount(address))
    }

    public func saveRecord(_ record: PairedHostRecord) -> Bool {
        save(record, account: Self.recordAccount(record.address))
    }

    public func deleteRecord(address: String) {
        #if canImport(Security)
        _ = SecItemDelete(baseQuery(account: Self.recordAccount(address)) as CFDictionary)
        #endif
    }

    private static func recordAccount(_ address: String) -> String {
        "host.\(address)"
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }

    private func load<T: Decodable>(account: String) -> T? {
        #if canImport(Security)
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
        #else
        return nil
        #endif
    }

    private func save<T: Encodable>(_ value: T, account: String) -> Bool {
        #if canImport(Security)
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let deleteStatus = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            return false
        }
        var addQuery = baseQuery(account: account)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        #else
        return false
        #endif
    }
}

/// In-memory store for tests and previews. Nothing survives the process.
public final class InMemoryPairingCredentialStore: PairingCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var identity: PairingClientIdentity?
    private var records: [String: PairedHostRecord] = [:]

    public init(identity: PairingClientIdentity? = nil) {
        self.identity = identity
    }

    public func loadIdentity() -> PairingClientIdentity? {
        lock.lock(); defer { lock.unlock() }
        return identity
    }

    public func saveIdentity(_ identity: PairingClientIdentity) -> Bool {
        lock.lock(); defer { lock.unlock() }
        self.identity = identity
        return true
    }

    public func loadRecord(address: String) -> PairedHostRecord? {
        lock.lock(); defer { lock.unlock() }
        return records[address]
    }

    public func saveRecord(_ record: PairedHostRecord) -> Bool {
        lock.lock(); defer { lock.unlock() }
        records[record.address] = record
        return true
    }

    public func deleteRecord(address: String) {
        lock.lock(); defer { lock.unlock() }
        records[address] = nil
    }
}

// MARK: - Status mapping

/// Terminal `LI_PS_*` status codes from Limelight.h, mirrored as constants
/// so the mapping is testable on macOS where the C core does not link.
public enum PairingStatus {
    public static let ok: Int32 = 0
    public static let sendRequest: Int32 = 1
    public static let failed: Int32 = -1
    public static let incorrectPin: Int32 = -2
    public static let cryptoError: Int32 = -3
    public static let invalidResponse: Int32 = -4
    public static let missingResponse: Int32 = -5
    public static let alreadyInProgress: Int32 = -6
    public static let serverError: Int32 = -7
    public static let serverIdMismatch: Int32 = -8

    /// The kk five-value outcome for a terminal status, nil when the status
    /// has no kk outcome (already-in-progress gets its own failure copy).
    public static func outcome(forStatus status: Int32) -> PairingOutcome? {
        switch status {
        case ok: .paired
        case incorrectPin, serverError:
            // serverError is `paired=0` from the host: the PIN was declined
            // or the host is busy. Either way the shown PIN did not pair and
            // the next attempt must use a fresh one, never retry this PIN.
            .pinRejected
        case cryptoError, invalidResponse, serverIdMismatch, failed:
            .authFailed
        case missingResponse:
            .unreachable
        default:
            nil
        }
    }

    /// The failure to report for a terminal status, nil only for success.
    public static func failure(forStatus status: Int32) -> StreamingFailure? {
        if status == ok { return nil }
        if status == alreadyInProgress { return .pairingInProgress }
        return outcome(forStatus: status)?.failure ?? .authFailed
    }
}

// MARK: - Exchange driver

/// One HTTP request the pairing state machine asks the caller to perform,
/// mirroring `HTTP_REQUEST_DATA`. `query` is already URL-encoded by the C
/// core and must be sent verbatim. `timeoutMs` 0 means the host blocks
/// waiting for PIN entry (the getservercert step).
public struct PairingHTTPRequest: Equatable, Sendable {
    public var path: String
    public var query: String?
    public var useHttps: Bool
    /// Server certificate PEM to pin for this HTTPS request. On the final
    /// pairchallenge step this is the certificate to persist on success.
    public var unverifiedCertPem: String?
    public var timeoutMs: UInt32
    public var contentType: String?
    public var postBody: Data?

    public init(path: String, query: String? = nil, useHttps: Bool,
                unverifiedCertPem: String? = nil, timeoutMs: UInt32,
                contentType: String? = nil, postBody: Data? = nil) {
        self.path = path
        self.query = query
        self.useHttps = useHttps
        self.unverifiedCertPem = unverifiedCertPem
        self.timeoutMs = timeoutMs
        self.contentType = contentType
        self.postBody = postBody
    }

    /// Seconds to allow this request. The PIN-wait step (timeoutMs 0) gets
    /// longer than the core's 120-second PIN lifetime: the core regenerates
    /// the PIN at 120 seconds and the transport restarts the exchange,
    /// cancelling this request, so the request timeout must not fire first.
    public var timeoutSeconds: TimeInterval {
        timeoutMs == 0 ? 180 : max(1, TimeInterval(timeoutMs) / 1000)
    }

    public func urlRequest(hostAddress: String, httpsPort: UInt16,
                           httpPort: UInt16) -> URLRequest? {
        var components = URLComponents()
        components.scheme = useHttps ? "https" : "http"
        components.host = hostAddress
        components.port = Int(useHttps ? httpsPort : httpPort)
        components.path = path
        if let query, !query.isEmpty {
            components.percentEncodedQuery = query
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        if let postBody {
            request.httpMethod = "POST"
            request.httpBody = postBody
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        return request
    }
}

/// One step of the pairing state machine: send this request and feed the
/// response body back, or the exchange finished with a terminal status.
public enum PairingStep: Equatable, Sendable {
    case send(PairingHTTPRequest)
    case finished(status: Int32)
}

/// The state machine seam. The real engine wraps `LiNextPairingStep`;
/// tests drive the loop with a scripted engine.
public protocol PairingStepEngine: AnyObject {
    /// Advance the machine. Pass the previous response body, or nil when the
    /// previous request failed or was cancelled: the C core then emits an
    /// `/unpair` cleanup request if pairing had started on the host, or the
    /// terminal missing-response status.
    func nextStep(prevBody: Data?) -> PairingStep
}

public enum PairingExchangeResult: Equatable, Sendable {
    /// Paired. `serverCertPem` is the pinned certificate from the final
    /// HTTPS step; nil means success without a certificate to persist,
    /// which the caller must not treat as a usable pairing.
    case paired(serverCertPem: String?)
    case outcome(PairingOutcome)
    case failed(StreamingFailure)
    case cancelled
}

/// The exchange loop: run the engine, perform each request it emits, feed
/// bodies back, until a terminal status. Transport errors feed nil back so
/// the C core can emit its `/unpair` cleanup; cancellation stops at once
/// (the host-side pairing session then expires on its own).
public enum PairingExchange {
    /// The real exchange is five requests plus at most one `/unpair`; the
    /// cap only guards against a misbehaving engine looping forever.
    public static let maxSteps = 16

    public static func run(engine: PairingStepEngine,
                           send: (PairingHTTPRequest) async throws -> Data,
                           isCancelled: () -> Bool = { Task.isCancelled }) async -> PairingExchangeResult {
        var prevBody: Data?
        var pinnedServerCertPem: String?
        // A terminal missing-response only means "host unreachable" when
        // the transport actually failed to reach it. An HTTP error status,
        // a certificate mismatch or an empty body means the Mac answered
        // and refused, which must not be reported as no response.
        var hostRefused = false
        // Once the engine emits a second /pair request, getservercert has
        // returned paired=1: the PIN was accepted, so a later paired=0
        // (serverError) is a credential failure, not a rejected PIN.
        var pairRequestsSent = 0
        var pinAccepted = false
        for _ in 0..<maxSteps {
            if isCancelled() { return .cancelled }
            switch engine.nextStep(prevBody: prevBody) {
            case .finished(let status):
                if status == PairingStatus.ok {
                    return .paired(serverCertPem: pinnedServerCertPem)
                }
                if status == PairingStatus.missingResponse, hostRefused {
                    return .outcome(.authFailed)
                }
                if let outcome = PairingStatus.outcome(forStatus: status) {
                    if outcome == .pinRejected, pinAccepted {
                        return .outcome(.authFailed)
                    }
                    return .outcome(outcome)
                }
                return .failed(PairingStatus.failure(forStatus: status) ?? .authFailed)
            case .send(let request):
                if request.useHttps, let certPem = request.unverifiedCertPem {
                    pinnedServerCertPem = certPem
                }
                if request.path == "/pair" {
                    pairRequestsSent += 1
                    if pairRequestsSent > 1 { pinAccepted = true }
                }
                do {
                    let body = try await send(request)
                    // An empty body is a missing response to the C core,
                    // but the host did answer: refused, not unreachable.
                    if body.isEmpty { hostRefused = true }
                    prevBody = body.isEmpty ? nil : body
                } catch {
                    if isCancelled() || error is CancellationError {
                        return .cancelled
                    }
                    if let transportError = error as? PairingTransportError {
                        switch transportError {
                        case .httpStatus, .certificateMismatch,
                             .clientIdentityUnavailable, .invalidRequest:
                            hostRefused = true
                        }
                    }
                    prevBody = nil
                }
            }
        }
        return .failed(.authFailed)
    }
}

// MARK: - PEM helpers

public enum PairingPEM {
    /// DER bytes from a PEM block (certificate or private key), nil when the
    /// armor or base64 is malformed.
    public static func derData(fromPem pem: String) -> Data? {
        let lines = pem.split(whereSeparator: \.isNewline)
        var base64 = ""
        var inside = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-----BEGIN ") {
                inside = true
            } else if trimmed.hasPrefix("-----END ") {
                inside = false
            } else if inside {
                base64 += trimmed
            }
        }
        guard !base64.isEmpty else { return nil }
        return Data(base64Encoded: base64)
    }

    /// PKCS#1 RSAPrivateKey DER from a private-key PEM, for
    /// `SecKeyCreateWithData`, which takes the raw RSA key structure and
    /// rejects a PKCS#8 PrivateKeyInfo wrapper. `LiGenerateClientKeyPair`
    /// emits PKCS#8 (`PEM_write_bio_PrivateKey`, "BEGIN PRIVATE KEY"), so
    /// feeding its DER straight to SecKey failed on device and no client
    /// identity could be synthesized for mTLS (server-info succeeded, then
    /// "client identity unavailable"). moonlight-ios converts through
    /// OpenSSL (`i2d_PrivateKey_bio` writes the type-specific PKCS#1 form);
    /// unwrapping the PKCS#8 OCTET STRING payload is the same conversion
    /// without the OpenSSL round trip. A traditional "BEGIN RSA PRIVATE
    /// KEY" PEM is already PKCS#1 and passes through unchanged.
    public static func rsaPrivateKeyData(fromPem pem: String) -> Data? {
        guard let der = derData(fromPem: pem) else { return nil }
        if pem.contains("BEGIN RSA PRIVATE KEY") { return der }
        return pkcs1Data(fromPkcs8: der)
    }

    /// The OCTET STRING payload of a PKCS#8 PrivateKeyInfo whose algorithm
    /// is rsaEncryption, nil for anything else (other algorithms, truncated
    /// or indefinite-length DER). PrivateKeyInfo ::= SEQUENCE { version
    /// INTEGER, algorithm AlgorithmIdentifier, privateKey OCTET STRING }.
    static func pkcs1Data(fromPkcs8 der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let root = readElement(bytes, at: 0), root.tag == 0x30,
              root.end == bytes.count,
              let version = readElement(bytes, at: root.valueStart),
              version.tag == 0x02,
              let algorithm = readElement(bytes, at: version.end),
              algorithm.tag == 0x30,
              let oid = readElement(bytes, at: algorithm.valueStart),
              oid.tag == 0x06,
              Array(bytes[oid.valueStart..<oid.end])
                  == [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01],
              let payload = readElement(bytes, at: algorithm.end),
              payload.tag == 0x04, payload.end <= root.end else { return nil }
        return Data(bytes[payload.valueStart..<payload.end])
    }

    private struct DERElement {
        var tag: UInt8
        var valueStart: Int
        var end: Int
    }

    /// One definite-length DER element at `offset` (single-byte tag, short
    /// or long form length), nil when truncated or indefinite-length.
    private static func readElement(_ bytes: [UInt8], at offset: Int) -> DERElement? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var cursor = offset + 1
        let firstLength = bytes[cursor]
        cursor += 1
        let length: Int
        if firstLength & 0x80 == 0 {
            length = Int(firstLength)
        } else {
            let count = Int(firstLength & 0x7f)
            guard count >= 1, count <= 4, cursor + count <= bytes.count else { return nil }
            var value = 0
            for index in 0..<count {
                value = (value << 8) | Int(bytes[cursor + index])
            }
            cursor += count
            length = value
        }
        guard length >= 0, cursor + length <= bytes.count else { return nil }
        return DERElement(tag: tag, valueStart: cursor, end: cursor + length)
    }
}

// MARK: - C core engine and identity generation (iOS/tvOS only)

/// Generates the client identity and pairing engines from the C core.
/// Returns nil where the C core is not linked (macOS).
public enum PairingCoreFactory {
    public static var isAvailable: Bool {
        #if os(iOS) || os(tvOS)
        true
        #else
        false
        #endif
    }

    /// A fresh client identity: RSA-4096 keypair from
    /// `LiGenerateClientKeyPair` (Sunshine accepts it; only legacy GeForce
    /// Experience needed RSA-2048) with an NX2Apple common name, which is
    /// what the Mac's paired-clients list shows.
    public static func generateIdentity() -> PairingClientIdentity? {
        #if os(iOS) || os(tvOS)
        let keyPair: UnsafeMutablePointer<CLIENT_KEYPAIR>? = "NX2Apple".withCString { commonName in
            var config = CLIENT_KEYPAIR_CONFIG()
            config.commonName = commonName
            return LiGenerateClientKeyPair(&config)
        }
        guard let keyPair else { return nil }
        defer { LiFreeClientKeyPair(keyPair) }
        guard let certPem = keyPair.pointee.clientCertPem,
              let keyPem = keyPair.pointee.clientKeyPem else { return nil }
        return PairingClientIdentity(clientCertPem: String(cString: certPem),
                                     clientKeyPem: String(cString: keyPem),
                                     uniqueId: PairingClientIdentity.generateUniqueId())
        #else
        return nil
        #endif
    }

    /// A pairing engine for one PIN. `appVersion` from server-info lets the
    /// C core skip its own server-info step; pass nil to let it fetch
    /// server-info itself (also the fallback when the reported version is
    /// rejected). The PIN is baked into the context: a regenerated PIN
    /// needs a fresh engine, which is why the transport restarts the whole
    /// exchange on PIN regeneration.
    public static func makeEngine(pin: String, identity: PairingClientIdentity,
                                  deviceName: String,
                                  appVersion: String?) -> PairingStepEngine? {
        #if os(iOS) || os(tvOS)
        return MoonlightPairingEngine(pin: pin, identity: identity,
                                      deviceName: deviceName, appVersion: appVersion)
        #else
        return nil
        #endif
    }
}

#if os(iOS) || os(tvOS)
/// `LiNextPairingStep` behind the `PairingStepEngine` seam. The context
/// copies every config string at allocation, so the Swift strings only need
/// to live for the allocate call.
final class MoonlightPairingEngine: PairingStepEngine {
    private var context: OpaquePointer?

    init?(pin: String, identity: PairingClientIdentity,
          deviceName: String, appVersion: String?) {
        let allocated: OpaquePointer? = pin.withCString { pinPtr in
            identity.clientCertPem.withCString { certPtr in
                identity.clientKeyPem.withCString { keyPtr in
                    identity.uniqueId.withCString { uniqueIdPtr in
                        deviceName.withCString { deviceNamePtr in
                            var config = PAIRING_CONFIG()
                            config.pin = pinPtr
                            config.clientCertPem = certPtr
                            config.clientKeyPem = keyPtr
                            config.uniqueId = uniqueIdPtr
                            config.clientDeviceName = deviceNamePtr
                            if let appVersion {
                                return appVersion.withCString { appVersionPtr in
                                    config.appVersion = appVersionPtr
                                    return LiAllocatePairingContext(&config)
                                }
                            }
                            return LiAllocatePairingContext(&config)
                        }
                    }
                }
            }
        }
        guard let allocated else { return nil }
        context = allocated
    }

    deinit {
        if let context { LiFreePairingContext(context) }
    }

    func nextStep(prevBody: Data?) -> PairingStep {
        guard let context else { return .finished(status: PairingStatus.failed) }
        var nextRequest: UnsafeMutablePointer<HTTP_REQUEST_DATA>?
        let status: Int32
        if let prevBody, !prevBody.isEmpty {
            status = prevBody.withUnsafeBytes { buffer in
                LiNextPairingStep(context, &nextRequest,
                                  buffer.bindMemory(to: UInt8.self).baseAddress,
                                  prevBody.count)
            }
        } else {
            status = LiNextPairingStep(context, &nextRequest, nil, 0)
        }
        guard status == PairingStatus.sendRequest, let request = nextRequest else {
            if let nextRequest { LiFreeHttpRequestData(nextRequest) }
            return .finished(status: status)
        }
        defer { LiFreeHttpRequestData(request) }
        let fields = request.pointee
        var postBody: Data?
        if let bodyPtr = fields.postBody, fields.postBodyLength > 0 {
            postBody = Data(bytes: bodyPtr, count: fields.postBodyLength)
        }
        return .send(PairingHTTPRequest(
            path: fields.path.map { String(cString: $0) } ?? "/pair",
            query: fields.query.map { String(cString: $0) },
            useHttps: fields.useHttps,
            unverifiedCertPem: fields.unverifiedCertPem.map { String(cString: $0) },
            timeoutMs: fields.timeoutMs,
            contentType: fields.contentType.map { String(cString: $0) },
            postBody: postBody))
    }
}
#endif

// MARK: - HTTP executor with mTLS and certificate pinning

public enum PairingTransportError: Error, Equatable {
    case invalidRequest
    case httpStatus(Int)
    case certificateMismatch
    case clientIdentityUnavailable
}

/// Performs the requests the pairing engine emits, plus the plain and mTLS
/// server-info fetches around it. One ephemeral session per executor;
/// requests run sequentially, so the pinned certificate for the current
/// request lives on the delegate and is set before each send.
///
/// Server trust: when the request carries a certificate to pin (or the
/// caller pins the stored paired certificate), the leaf certificate the
/// host presents must equal it byte for byte, otherwise the challenge is
/// cancelled. With no pin, standard CA and hostname validation applies.
/// Client certificate challenges answer with the Keychain identity built
/// from the stored PEM pair.
public final class PairingHTTPExecutor: @unchecked Sendable {
    private let hostAddress: String
    private let httpsPort: UInt16
    private let httpPort: UInt16
    private let delegate: PairingSessionDelegate
    private let session: URLSession
    private let lock = NSLock()
    private var currentTask: URLSessionDataTask?
    private var cancelRequested = false

    /// Whether the client identity could be installed in the Keychain for
    /// mTLS. Without it the final HTTPS pairchallenge cannot succeed, so
    /// the transport checks this before starting the exchange.
    public var clientIdentityAvailable: Bool { delegate.clientIdentity != nil }

    public init(hostAddress: String, httpsPort: UInt16, httpPort: UInt16 = 47989,
                identity: PairingClientIdentity?) {
        self.hostAddress = hostAddress
        self.httpsPort = httpsPort
        self.httpPort = httpPort
        delegate = PairingSessionDelegate(
            clientIdentity: identity.flatMap { PairingKeychainIdentity.install($0) })
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: delegate,
                             delegateQueue: nil)
    }

    /// Send one request. `pinnedServerCertPem` overrides the request's own
    /// pin (used for the already-paired HTTPS server-info check).
    public func send(_ request: PairingHTTPRequest,
                     pinnedServerCertPem: String? = nil) async throws -> Data {
        guard let urlRequest = request.urlRequest(hostAddress: hostAddress,
                                                  httpsPort: httpsPort,
                                                  httpPort: httpPort) else {
            throw PairingTransportError.invalidRequest
        }
        let pinPem = pinnedServerCertPem ?? request.unverifiedCertPem
        delegate.pinnedServerCertDer = pinPem.flatMap { PairingPEM.derData(fromPem: $0) }
        delegate.certificateMismatch = false
        // withLock, not lock/unlock: the latter are unavailable from async
        // contexts in Swift 6, and this send() is async.
        lock.withLock { cancelRequested = false }
        // Cancellation must reach the URLSession task itself: the
        // getservercert request blocks for up to 180 seconds, and a
        // restarted exchange (PIN regeneration, retry) must not leave the
        // old connection holding Sunshine's pairing session while the new
        // attempt starts. withTaskCancellationHandler plus the
        // cancelRequested flag close the create/assign race in cancel().
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: urlRequest) { [weak self] data, response, error in
                    self?.clearCurrentTask()
                    if let error {
                        if self?.delegate.certificateMismatch == true {
                            continuation.resume(throwing: PairingTransportError.certificateMismatch)
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    if let http = response as? HTTPURLResponse,
                       !(200..<300).contains(http.statusCode) {
                        continuation.resume(throwing: PairingTransportError.httpStatus(http.statusCode))
                        return
                    }
                    continuation.resume(returning: data ?? Data())
                }
                let shouldCancel = lock.withLock {
                    currentTask = task
                    return cancelRequested || Task.isCancelled
                }
                if shouldCancel { task.cancel() }
                task.resume()
            }
        } onCancel: { [weak self] in
            self?.cancel()
        }
    }

    public func cancel() {
        lock.lock()
        cancelRequested = true
        let task = currentTask
        lock.unlock()
        task?.cancel()
    }

    public func invalidate() {
        cancel()
        session.invalidateAndCancel()
    }

    private func clearCurrentTask() {
        lock.lock()
        currentTask = nil
        lock.unlock()
    }
}

final class PairingSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    let clientIdentity: SecIdentity?
    var pinnedServerCertDer: Data?
    var certificateMismatch = false

    init(clientIdentity: SecIdentity?) {
        self.clientIdentity = clientIdentity
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let pinned = pinnedServerCertDer else {
                // No pin: CA-issued certificate, standard validation.
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard let trust = challenge.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first,
                  (SecCertificateCopyData(leaf) as Data) == pinned else {
                certificateMismatch = true
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential,
                              URLCredential(trust: trust))
        case NSURLAuthenticationMethodClientCertificate:
            guard let clientIdentity,
                  let certificate = PairingKeychainIdentity.certificate(of: clientIdentity) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential,
                              URLCredential(identity: clientIdentity,
                                            certificates: [certificate],
                                            persistence: .none))
        default:
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// Installs the PEM client identity into the Keychain as a certificate item
/// plus a key item sharing a label/tag, then queries it back as a
/// `SecIdentity` for mTLS. Layout follows moonlight-ios' KeychainManager
/// (GPL-3.0); `kSecAttrApplicationLabel` is left unset so Security pairs
/// the key with the certificate by public-key hash.
enum PairingKeychainIdentity {
    private static let label = "org.nxnative.shell.moonlight-pairing.client"
    private static var keyTag: Data { Data(label.utf8) }

    static func install(_ identity: PairingClientIdentity) -> SecIdentity? {
        #if canImport(Security)
        guard let certDer = PairingPEM.derData(fromPem: identity.clientCertPem),
              let certificate = SecCertificateCreateWithData(nil, certDer as CFData) else {
            StreamingLog.record("identity install failed: client certificate PEM did not parse")
            return nil
        }
        // LiGenerateClientKeyPair emits a PKCS#8 PEM; SecKeyCreateWithData
        // wants the PKCS#1 RSAPrivateKey inside it, so unwrap first (see
        // PairingPEM.rsaPrivateKeyData). Feeding the PKCS#8 DER directly
        // failed on device: no SecKey, no synthesized identity, pairing
        // stopped at "client identity unavailable for mTLS" after a
        // successful server-info.
        guard let keyDer = PairingPEM.rsaPrivateKeyData(fromPem: identity.clientKeyPem) else {
            StreamingLog.record("identity install failed: client key PEM is not PKCS#8/PKCS#1 RSA")
            return nil
        }
        let keyAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var keyError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateWithData(keyDer as CFData,
                                                    keyAttributes as CFDictionary,
                                                    &keyError) else {
            StreamingLog.record("identity install failed: SecKeyCreateWithData \(String(describing: keyError?.takeRetainedValue()))")
            return nil
        }
        deleteItems()
        // Accessibility matches moonlight-ios' KeychainManager exactly for
        // the certificate/key pair (the identity JSON store above stays
        // ThisDeviceOnly); one less variable in identity synthesis.
        let certAttributes: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var certStatus = SecItemAdd(certAttributes as CFDictionary, nil)
        if certStatus == errSecDuplicateItem {
            _ = SecItemDelete([kSecClass as String: kSecClassCertificate,
                               kSecValueRef as String: certificate] as CFDictionary)
            certStatus = SecItemAdd(certAttributes as CFDictionary, nil)
        }
        guard certStatus == errSecSuccess else {
            StreamingLog.record("identity install failed: certificate Keychain add status=\(certStatus)")
            return nil
        }
        let keyItemAttributes: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privateKey,
            kSecAttrApplicationTag as String: keyTag,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var keyStatus = SecItemAdd(keyItemAttributes as CFDictionary, nil)
        if keyStatus == errSecDuplicateItem {
            _ = SecItemDelete([kSecClass as String: kSecClassKey,
                               kSecValueRef as String: privateKey] as CFDictionary)
            keyStatus = SecItemAdd(keyItemAttributes as CFDictionary, nil)
        }
        guard keyStatus == errSecSuccess else {
            StreamingLog.record("identity install failed: key Keychain add status=\(keyStatus)")
            deleteItems()
            return nil
        }
        let installed = queryIdentity()
        if installed != nil {
            StreamingLog.record("client identity installed for mTLS")
        }
        return installed
        #else
        return nil
        #endif
    }

    static func certificate(of identity: SecIdentity) -> SecCertificate? {
        #if canImport(Security)
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess else {
            return nil
        }
        return certificate
        #else
        return nil
        #endif
    }

    private static func deleteItems() {
        #if canImport(Security)
        _ = SecItemDelete([kSecClass as String: kSecClassCertificate,
                           kSecAttrLabel as String: label] as CFDictionary)
        _ = SecItemDelete([kSecClass as String: kSecClassKey,
                           kSecAttrApplicationTag as String: keyTag] as CFDictionary)
        #endif
    }

    private static func queryIdentity() -> SecIdentity? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecAttrApplicationTag as String: keyTag,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let result, CFGetTypeID(result) == SecIdentityGetTypeID() else {
            StreamingLog.record("identity install failed: identity query status=\(status)")
            return nil
        }
        return unsafeBitCast(result, to: SecIdentity.self)
        #else
        return nil
        #endif
    }
}
