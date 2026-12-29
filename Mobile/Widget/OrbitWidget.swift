import WidgetKit
import SwiftUI

struct Entry: TimelineEntry {
    var date: Date
    var app: SignedApp?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, app: SignedApp(id: "orbit", name: "Harness", expiry: Date.now.addingTimeInterval(86400).timeIntervalSince1970))
    }

    func current() -> Entry {
        if let shared = Library.shared, let selection = try? String(contentsOf:shared.deletingLastPathComponent().appendingPathComponent("language.txt"),encoding:.utf8) {
            UserDefaults.standard.set(selection,forKey:AppLanguage.key)
        }
        let all = Library.load(Library.shared)
        let next = all.first { $0.deadline > Date.now } ?? all.last ?? Library.orbit
        return Entry(date: .now, app: next)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = current()
        let deadline = entry.app?.deadline ?? Date.distantFuture
        let next = deadline > .now ? min(deadline, Date.now.addingTimeInterval(3600)) : Date.now.addingTimeInterval(3600)
        var entries = [entry]
        if let app = entry.app, app.deadline.timeIntervalSince(entry.date) > 86400 {
            let days = ceil(app.deadline.timeIntervalSince(entry.date) / 86400)
            let transition = app.deadline.addingTimeInterval(-(days - 1) * 86400)
            if transition <= next { entries.append(Entry(date: transition, app: app)) }
        }
        completion(Timeline(entries: entries, policy: .after(next)))
    }
}

@main
struct OrbitWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrbitDeadline", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 7) {
                Label("Harness", systemImage: "circle.circle.fill").foregroundStyle(.blue).font(.headline)
                Link("@smokedevv",destination:URL(string:"https://github.com/smokedevv")!).font(.caption2).foregroundStyle(.blue)
                Spacer()
                if let app = entry.app {
                    Text(app.name).font(.subheadline.bold()).lineLimit(1)
                    if app.deadline.timeIntervalSince(entry.date) > 86400 {
                        Text(Remaining.display(app.deadline.timeIntervalSince(entry.date))).font(.title2.bold())
                    } else if app.deadline > entry.date {
                        Text(timerInterval: entry.date...app.deadline, countsDown: true)
                            .font(.system(.title2, design: .rounded).bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    } else { Text(tr("Пора обновить")).foregroundStyle(.orange) }
                    Text(DisplayDate.string(app.deadline,time:false)).font(.caption).foregroundStyle(.white.opacity(0.75))
                } else { Text(tr("Открой Harness")) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.14,green: 0.18,blue: 0.34), Color(red: 0.07,green: 0.19,blue: 0.23)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .configurationDisplayName(tr("Срок подписи"))
        .description(tr("Ближайшее обновление приложений"))
        .supportedFamilies([.systemSmall,.systemMedium])
    }
}
