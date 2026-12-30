import Foundation
#if os(iOS) || os(tvOS)
import MoonlightCommonC
#endif

/// Swift port of the Limelight HttpManager request seam (NXStream
/// Limelight/Network/HttpManager.m): server-info, app list, launch/resume and
/// quit requests against Sunshine, plus XML parsing of the replies. This is
/// the part of the transport that can be real today. Pairing still needs the
/// expat-backed Pairing.c (excluded, see MoonlightCommonC/README.md) and a
/// pinned-certificate HTTPS session, and streaming still needs the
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

/// XML reply parsing for server-info and app list, Foundation XMLParser only
/// (the C pairing parser is the expat-backed one, still excluded).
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

/// Transport backed by the real HTTP seam above, and the core's default:
/// Moonlight is linked into the frontend-ios build, so pairing starts with a
/// real server-info fetch. The expat pairing exchange and the video renderer
/// are not wired yet, so after server-info it honestly reports
/// `.pairingUnavailable` instead of pretending to pair or stream.
public final class LimelightTransport: MoonlightTransport {
    public let uniqueId: String
    private var task: URLSessionDataTask?

    public init(uniqueId: String = UUID().uuidString) {
        self.uniqueId = uniqueId
    }

    public var isAvailable: Bool { true }   // linked in; the pairing step itself reports pairingUnavailable

    /// Why this build cannot pair yet, for the page copy.
    public var unavailableFailure: StreamingFailure { .pairingUnavailable }

    public func fetchServerInfo(host: StreamingHost,
                                completion: @escaping @Sendable (Result<StreamingServerInfo, StreamingFailure>) -> Void) {
        MoonlightHTTPClient(host: host, uniqueId: uniqueId)
            .fetchServerInfo(completion: completion)
    }

    public func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                               events: @escaping @Sendable (StreamingTransportEvent) -> Void) {
        fetchServerInfo(host: host) { result in
            switch result {
            case .success(let info):
                events(.serverInfo(info))
                events(.failed(.pairingUnavailable))
            case .failure(let failure):
                events(.failed(failure))
            }
        }
    }

    public func disconnect() {
        task?.cancel()
        task = nil
    }

    public func sendController(_ state: StreamingControllerState) {}
}
