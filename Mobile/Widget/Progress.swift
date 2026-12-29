import ActivityKit
import SwiftUI
import WidgetKit

@main struct HarnessWidgets: WidgetBundle {
    var body: some Widget {
        OrbitWidget()
        InstallStatus()
    }
}

struct InstallStatus: Widget {
    private func label(_ context:ActivityViewContext<InstallActivity>) -> String {
        context.isStale ? tr("Открой Harness") : context.state.stage
    }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:InstallActivity.self) { context in
            VStack(alignment:.leading,spacing:8) {
                Label("Harness",systemImage:"arrow.down.circle.fill").font(.headline).foregroundStyle(.blue)
                Text(label(context)).lineLimit(2)
                if !context.isStale, let value = context.state.percent {
                    ProgressView(value:Double(value),total:100)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("Harness").foregroundStyle(.blue) }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.isStale, let value = context.state.percent { Text("\(value)%") }
                }
                DynamicIslandExpandedRegion(.bottom) { Text(label(context)) }
            } compactLeading: {
                Image(systemName:"arrow.down.circle.fill").foregroundStyle(.blue)
            } compactTrailing: {
                if !context.isStale, let value = context.state.percent { Text("\(value)%").font(.caption2) }
                else { Text("H") }
            } minimal: { Image(systemName:"arrow.down.circle") }
        }
    }
}
