import Foundation

/// One Mac that can stream its launcher library, as the streaming page lists it.
/// Mirrors the fields the UI contract needs (zhou item 4): a stable identity, the address the
/// player picked or Bonjour found, whether it is paired, and whether it is seen online.
/// The full Limelight `TemporaryHost` carries more (certificates, codec support, app list);
/// those stay inside the transport until the page needs them.
public struct StreamingHost: Identifiable, Equatable, Sendable {
    /// Address or Bonjour service name, exactly as saved under `streaming.hosts` before.
    public var id: String { address }
    public var address: String
    public var name: String
    public var httpsPort: UInt16
    /// True once pairing with this host succeeded on this device (persisted by the core).
    public var isPaired: Bool
    /// True when Bonjour currently sees the host on this network.
    public var isOnline: Bool
    /// Sunshine server identity, known after the first server-info reply. Nil until then.
    public var serverId: String?

    public init(address: String, name: String? = nil, httpsPort: UInt16 = 47984,
                isPaired: Bool = false, isOnline: Bool = false, serverId: String? = nil) {
        self.address = address
        self.name = name ?? address
        self.httpsPort = httpsPort
        self.isPaired = isPaired
        self.isOnline = isOnline
        self.serverId = serverId
    }
}

/// Where host discovery is, for the page's searching / found / none states.
public enum StreamingDiscovery: Equatable, Sendable {
    case searching
    case found([StreamingHost])
    case none
    case failed(String)
}
