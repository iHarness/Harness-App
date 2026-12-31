import AppIntents
import SwiftUI

// Keep signed links in memory only. Explicit confirmation in Harness is
// required before any request, even when launched by a personal automation.
@MainActor final class IPAInbox: ObservableObject {
    static let shared = IPAInbox()
    @Published var item:URL?
    func offer(_ url:URL) throws {
        guard item == nil else { throw CocoaError(.userCancelled) }
        item = url
    }
}

struct ShareIPALinkIntent: AppIntent {
    static var title: LocalizedStringResource = "Review IPA link"
    static var openAppWhenRun: Bool = true
    @Parameter(title:"IPA URL") var link:URL
    @MainActor func perform() async throws -> some IntentResult {
        guard let url = DownloadPolicy.source(link.absoluteString) else { throw URLError(.badURL) }
        try IPAInbox.shared.offer(url)
        return .result()
    }
}

struct ShareIPAFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Review IPA file"
    static var openAppWhenRun: Bool = true
    @Parameter(title:"IPA file") var file:IntentFile
    @MainActor func perform() async throws -> some IntentResult {
        let name = (file.filename as NSString).lastPathComponent
        guard name.lowercased().hasSuffix(".ipa"), !name.hasPrefix(".") else { throw CocoaError(.fileReadCorruptFile) }
        let input = file
        let saved = try await Task.detached {
            if let url = input.fileURL { return try LocalFiles.save(url,asName:name) }
            let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:temp) }
            try input.data.write(to:temp,options:.completeFileProtection)
            return try LocalFiles.save(temp,asName:name)
        }.value
        try IPAInbox.shared.offer(saved)
        return .result()
    }
}
