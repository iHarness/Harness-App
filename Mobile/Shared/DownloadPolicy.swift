import Foundation

enum DownloadPolicy {
    static func total(_ range:String?, offset:Int64, previous:Int64?) -> Int64? {
        guard let range, let tail = range.split(separator:"/").last,
              let size = Int64(tail), size > offset, offset > 0,
              previous == nil || previous == size,
              range == "bytes \(offset)-\(size-1)/\(size)" else { return nil }
        return size
    }
}

extension DownloadPolicy {
    static func source(_ text: String) -> URL? {
        let raw = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard raw.utf8.count < 4096, let url = URL(string:raw),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func links(_ text:String) -> [URL]? {
        let lines = text.split(whereSeparator: { $0.isNewline })
        guard (1...3).contains(lines.count) else { return nil }
        let urls = lines.compactMap { source(String($0)) }
        guard urls.count == lines.count, Set(urls).count == urls.count else { return nil }
        return urls
    }

    static func compatible(_ minimum:String?, system:OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool? {
        guard let minimum, minimum.range(of:"^[0-9]{1,3}([.][0-9]{1,3}){0,2}$",options:.regularExpression) != nil else { return nil }
        let parts = minimum.split(separator:".").compactMap { Int($0) } + [0,0]
        let current = [system.majorVersion,system.minorVersion,system.patchVersion]
        return !current.lexicographicallyPrecedes(parts.prefix(3))
    }

    static func freeEstimate(personal:Bool, installed:Set<String>) -> Int? {
        guard personal, !installed.isEmpty else { return nil }
        return max(0,3-installed.count)
    }
}
