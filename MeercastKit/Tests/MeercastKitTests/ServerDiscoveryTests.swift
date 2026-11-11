import Foundation
import Synchronization
import Testing

@testable import MeercastKit

@Suite struct ServerDiscoveryTests {
    @Test func parsesServerDiscoveryInfo() {
        let data = Data(#"{"Address":"http://192.0.2.10:8096","Id":"server-1","Name":"Living room","EndpointAddress":null}"#.utf8)

        #expect(ServerDiscovery.parse(data) == DiscoveredServer(id: "server-1", name: "Living room", address: "http://192.0.2.10:8096"))
    }

    @Test func namesUnnamedServersByAddress() {
        let data = Data(#"{"Address":"http://192.0.2.10:8096","Id":"server-1","Name":""}"#.utf8)

        #expect(ServerDiscovery.parse(data)?.name == "http://192.0.2.10:8096")
    }

    @Test(arguments: [#"{"Id":"server-1","Name":"No address"}"#, #"{"Address":"http://192.0.2.10:8096"}"#, "who is JellyfinServer?"])
    func ignoresUnusableAnswers(_ answer: String) {
        #expect(ServerDiscovery.parse(Data(answer.utf8)) == nil)
    }

    @Test func isUnavailableWhenNothingCouldBeSent() async {
        // No address to send to, as when every send fails.
        let result = await ServerDiscovery.discover(hosts: [], port: ServerDiscovery.port, duration: .milliseconds(100), maxServers: 15)

        #expect(!result.isAvailable)
        #expect(result.servers.isEmpty)
    }

    @Test func findingNothingStaysAvailable() async throws {
        let responder = try UDPResponder(answers: [])
        let result = await ServerDiscovery.discover(hosts: [inet_addr("127.0.0.1")], port: responder.port, duration: .milliseconds(300), maxServers: 15)

        #expect(result.isAvailable)
        #expect(result.servers.isEmpty)
    }

    @Test func collectsAnswersDeduplicatedById() async throws {
        let responder = try UDPResponder(answers: [
            #"{"Address":"http://192.0.2.10:8096","Id":"server-1","Name":"Living room"}"#,
            #"{"Address":"http://192.0.2.10:8096","Id":"server-1","Name":"Living room"}"#,
            "not json",
            #"{"Address":"http://192.0.2.11:8096","Id":"server-2","Name":"Office"}"#,
        ])

        let result = await ServerDiscovery.discover(hosts: [inet_addr("127.0.0.1")], port: responder.port, duration: .seconds(1), maxServers: 15)

        #expect(result.isAvailable)
        #expect(result.servers.map(\.id) == ["server-1", "server-2"])
        #expect(responder.receivedMessage == ServerDiscovery.message)
    }
}

/// A loopback UDP socket that answers the first datagram it receives
/// within 3 seconds.
private final class UDPResponder: @unchecked Sendable {
    let port: UInt16
    private let socketHandle: Int32
    private let received = Mutex<String?>(nil)

    var receivedMessage: String? {
        received.withLock { $0 }
    }

    init(answers: [String]) throws {
        let socketHandle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)

        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(socketHandle, address, length) == 0 && getsockname(socketHandle, address, &length) == 0
            }
        }

        guard socketHandle >= 0, bound else {
            throw MeercastError("Unable to bind the UDP responder.")
        }

        self.socketHandle = socketHandle
        port = UInt16(bigEndian: address.sin_port)

        var timeout = timeval(tv_sec: 3, tv_usec: 0)

        setsockopt(socketHandle, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 256)
            var sender = sockaddr_storage()
            var senderLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sender in
                    recvfrom(socketHandle, &buffer, buffer.count, 0, sender, &senderLength)
                }
            }

            guard count > 0 else {
                return
            }

            self.received.withLock { $0 = String(decoding: buffer[0..<count], as: UTF8.self) }

            for answer in answers {
                let payload = Array(answer.utf8)

                _ = withUnsafePointer(to: &sender) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sender in
                        sendto(socketHandle, payload, payload.count, 0, sender, senderLength)
                    }
                }
            }
        }
    }

    deinit {
        close(socketHandle)
    }
}
