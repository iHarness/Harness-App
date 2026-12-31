import Foundation

// A return from Shortcuts is not proof of a working tunnel. Only the
// tunnel probe can release a pending foreground operation.
struct ConnectionPlan {
    static let shortcut = URL(string: "shortcuts://run-shortcut?name=Harness%20VPN")!
    static let local = URL(string: "localdevvpn://enable")!
    static func canRepair(_ code: Int32) -> Bool { code == 16 || code == 57 }
    static func connected(_ mode: Int32?) -> Bool { mode == 1 || mode == 2 }

    enum Operation: Equatable {
        case install(URL)
        case renewAll
    }
    private(set) var pending: Operation?
    private var approved = false

    mutating func prepare(_ operation: Operation) {
        pending = operation
        approved = false
    }
    mutating func approve(mode: Int32?) {
        approved = Self.connected(mode)
    }
    mutating func take() -> Operation? {
        defer { self = Self() }
        return approved ? pending : nil
    }
}
