import Foundation

/// A Jellyfin server that answered the local discovery broadcast.
public struct DiscoveredServer: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var address: String

    public init(id: String, name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }
}

/// What a discovery run found, told apart from not being able to look.
public struct DiscoveryResult: Equatable, Sendable {
    public var servers: [DiscoveredServer]
    /// `false` when the broadcast could not be sent at all (no multicast
    /// entitlement, no network), so there is nothing to search for; `true`
    /// with no servers means the network was asked and nobody answered.
    public var isAvailable: Bool

    public init(servers: [DiscoveredServer] = [], isAvailable: Bool = true) {
        self.servers = servers
        self.isAvailable = isAvailable
    }

    static let unavailable = DiscoveryResult(isAvailable: false)
}

/// Jellyfin's local server discovery: a UDP broadcast of
/// "who is JellyfinServer?" to port 7359, answered by each server with a
/// JSON `ServerDiscoveryInfo`.
///
/// On iOS and tvOS devices, sending broadcasts requires the
/// `com.apple.developer.networking.multicast` entitlement. Without it (or
/// without a usable network) every send fails and discovery reports itself
/// unavailable (`DiscoveryResult.isAvailable`); manual entry still works.
public enum ServerDiscovery {
    static let message = "who is JellyfinServer?"
    static let port: UInt16 = 7359

    /// Broadcasts once and collects answers for `duration`, de-duplicated by
    /// server id, in the order they arrive.
    public static func discover(duration: Duration = .seconds(2), maxServers: Int = 15) async -> DiscoveryResult {
        await discover(hosts: broadcastAddresses(), port: port, duration: duration, maxServers: maxServers)
    }

    /// `hosts` are in network byte order; tests point them at a loopback
    /// responder.
    static func discover(hosts: [in_addr_t], port: UInt16, duration: Duration, maxServers: Int) async -> DiscoveryResult {
        await Task.detached(priority: .userInitiated) {
            broadcast(hosts: hosts, port: port, duration: duration, maxServers: maxServers)
        }.value
    }

    /// The limited broadcast leaves through a single interface, which may
    /// not be the local network (a VPN, say), so every broadcast-capable
    /// IPv4 interface's subnet broadcast address is asked too.
    private static func broadcastAddresses() -> [in_addr_t] {
        var addresses = [INADDR_BROADCAST]
        var interfaces: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&interfaces) == 0 else {
            return addresses
        }

        defer { freeifaddrs(interfaces) }

        for interface in sequence(first: interfaces, next: { $0?.pointee.ifa_next }).compactMap(\.self) {
            let flags = Int32(interface.pointee.ifa_flags)

            guard
                flags & (IFF_UP | IFF_RUNNING | IFF_BROADCAST) == IFF_UP | IFF_RUNNING | IFF_BROADCAST,
                flags & IFF_LOOPBACK == 0,
                interface.pointee.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET),
                let broadcast = interface.pointee.ifa_dstaddr
            else {
                continue
            }

            let address = broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }

            if !addresses.contains(address) {
                addresses.append(address)
            }
        }

        return addresses
    }

    /// Parses one discovery answer; `nil` for anything that is not a
    /// usable `ServerDiscoveryInfo`.
    static func parse(_ data: Data) -> DiscoveredServer? {
        struct Info: Decodable {
            var address: String?
            var id: String?
            var name: String?

            enum CodingKeys: String, CodingKey {
                case address = "Address"
                case id = "Id"
                case name = "Name"
            }
        }

        guard
            let info = try? JSONDecoder().decode(Info.self, from: data),
            let id = info.id, !id.isEmpty,
            let address = info.address, !address.isEmpty
        else {
            return nil
        }

        return DiscoveredServer(id: id, name: info.name.flatMap { $0.isEmpty ? nil : $0 } ?? address, address: address)
    }

    private static func broadcast(hosts: [in_addr_t], port: UInt16, duration: Duration, maxServers: Int) -> DiscoveryResult {
        let socketHandle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)

        guard socketHandle >= 0 else {
            Log.warn("discovery.socket_failed", ["errno": errno])
            return .unavailable
        }

        defer { close(socketHandle) }

        var enabled: Int32 = 1
        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 250_000)

        setsockopt(socketHandle, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketHandle, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        let payload = Array(message.utf8)
        let sentCount = hosts.count { host in
            var address = sockaddr_in()

            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = host

            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    sendto(socketHandle, payload, payload.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            } >= 0
        }

        guard sentCount > 0 else {
            // Typically a missing multicast entitlement or no network.
            Log.warn("discovery.broadcast_failed", ["errno": errno])
            return .unavailable
        }

        let deadline = ContinuousClock.now + duration
        var servers: [DiscoveredServer] = []
        var buffer = [UInt8](repeating: 0, count: 2048)

        while ContinuousClock.now < deadline, servers.count < maxServers, !Task.isCancelled {
            let received = recv(socketHandle, &buffer, buffer.count, 0)

            guard received > 0, let server = parse(Data(buffer[0..<received])) else {
                continue
            }

            if !servers.contains(where: { $0.id == server.id }) {
                servers.append(server)
            }
        }

        Log.info("discovery.finished", ["addressCount": hosts.count, "sentCount": sentCount, "serverCount": servers.count])

        return DiscoveryResult(servers: servers)
    }
}
