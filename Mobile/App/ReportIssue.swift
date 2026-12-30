import SwiftUI

struct ReportIssue: View {
    var errorCode:Int32 = 0
    @State private var review = false
    @Environment(\.openURL) private var openURL

    private var diagnostic:String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · Harness #\(PhoneRelease.current)" + (errorCode > 0 ? " · E\(errorCode)" : "")
    }
    private func send(_ include:Bool) {
        var url = URLComponents(string:"https://iharness.github.io/Harness-Website/report.html")!
        var fields = URLComponents()
        var items = [
            URLQueryItem(name:"platform",value:"iPhone"),
            URLQueryItem(name:"lang",value:AppLanguage.current),
            URLQueryItem(name:"version",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String)
        ]
        if include { items.append(URLQueryItem(name:"diagnostic",value:diagnostic)) }
        fields.queryItems = items
        url.percentEncodedFragment = fields.percentEncodedQuery
        if let destination = url.url { openURL(destination) }
    }
    var body: some View {
        Button { review = true } label: {
            Label(tr("Сообщить об ошибке"), systemImage: "exclamationmark.bubble")
        }.confirmationDialog(AppLanguage.choose("Добавить диагностику в черновик?","Додати діагностику до чернетки?","Add diagnostics to the draft?"),isPresented:$review,titleVisibility:.visible) {
            Button(AppLanguage.choose("Без диагностики","Без діагностики","Without diagnostics")) { send(false) }
            Button(AppLanguage.choose("Добавить эти данные","Додати ці дані","Include these details")) { send(true) }
            Button(tr("Отменить"),role:.cancel) {}
        } message: { Text(diagnostic) }
    }
}
