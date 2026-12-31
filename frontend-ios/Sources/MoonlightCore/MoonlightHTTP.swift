import Foundation
#if os(iOS) || os(tvOS)
import MoonlightCommonC
#endif

/// Swift port of the Limelight HttpManager request seam (NXStream
/// Limelight/Network/HttpManager.m): server-info, app list, launch/resume and
/// quit requests against Sunshine, plus XML parsing of the replies. Pairing
/// itself lives in MoonlightPairing.swift (the vendored Pairing.c state
/// machine plus the mTLS/pinning executor); streaming still needs the
/// VideoDecoderRenderer port, so nothing here claims a stream is running.
public struct MoonlightHTTPClient: Sendable {
    public var hostAddress: String
    public var httpsPort: UInt16
    public var httpPort: UInt16
    public var uniqueId: String

    public init(host: StreamingHost, uniqueId: String) {
        hostAddress = host.address
        httpsPort = host.httpsPort
        httpPort = 47989
        self.uniqueId = uniqueId
    }

    public init(hostAddress: String, httpsPort: UInt16 = 47984,
                httpPort: UInt16 = 47989, uniqueId: String) {
        self.hostAddress = hostAddress
        self.httpsPort = httpsPort
        self.httpPort = httpPort
        self.uniqueId = uniqueId
    }

    private func request(path: String, useHTTPS: Bool,
                         query: [URLQueryItem], timeout: TimeInterval) -> URLRequest? {
        var components = URLComponents()
        components.scheme = useHTTPS ? "https" : "http"
        components.host = hostAddress
        components.port = Int(useHTTPS ? httpsPort : httpPort)
        components.path = path
        components.queryItems = query
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        return request
    }

    /// Plain HTTP server-info, used before a certificate is pinned (kk 3:
    /// server-info is authoritative, Bonjour TXT is not depended on).
    public func httpServerInfoRequest(fastFail: Bool = false) -> URLRequest? {
        request(path: "/serverinfo", useHTTPS: false, query: [],
                timeout: fastFail ? 2 : 5)
    }

    public func serverInfoRequest(fastFail: Bool = false) -> URLRequest? {
        request(path: "/serverinfo", useHTTPS: true,
                query: [URLQueryItem(name: "uniqueid", value: uniqueId)],
                timeout: fastFail ? 2 : 5)
    }

    public func appListRequest() -> URLRequest? {
        request(path: "/applist", useHTTPS: true,
                query: [URLQueryItem(name: "uniqueid", value: uniqueId)],
                timeout: 5)
    }

    public func quitRequest() -> URLRequest? {
        request(path: "/cancel", useHTTPS: true,
                query: [URLQueryItem(name: "uniqueid", value: uniqueId)],
                timeout: 30)
    }

    /// Launch/resume request for the picked host app. The trailing query
    /// parameters come from moonlight-common-c on iOS/tvOS where the C core
    /// links; on macOS there is no OpenSSL slice, so the seam is inert.
    public func launchRequest(verb: String, appId: String,
                              configuration: StreamingConfiguration,
                              riKeyHex: String, riKeyId: Int) -> URLRequest? {
        guard verb == "launch" || verb == "resume", !appId.isEmpty else { return nil }
        let fps = configuration.frameRate
        var query = [
            URLQueryItem(name: "uniqueid", value: uniqueId),
            URLQueryItem(name: "appid", value: appId),
            URLQueryItem(name: "mode",
                         value: "\(configuration.width)x\(configuration.height)x\(fps)"),
            URLQueryItem(name: "additionalStates", value: "1"),
            URLQueryItem(name: "sops", value: "0"),
            URLQueryItem(name: "rikey", value: riKeyHex),
            URLQueryItem(name: "rikeyid", value: String(riKeyId)),
            URLQueryItem(name: "localAudioPlayMode",
                         value: configuration.playAudioOnPC ? "1" : "0"),
        ]
        #if os(iOS) || os(tvOS)
        if let extra = LiGetLaunchUrlQueryParameters() {
            let suffix = String(cString: extra)
            for pair in suffix.split(separator: "&") where !pair.isEmpty {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    query.append(URLQueryItem(name: String(parts[0]),
                                              value: String(parts[1])))
                }
            }
        }
        #endif
        return request(path: "/\(verb)", useHTTPS: true, query: query, timeout: 30)
    }

    /// Fetch and parse plain-HTTP server-info. Real network I/O, no pairing
    /// or streaming implied.
    public func fetchServerInfo(session: URLSession = .shared,
                                completion: @escaping @Sendable (Result<StreamingServerInfo, StreamingFailure>) -> Void) {
        guard let request = httpServerInfoRequest() else {
            completion(.failure(.hostUnreachable))
            return
        }
        session.dataTask(with: request) { data, _, error in
            guard error == nil, let data,
                  let info = MoonlightXML.parseServerInfo(data) else {
                completion(.failure(.hostUnreachable))
                return
            }
            completion(.success(info))
        }.resume()
    }
}

/// One entry from the host app list reply.
public struct StreamingHostAppEntry: Equatable, Sendable {
    public var id: String
    public var title: String
    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// XML reply parsing for server-info and app list, Foundation XMLParser only.
/// (The pairing exchange parses its own replies inside Pairing.c.)
public enum MoonlightXML {
    public static func parseServerInfo(_ data: Data) -> StreamingServerInfo? {
        let fields = parseFields(data)
        guard !fields.isEmpty else { return nil }
        var info = StreamingServerInfo()
        info.hostName = fields["hostname"]
        info.serverId = fields["uniqueid"]
        if let port = fields["HttpsPort"], let value = UInt16(port) {
            info.httpsPort = value
        }
        if let paired = fields["PairStatus"] {
            info.isPaired = paired == "1"
        }
        if let codec = fields["ServerCodecModeSupport"], let value = Int(codec) {
            // SCM_HEVC from Limelight.h.
            info.supportsHEVC = value & 0x00000100 != 0
        }
        info.appVersion = fields["appversion"]
        info.state = fields["state"]
        return info
    }

    public static func parseAppList(_ data: Data) -> [StreamingHostAppEntry] {
        let delegate = AppListDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [] }
        return delegate.apps
    }

    static func parseFields(_ data: Data) -> [String: String] {
        let delegate = FieldDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [:] }
        return delegate.fields
    }

    private final class FieldDelegate: NSObject, XMLParserDelegate {
        var fields: [String: String] = [:]
        private var current: String?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String]) {
            current = elementName
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            if current == elementName {
                fields[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            current = nil
        }
    }

    private final class AppListDelegate: NSObject, XMLParserDelegate {
        var apps: [StreamingHostAppEntry] = []
        private var current: String?
        private var text = ""
        private var title: String?
        private var id: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String]) {
            if elementName == "App" {
                title = nil
                id = nil
            }
            current = elementName
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "AppTitle": title = value
            case "ID": id = value
            case "App":
                if let title, let id {
                    apps.append(StreamingHostAppEntry(id: id, title: title))
                }
            default: break
            }
            current = nil
        }
    }
}

/// Transport backed by the real HTTP seam above and the pairing exchange in
/// MoonlightPairing.swift, and the core's default: Moonlight is linked into
/// the frontend-ios build, so connecting fetches real server-info and runs
/// the real Sunshine pairing handshake when the host is not paired yet.
///
/// After pairing succeeds (or the host already knows this client) it stops
/// at `.rendererUnavailable`: applist/launch and video decoding are the
/// next step and are not wired yet, so it never pretends to stream. On
/// macOS the C pairing core does not link (no OpenSSL/expat slices), so an
/// unpaired host honestly reports `.pairingUnavailable` there.
public final class LimelightTransport: MoonlightTransport, @unchecked Sendable {
    /// Stable alphanumeric client id sent as `uniqueid`. Taken from the
    /// stored client identity when there is one, so it survives relaunches
    /// and stays the id Sunshine paired against.
    public let uniqueId: String
    private let store: PairingCredentialStore
    private let lock = NSLock()
    private var generation = 0
    /// Identity kept in memory so a Keychain save failure does not mint a
    /// fresh client certificate on every retry (Sunshine would see a new
    /// client each time and the paired list would grow/conflict).
    private var cachedIdentity: PairingClientIdentity?
    private var attempt: Attempt?
    private var task: Task<Void, Never>?
    private var executor: PairingHTTPExecutor?

    private struct Attempt {
        var host: StreamingHost
        var configuration: StreamingConfiguration
        var events: @Sendable (StreamingTransportEvent) -> Void
    }

    public init(uniqueId: String? = nil,
                store: PairingCredentialStore = KeychainPairingCredentialStore()) {
        self.store = store
        self.uniqueId = uniqueId
            ?? store.loadIdentity()?.uniqueId
            ?? PairingClientIdentity.generateUniqueId()
    }

    public var isAvailable: Bool { true }   // linked in; an unpaired macOS host reports pairingUnavailable

    /// Why pairing cannot run where the C core is not linked, for the page copy.
    public var unavailableFailure: StreamingFailure { .pairingUnavailable }

    public func fetchServerInfo(host: StreamingHost,
                                completion: @escaping @Sendable (Result<StreamingServerInfo, StreamingFailure>) -> Void) {
        MoonlightHTTPClient(host: host, uniqueId: uniqueId)
            .fetchServerInfo(completion: completion)
    }

    public func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                               events: @escaping @Sendable (StreamingTransportEvent) -> Void) {
        start(Attempt(host: host, configuration: configuration, events: events),
              pin: configuration.pairingPin)
    }

    /// The core regenerated the PIN after its 120-second timeout. The PIN is
    /// baked into the C pairing context (salt and derived key), so the only
    /// correct move is to cancel the waiting exchange and restart it with
    /// the fresh PIN; the old PIN is never reused. If the host still holds
    /// the previous pairing session it answers already-in-progress, which
    /// surfaces as `.pairingInProgress` instead of a silent hang.
    public func pairingPinRegenerated(_ pin: String) {
        lock.lock()
        guard var current = attempt else {
            lock.unlock()
            return
        }
        current.configuration.pairingPin = pin
        lock.unlock()
        start(current, pin: pin)
    }

    public func disconnect() {
        lock.lock()
        generation += 1
        attempt = nil
        let oldTask = task
        let oldExecutor = executor
        task = nil
        executor = nil
        lock.unlock()
        oldTask?.cancel()
        oldExecutor?.invalidate()
    }

    public func sendController(_ state: StreamingControllerState) {}

    // MARK: - Attempt lifecycle

    private func start(_ attempt: Attempt, pin: String?) {
        lock.lock()
        generation += 1
        let currentGeneration = generation
        self.attempt = attempt
        let oldTask = task
        let oldExecutor = executor
        executor = nil
        task = Task { [weak self] in
            await self?.run(generation: currentGeneration, attempt: attempt, pin: pin)
        }
        lock.unlock()
        oldTask?.cancel()
        oldExecutor?.invalidate()
    }

    private func isCurrent(_ candidate: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return candidate == generation
    }

    private func register(executor newExecutor: PairingHTTPExecutor,
                          generation candidate: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard candidate == generation else { return false }
        executor = newExecutor
        return true
    }

    private func finishAttempt(generation candidate: Int) {
        lock.lock()
        guard candidate == generation else {
            lock.unlock()
            return
        }
        attempt = nil
        task = nil
        let finishedExecutor = executor
        executor = nil
        lock.unlock()
        finishedExecutor?.invalidate()
    }

    // MARK: - Pair and connect

    private func run(generation: Int, attempt: Attempt, pin: String?) async {
        defer { finishAttempt(generation: generation) }
        let emit: @Sendable (StreamingTransportEvent) -> Void = { [weak self] event in
            guard let self, self.isCurrent(generation) else { return }
            attempt.events(event)
        }
        let host = attempt.host
        StreamingLog.record("attempt start host=\(host.address) httpsPort=\(host.httpsPort) pairedRecord=\(store.loadRecord(address: host.address) != nil)")

        // Client identity: generate once, keep in the Keychain, and cache
        // it in memory so a store failure neither stops pairing before
        // getservercert nor mints a fresh certificate on every retry.
        // NSLock.lock/unlock are unavailable from async contexts (Swift 6);
        // withLock is the synchronous scoped form and keeps the same mutual
        // exclusion without holding the lock across a suspension point.
        let cached = lock.withLock { cachedIdentity }
        var identity = store.loadIdentity() ?? cached
        if identity == nil {
            guard var generated = PairingCoreFactory.generateIdentity() else {
                StreamingLog.record("identity generation unavailable")
                emit(.failed(.pairingUnavailable))
                return
            }
            generated.uniqueId = uniqueId
            if !store.saveIdentity(generated) {
                // Keep pairing with the in-memory identity instead of
                // failing before getservercert is ever sent (which left
                // the Mac rejecting a PIN with no pending request). The
                // cache makes retries reuse this same certificate.
                StreamingLog.record("identity Keychain save failed, keeping in memory")
            }
            identity = generated
        }
        guard let identity = identity else {
            emit(.failed(.pairingUnavailable))
            return
        }
        lock.withLock { cachedIdentity = identity }
        // The stored identity's uniqueId is authoritative once an identity
        // exists; never silently swap it under the paired certificate.
        let effectiveUniqueId = identity.uniqueId

        var activeExecutor = PairingHTTPExecutor(hostAddress: host.address,
                                                 httpsPort: host.httpsPort,
                                                 identity: identity)
        guard register(executor: activeExecutor, generation: generation) else {
            activeExecutor.invalidate()
            return
        }

        // Server-info first (kk 3: authoritative for https port, pairing
        // state and codec; the manual address stays valid either way).
        let info: StreamingServerInfo
        do {
            let data = try await activeExecutor.send(PairingHTTPRequest(
                path: "/serverinfo", query: "uniqueid=\(effectiveUniqueId)",
                useHttps: false, timeoutMs: 5000))
            guard let parsed = MoonlightXML.parseServerInfo(data) else {
                StreamingLog.record("serverinfo reply did not parse")
                emit(.pairingOutcome(.authFailed))
                return
            }
            info = parsed
        } catch {
            StreamingLog.record("serverinfo fetch failed: \(error)")
            if isCurrent(generation) {
                // An HTTP refusal is the Mac answering, not silence.
                if let transportError = error as? PairingTransportError,
                   case .httpStatus = transportError {
                    emit(.pairingOutcome(.authFailed))
                } else {
                    emit(.pairingOutcome(.unreachable))
                }
            }
            return
        }
        StreamingLog.record("serverinfo appversion=\(info.appVersion ?? "nil") paired=\(info.isPaired.map { String(describing: $0) } ?? "nil") httpsPort=\(info.httpsPort.map { String(describing: $0) } ?? "nil") serverId=\(info.serverId ?? "nil")")
        emit(.serverInfo(info))
        let httpsPort = info.httpsPort ?? host.httpsPort
        if httpsPort != host.httpsPort {
            let replacement = PairingHTTPExecutor(hostAddress: host.address,
                                                  httpsPort: httpsPort,
                                                  identity: identity)
            guard register(executor: replacement, generation: generation) else {
                replacement.invalidate()
                return
            }
            activeExecutor.invalidate()
            activeExecutor = replacement
        }

        // Already paired with this host: prove it with an mTLS HTTPS
        // server-info pinned to the stored certificate, and skip pairing.
        // A stale record (host unpaired us, certificate rotated) falls
        // through to a fresh pairing, which overwrites the record.
        if let record = store.loadRecord(address: host.address),
           await isAlreadyPaired(executor: activeExecutor, record: record,
                                 uniqueId: effectiveUniqueId) {
            emit(.paired(serverId: info.serverId))
            emit(.failed(.rendererUnavailable))
            return
        }

        guard activeExecutor.clientIdentityAvailable else {
            StreamingLog.record("client identity unavailable for mTLS")
            emit(.pairingOutcome(.authFailed))
            return
        }


        // Pairing exchange. The core generated the PIN; it is reported to
        // the page only when getservercert is dispatched (below), so the
        // user cannot type it on the Mac before a pending pairing exists.
        let pairingPin = pin ?? PairingPINSession.randomPIN()
        let deviceName = attempt.configuration.platform == .appleTV
            ? "NX2Apple-AppleTV" : "NX2Apple-iPhone"
        // Prefer skipping the C core's own server-info step with the
        // version we already fetched; if the core rejects that version,
        // retry letting it fetch server-info itself.
        // Sunshine keys pending pairing sessions by uniqueid and keeps a
        // session for five minutes; there is no /unpair route to clear one
        // (verified against Sunshine v2026.914 nvhttp routes), and a second
        // getservercert with the same uniqueid is refused 409 paired=0.
        // A cancelled or failed attempt therefore blocked every retry with
        // the stable identity id, and the PIN typed on the Mac landed on
        // the stale session (different salt) and was rejected. Pair with a
        // fresh uniqueid per attempt instead: the certificate is the paired
        // identity Sunshine authorizes, not the uniqueid.
        var pairingIdentity = identity
        pairingIdentity.uniqueId = PairingClientIdentity.generateUniqueId()
        let engine = PairingCoreFactory.makeEngine(pin: pairingPin, identity: pairingIdentity,
                                                   deviceName: deviceName,
                                                   appVersion: info.appVersion)
            ?? PairingCoreFactory.makeEngine(pin: pairingPin, identity: pairingIdentity,
                                             deviceName: deviceName,
                                             appVersion: nil)
        guard let engine else {
            StreamingLog.record("pairing engine allocation failed")
            emit(.failed(PairingCoreFactory.isAvailable
                         ? .authFailed : .pairingUnavailable))
            return
        }
        let result = await PairingExchange.run(
            engine: engine,
            send: { request in
                // Stage log without PIN/cert material: path + phrase only,
                // so the phone log shows exactly which exchange step stalls.
                let phrase = request.query?.split(separator: "&")
                    .first { $0.hasPrefix("phrase=") }.map(String.init) ?? ""
                StreamingLog.record("pair request \(request.path) \(phrase) https=\(request.useHttps)")
                if request.path == "/pair",
                   request.query?.contains("phrase=getservercert") == true {
                    emit(.pairingPin(pairingPin))
                }
                return try await activeExecutor.send(request)
            },
            isCancelled: { [weak self] in !(self?.isCurrent(generation) ?? false) })
        StreamingLog.record("pairing exchange finished: \(result)")
        switch result {
        case .cancelled:
            return
        case .paired(let serverCertPem):
            guard let serverCertPem else {
                // Success without a certificate to pin is not a usable
                // pairing; do not mark the host paired.
                emit(.pairingOutcome(.authFailed))
                return
            }
            let record = PairedHostRecord(address: host.address,
                                          serverId: info.serverId,
                                          serverCertPem: serverCertPem,
                                          httpsPort: httpsPort)
            guard store.saveRecord(record) else {
                emit(.pairingOutcome(.authFailed))
                return
            }
            emit(.pairingOutcome(.paired))
            // Paired and persisted. applist/launch and the video renderer
            // are the next step; stop honestly instead of pretending to
            // stream.
            emit(.failed(.rendererUnavailable))
        case .outcome(let outcome):
            emit(.pairingOutcome(outcome))
        case .failed(let failure):
            emit(.failed(failure))
        }
    }

    /// HTTPS server-info with the client identity, pinned to the stored
    /// server certificate. True only when the host answers PairStatus 1.
    private func isAlreadyPaired(executor: PairingHTTPExecutor,
                                 record: PairedHostRecord,
                                 uniqueId: String) async -> Bool {
        do {
            let data = try await executor.send(
                PairingHTTPRequest(path: "/serverinfo",
                                   query: "uniqueid=\(uniqueId)",
                                   useHttps: true, timeoutMs: 5000),
                pinnedServerCertPem: record.serverCertPem)
            return MoonlightXML.parseServerInfo(data)?.isPaired == true
        } catch {
            return false
        }
    }
}
