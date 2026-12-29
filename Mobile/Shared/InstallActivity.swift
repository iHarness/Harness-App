import ActivityKit

struct InstallActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let stage: String
        let percent: Int?
    }
}
