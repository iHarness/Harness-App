import SwiftUI
import CryptoKit

// Only the detached installer thread waits here. All UI and network work stays async.
final class SpotifyFetch: ObservableObject {
    @MainActor static let shared = SpotifyFetch()
    @Published var stage = ""
    @Published var bytes = 0
    @Published var speed = 0.0
    private var job: Task<Int32,Never>?
    private final class Reply: @unchecked Sendable {
        let done = DispatchSemaphore(value:0)
        var code: Int32 = 52
    }
    static func waitForFile() -> Int32 {
        let reply = Reply()
        Task { @MainActor in
            reply.code = await shared.fetch()
            reply.done.signal()
        }
        reply.done.wait()
        return reply.code
    }
    @MainActor func cancel() { job?.cancel() }
    @MainActor func fetch() async -> Int32 {
        guard job == nil else { return 41 }
        defer { stage = ""; job = nil }
        bytes = 0; speed = 0
        let task = Task<Int32,Never> {
            do {
                try await Transfer.prepare(self)
                return 0
            } catch {
                if Task.isCancelled { return 53 }
                if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return 37 }
                if (error as? CocoaError)?.code == .fileReadCorruptFile { return 54 }
                return 52
            }
        }
        job = task
        return await task.value
    }
}

enum Transfer {
    static let network: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = true
        c.allowsExpensiveNetworkAccess = true
        c.allowsConstrainedNetworkAccess = true
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        return URLSession(configuration:c)
    }()
    static let manifest = URL(string: "https://github.com/SideloadLabs/EeveeSpotifyReincarnated/releases/download/7.5.1/txt.txt")!
    static let patched = URL(string: "https://files.catbox.moe/gghsde.ipa")!
    static let directory = URL.applicationSupportDirectory.appendingPathComponent("Spotify-7.5.1",isDirectory:true)
    static let file = directory.appendingPathComponent("gghsde.ipa")
    static let size = 143399928
    static let chunk = 2097152
    static let count = (size + chunk - 1) / chunk
    static let digest = "e24fa3342a3674016da236c26a227573ecdb5cb68bba247373c4851405f2c25f"
    static func part(_ i:Int) -> URL { directory.appendingPathComponent("part-\(i)") }
    static func length(_ i:Int) -> Int { min(chunk,size-i*chunk) }
    static var saved: Bool { FileManager.default.fileExists(atPath:file.path) }
    static var partial: Bool { (try? FileManager.default.contentsOfDirectory(atPath:directory.path).contains { $0.hasPrefix("part-") }) == true }
    static func piece(_ i:Int) async throws -> (Int,Bool) {
        let n = length(i), start = i * chunk
        let path = part(i)
        if (try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize) == n { return (n,false) }
        let range = "\(start)-\(start+n-1)"
        var request = URLRequest(url:patched,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:60)
        request.setValue("bytes=" + range,forHTTPHeaderField:"Range")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        for attempt in 0...2 {
            do {
                try Task.checkCancellation()
                let (url,response) = try await network.download(for:request)
                defer { try? FileManager.default.removeItem(at:url) }
                guard let http = response as? HTTPURLResponse, http.url == patched,
                      http.statusCode == 206,
                      http.value(forHTTPHeaderField:"Content-Range") == "bytes \(range)/\(size)",
                      try url.resourceValues(forKeys:[.fileSizeKey]).fileSize == n else { throw URLError(.badServerResponse) }
                try? FileManager.default.removeItem(at:path)
                try FileManager.default.moveItem(at:url,to:path)
                return (n,true)
            } catch {
                if attempt == 2 || error is CocoaError { throw error }
                try await Task.sleep(for:.seconds(attempt+1))
            }
        }
        throw URLError(.cannotLoadFromNetwork)
    }
    static func verifyAndSave() throws {
        let fm = FileManager.default
        let temp = directory.appendingPathComponent("assembling")
        defer { try? fm.removeItem(at:temp) }
        var hash = SHA256()
        let existing = saved
        if existing {
            let input = try FileHandle(forReadingFrom:file)
            defer { try? input.close() }
            while let bytes = try input.read(upToCount:chunk), !bytes.isEmpty { hash.update(data:bytes) }
        } else {
            try Data().write(to:temp)
            let out = try FileHandle(forWritingTo:temp)
            defer { try? out.close() }
            for i in 0..<count {
                let data = try Data(contentsOf:part(i))
                hash.update(data:data)
                try out.write(contentsOf:data)
            }
            try out.synchronize()
        }
        guard hash.finalize().map({String(format:"%02x",$0)}).joined() == digest else {
            try? fm.removeItem(at:directory)
            throw CocoaError(.fileReadCorruptFile)
        }
        if !existing { try fm.moveItem(at:temp,to:file) }
        for i in 0..<count { try? fm.removeItem(at:part(i)) }
    }
    @MainActor static func prepare(_ progress:SpotifyFetch) async throws {
        if !saved {
            progress.stage = tr("Проверяем ссылку на Spotify")
            let (data, response) = try await network.data(from:manifest)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 16384,
                  String(decoding:data,as:UTF8.self).split(whereSeparator: { $0.isNewline }).contains(where: {
                      let pair = $0.split(separator:":",maxSplits:1)
                      return pair.count == 2 && pair[0] == "Patched" && pair[1].trimmingCharacters(in:.whitespaces) == patched.absoluteString
                  }) else { throw URLError(.badServerResponse) }
            var dir = directory
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
            progress.stage = tr("Загружаем Spotify")
            let start = Date()
            var received = 0
            try await withThrowingTaskGroup(of:(Int,Bool).self) { group in
                var next = 0
                while next < 4 {
                    let i = next
                    group.addTask { try await piece(i) }
                    next += 1
                }
                while let (n,network) = try await group.next() {
                    try Task.checkCancellation()
                    progress.bytes += n
                    if network { received += n }
                    progress.speed = Double(received)/max(0.1,Date().timeIntervalSince(start))/1e6
                    if next < count {
                        let i = next
                        group.addTask { try await piece(i) }
                        next += 1
                    }
                }
            }
        }
        try Task.checkCancellation()
        progress.stage = tr("Проверяем сохранённый файл")
        try await Task.detached { try verifyAndSave() }.value
    }
    static func enqueue(_ url: URL, title: String) throws {
        let folder = URL.documentsDirectory
        let temp = folder.appendingPathComponent(UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.copyItem(at: url, to: temp)
        let file = try FileHandle(forReadingFrom: temp)
        defer { try? file.close() }
        guard try file.read(upToCount: 4) == Data([80,75,3,4]) else { throw CocoaError(.fileReadCorruptFile) }
        try file.seek(toOffset: 0)
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1048576), !bytes.isEmpty { hash.update(data: bytes) }
        let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let filename = "Orbit-" + key + ".ipa"
        UserDefaults.standard.set(title, forKey: filename)
        try FileManager.default.moveItem(at: temp, to: folder.appendingPathComponent(filename))
    }
}
