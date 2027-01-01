import Foundation
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(WinSDK)
    import WinSDK
#endif

#if os(Windows)
    private typealias Socket = SOCKET
#else
    private typealias Socket = Int32
#endif

/// TCP listener on 127.0.0.1 that shows whether anything tried to connect. Nothing leaves the machine.
/// It accepts and closes at once, so a client that does connect is not left waiting.
final class LoopbackListener: Sendable {
    let port: UInt16
    private let descriptor: Socket
    private let connections = Atomic<Int>(0)
    private let stopping = Atomic<Bool>(false)

    init?() {
        #if canImport(Darwin)
            let type = SOCK_STREAM
        #elseif os(Windows)
            let type = SOCK_STREAM
            var library = WSADATA()
            guard WSAStartup(0x0202, &library) == 0 else { return nil }
        #else
            let type = Int32(SOCK_STREAM.rawValue)
        #endif
        let descriptor = socket(AF_INET, type, 0)
        guard Self.isOpen(descriptor) else { return nil }
        var address = sockaddr_in()
        address.sin_family = numericCast(AF_INET)
        withUnsafeMutableBytes(of: &address.sin_addr) { $0.copyBytes(from: [127, 0, 0, 1]) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0
                    && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard ready, Self.doesNotWait(descriptor) else {
            Self.shut(descriptor)
            return nil
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while !stopping.load(ordering: .relaxed) {
                acceptPending()
                Thread.sleep(forTimeInterval: 0.001)
            }
            Self.shut(descriptor)
        }
    }

    #if os(Windows)
        private static func isOpen(_ socket: Socket) -> Bool { socket != Socket.max }  // INVALID_SOCKET
        private static func shut(_ socket: Socket) { _ = closesocket(socket) }
        private static func doesNotWait(_ socket: Socket) -> Bool {
            var yes: u_long = 1
            return ioctlsocket(socket, Int32(bitPattern: 0x8004_667E), &yes) == 0  // FIONBIO
        }
    #else
        private static func isOpen(_ socket: Socket) -> Bool { socket >= 0 }
        private static func shut(_ socket: Socket) { _ = close(socket) }
        private static func doesNotWait(_ socket: Socket) -> Bool { fcntl(socket, F_SETFL, O_NONBLOCK) == 0 }
    #endif

    func stop() {
        stopping.store(true, ordering: .relaxed)
    }

    private func acceptPending() {
        let accepted = accept(descriptor, nil, nil)
        guard Self.isOpen(accepted) else { return }
        connections.wrappingAdd(1, ordering: .sequentiallyConsistent)
        Self.shut(accepted)
    }

    var wasContacted: Bool {
        Thread.sleep(forTimeInterval: 0.05)  // a connection made just now is still in the accept queue
        return connections.load(ordering: .sequentiallyConsistent) > 0
    }
}
