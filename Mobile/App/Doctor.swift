import SwiftUI
import Network

final class RouteMonitor: ObservableObject {
    @Published var route = ""
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let route = path.status != .satisfied ? "offline" :
                path.usesInterfaceType(.wifi) ? "Wi-Fi" :
                path.usesInterfaceType(.cellular) ? "4G/5G" : "VPN"
            DispatchQueue.main.async { self?.route = route }
        }
        monitor.start(queue:DispatchQueue(label:"Harness.Route"))
    }
    deinit { monitor.cancel() }
}

struct DoctorPanel: View {
    let route: String
    let results: [String]
    let check: () -> Void
    var body: some View {
        Section {
            Button(action:check) {
                Label(AppLanguage.choose("Проверить и исправить","Перевірити та виправити","Check and fix"),systemImage:"stethoscope")
            }
            if !results.isEmpty {
                if route == "offline" {
                    Text(AppLanguage.choose("Включи интернет","Увімкни інтернет","Connect to the internet")).foregroundStyle(.orange)
                } else if !route.isEmpty { Text(route) }
                ForEach(results,id:\.self) { result in
                    Label(result,systemImage:"checkmark.circle").font(.subheadline)
                }
            }
        } footer: {
            Text(AppLanguage.choose("Проверим подключение и сертификаты Apple. Может понадобиться код входа.",
                "Перевіримо з’єднання й сертифікати Apple. Може знадобитися код входу.",
                "Checks your connection and Apple certificates. Apple may ask for a sign-in code."))
        }
    }
}
