import SwiftUI

struct AnnouncementView:View {
    private struct Note:Decodable {
        let id:String
        let text:[String:String]
        let firstBuild, lastBuild:Int
        let until:TimeInterval
    }
    @State private var note:Note?
    @AppStorage("closedNote") private var closed = ""
    var body:some View {
        Group {
            if let note, note.id != closed, let text = note.text[AppLanguage.current] ?? note.text["en"] {
                HStack(alignment:.top) {
                    Image(systemName:"megaphone.fill").foregroundStyle(.tint)
                    Text(verbatim:text).font(.subheadline).frame(maxWidth:.infinity,alignment:.leading)
                    Button { closed = note.id } label: { Image(systemName:"xmark.circle.fill") }
                        .accessibilityLabel(tr("Закрыть"))
                }.padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:18)).padding(.bottom,20)
            } else { Color.clear.frame(height:0) }
        }.task {
            let url = URL(string:"https://iharness.github.io/Harness-Website/notice.json")!
            guard let (data,response) = try? await URLSession.shared.data(from:url),
                  response.url == url, data.count < 8192,
                  let item = try? JSONDecoder().decode(Note.self,from:data),
                  !item.id.isEmpty, item.id.count < 80, item.text.values.allSatisfy({$0.count <= 360}),
                  item.firstBuild <= PhoneRelease.current, item.lastBuild >= PhoneRelease.current,
                  item.until > Date.now.timeIntervalSince1970 else { return }
            note = item
        }
    }
}
