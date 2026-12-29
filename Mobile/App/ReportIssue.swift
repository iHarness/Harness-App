import SwiftUI

struct ReportIssue: View {
    private var destination: URL {
        let page = URL(string: "https://iharness.github.io/Harness-Website/report.html")!
        var fields = URLComponents()
        fields.queryItems = [
            URLQueryItem(name: "platform", value: "iPhone"),
            URLQueryItem(name: "lang", value: AppLanguage.current),
            URLQueryItem(name: "version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        ]
        var url = URLComponents(url: page, resolvingAgainstBaseURL: false)
        url?.percentEncodedFragment = fields.percentEncodedQuery
        return url?.url ?? page
    }

    var body: some View {
        Link(destination: destination) {
            Label(tr("Сообщить об ошибке"), systemImage: "exclamationmark.bubble")
        }
    }
}
