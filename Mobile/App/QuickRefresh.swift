import AppIntents
import ActivityKit
import SwiftUI

struct RefreshAllIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh all apps"
    static var openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(true,forKey:"showRefreshAll")
        return .result()
    }
}

struct HarnessShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RefreshAllIntent(), phrases: [
            "Refresh all apps in \(.applicationName)",
            "Поновити всі в \(.applicationName)",
            "Обновить все в \(.applicationName)"
        ], shortTitle:"Refresh all",systemImageName:"arrow.clockwise")
    }
}

@MainActor final class InstallProgress: ObservableObject {
    private var current: Activity<InstallActivity>?
    private var last: InstallActivity.ContentState?
    private var pending: Task<Void,Never>?

    static func cleanup() {
        for old in Activity<InstallActivity>.activities {
            Task { await old.end(nil,dismissalPolicy:.immediate) }
        }
    }

    func display(_ state:InstallActivity.ContentState?) {
        guard state != last else { return }
        last = state
        let previous = pending
        guard let state else {
            if let activity = current {
                pending = Task { await previous?.value; await activity.end(nil,dismissalPolicy:.immediate) }
            }
            current = nil
            return
        }
        let content = ActivityContent(state:state,staleDate:Date.now.addingTimeInterval(180))
        if let activity = current {
            pending = Task { await previous?.value; await activity.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            current = try? Activity.request(attributes:InstallActivity(),content:content,pushType:nil)
        }
    }
}
