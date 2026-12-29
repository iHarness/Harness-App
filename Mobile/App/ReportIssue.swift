import SwiftUI

struct ReportIssue: View {
    var body: some View {
        Link(destination: URL(string:"https://github.com/iHarness/Harness-Website/issues/new?template=bug.yml")!) {
            Label(tr("Сообщить об ошибке"),systemImage:"exclamationmark.bubble")
        }
    }
}
