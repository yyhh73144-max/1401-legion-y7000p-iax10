import Foundation

enum SocketProtocol: String, CaseIterable, Identifiable, Sendable {
    case tcp = "TCP"
    case udp = "UDP"

    var id: String { rawValue }
}

struct NetworkConnection: Identifiable, Equatable, Sendable {
    let id: String
    let pid: Int32
    let processName: String
    let proto: SocketProtocol
    let localAddress: String
    let localPort: Int
    let remoteAddress: String
    let remotePort: Int
    let state: String
}
