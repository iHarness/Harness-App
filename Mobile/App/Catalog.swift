import Foundation
import CryptoKit

struct Catalog: Codable {
    struct Item: Codable, Identifiable {
        let id, name, author, category, summary, repo: String
        let screenshots:[URL]
        let versions:[Release]
        var source: URL { URL(string:"https://github.com/"+repo)! }
        func installed(in apps:[SignedApp]) -> Release? {
            let refs = Set(apps.compactMap { UserDefaults.standard.string(forKey:"source."+$0.id) })
            return versions.first { refs.contains($0.sha256) }
        }
    }
    struct Release: Codable, Identifiable {
        let version, minimum, notes, sha256:String
        let url:URL
        let size:Int
        var id:String { sha256 }
        var compatible:Bool {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return (minimum.split(separator:".").count == 2 ? minimum + ".0" : minimum).compare("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",options:.numeric) != .orderedDescending
        }
        func verify(_ file:URL) throws {
            guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == size else { throw URLError(.badServerResponse) }
            let handle = try FileHandle(forReadingFrom:file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount:1048576), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data:data)
            }
            guard hash.finalize().map({String(format:"%02x",$0)}).joined() == sha256 else { throw URLError(.cannotDecodeContentData) }
        }
        func download() async throws -> URL {
            if let cached = LocalFiles.list().first(where: { $0.deletingLastPathComponent().lastPathComponent == sha256 }) {
                try verify(cached)
                return cached
            }
            let (file,response) = try await URLSession.shared.download(from:url)
            defer { try? FileManager.default.removeItem(at:file) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme == "https", ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(http.url?.host ?? "") else { throw URLError(.badServerResponse) }
            try verify(file)
            let saved = try LocalFiles.save(file,asName:url.lastPathComponent)
            try verify(saved)
            return saved
        }
    }
    let revision:Int
    let items:[Item]
    static let endpoint = URL(string:"https://iharness-reports.iharness.workers.dev/catalog")!
    static let cache = URL.applicationSupportDirectory.appendingPathComponent("catalog-v1.json")
    static func parse(_ data:Data, floor:Int = 0) throws -> Self {
        guard data.count <= 500000 else { throw URLError(.dataLengthExceedsMaximum) }
        let list = try JSONDecoder().decode(Self.self,from:data)
        guard list.revision >= floor, list.items.count <= 100, Set(list.items.map(\.id)).count == list.items.count else { throw URLError(.badServerResponse) }
        var hashes = Set<String>()
        for item in list.items {
            guard item.repo.range(of:"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_][a-zA-Z0-9._-]*$",options:.regularExpression) != nil,
                  !item.versions.isEmpty, !item.name.isEmpty, item.screenshots.allSatisfy({ $0.absoluteString.hasPrefix("https://raw.githubusercontent.com/"+item.repo+"/") || $0.absoluteString.hasPrefix("https://iharness.github.io/Harness-Website/art/") }) else { throw URLError(.badURL) }
            for release in item.versions {
                guard release.url.absoluteString.hasPrefix(item.source.absoluteString+"/releases/download/"),
                      release.url.pathExtension == "ipa", !release.url.pathComponents.contains(".."),
                      release.minimum.range(of:"^[0-9]+(\\.[0-9]+){1,2}$",options:.regularExpression) != nil,
                      release.size > 0, release.size <= 2147483648,
                      release.sha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                      hashes.insert(release.sha256).inserted else { throw URLError(.badURL) }
            }
        }
        return list
    }
    static func cached() -> Self? { try? parse(Data(contentsOf:cache)) }
    static func load() async throws -> Self {
        let (data,response) = try await URLSession.shared.data(for:URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == endpoint else { throw URLError(.badServerResponse) }
        return try await save(data)
    }
    @MainActor private static func save(_ data:Data) throws -> Self {
        let list = try parse(data,floor:cached()?.revision ?? 0)
        try FileManager.default.createDirectory(at:cache.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:cache,options:.atomic)
        return list
    }
}
