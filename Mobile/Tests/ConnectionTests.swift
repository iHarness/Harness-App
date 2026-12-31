import Foundation

@main struct ConnectionTests {
    static func main() {
        let file = URL(fileURLWithPath: "/tmp/example.ipa")
        var plan = ConnectionPlan()
        for code: Int32 in [10,11,12,13,32,55,56,58,59,62,63,64,70] {
            precondition(!ConnectionPlan.canRepair(code))
        }
        for code: Int32 in [16,57] { precondition(ConnectionPlan.canRepair(code)) }
        for mode: Int32? in [nil,-3,-2,-1,0,3] {
            plan.prepare(.install(file))
            plan.approve(mode:mode)
            precondition(plan.take() == nil)
        }
        for mode: Int32 in [1,2] {
            plan.prepare(.install(file))
            plan.approve(mode:mode)
            precondition(plan.take() == .install(file))
            precondition(plan.take() == nil)
            plan.prepare(.renewAll)
            precondition(plan.take() == nil)
            plan.prepare(.renewAll)
            plan.approve(mode:mode)
            precondition(plan.take() == .renewAll)
        }
        let parts = URLComponents(url:ConnectionPlan.shortcut,resolvingAgainstBaseURL:false)!
        precondition(parts.queryItems == [URLQueryItem(name:"name",value:"Harness VPN")])
    }
}
