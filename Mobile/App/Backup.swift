import Foundation
import CryptoKit

// Explicit allowlist. Never serialize general defaults, keychain records or the documents folder.
struct Backup: Codable, Equatable {
    struct Row: Codable, Equatable {
        let id, name:String
        let expiry:Double
        let source:String?
    }
    struct File: Codable, Equatable {
        let name, digest:String
        let size:Int64
    }
    let apps:[Row]
    let settings:[String:String]
    let files:[File]
    static let allowed = [
        AppLanguage.key:["system","uk","en","ru"],
        "appearance":["system","light","dark","oled"],
        "accent":["blue","indigo","purple","teal","pink"],
        "feedback":["on","off"],
        "selectedArt":["","Winter","Anime","Dark","Minimal","Glass","Midnight","OLED"]
    ]
    static let magic = Data("HarnessBackup01\n".utf8)
    static let invalid = CocoaError(.fileReadCorruptFile)
    static func preferences(_ defaults:UserDefaults) -> [String:String] {
        var result = [String:String]()
        for (key,values) in allowed {
            let value = defaults.string(forKey:key) ?? values[0]
            if values.contains(value) { result[key] = value }
        }
        return result
    }
    static func validDigest(_ s:String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func validate() throws {
        guard apps.count <= 1000, files.count <= 500,
              Set(apps.map(\.id)).count == apps.count,
              Set(files.map(\.digest)).count == files.count,
              settings.allSatisfy({Self.allowed[$0.key]?.contains($0.value) == true}) else { throw Self.invalid }
        for a in apps {
            guard a.id != "orbit", a.id != Bundle.main.bundleIdentifier, a.id.count <= 255,
                  a.id.range(of:"^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$",options:.regularExpression) != nil,
                  a.expiry > 0, a.expiry < 32503680000, a.name.count <= 256,
                  a.source == nil || files.contains(where:{$0.digest == a.source}) else { throw Self.invalid }
        }
        for f in files {
            guard f.name.lowercased().hasSuffix(".ipa"), f.name.utf8.count <= 255,
                  !f.name.contains("/"), !f.name.contains("\\"), !f.name.contains("\0"),
                  Self.validDigest(f.digest), (4...8589934592).contains(f.size) else { throw Self.invalid }
        }
    }

    static func copy(_ input:FileHandle, to output:FileHandle?, size:Int64) throws -> String {
        var remaining = size
        var hash = SHA256()
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount:Int(min(remaining,1048576))), !chunk.isEmpty else { throw invalid }
            if remaining == size && !chunk.starts(with:[80,75,3,4]) { throw invalid }
            hash.update(data:chunk)
            try output?.write(contentsOf:chunk)
            remaining -= Int64(chunk.count)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    static func describe(_ url:URL) throws -> File {
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        let size = Int64(try input.seekToEnd())
        try input.seek(toOffset:0)
        return File(name:url.lastPathComponent,digest:try copy(input,to:nil,size:size),size:size)
    }
    func write(to url:URL, sources:[String:URL]) throws {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= 2097152 else { throw Self.invalid }
        var length = UInt32(data.count).bigEndian
        try (Self.magic + withUnsafeBytes(of:&length){ Data($0) } + data).write(to:url,options:.withoutOverwriting)
        let out = try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        try out.seekToEnd()
        for f in files {
            guard let path = sources[f.digest] else { throw Self.invalid }
            let input = try FileHandle(forReadingFrom:path)
            defer { try? input.close() }
            guard try Self.copy(input,to:out,size:f.size) == f.digest else { throw Self.invalid }
        }
        try out.synchronize()
    }
    static func read(_ url:URL, extract:URL? = nil, expected:Backup? = nil) throws -> Backup {
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        guard try input.read(upToCount:magic.count) == magic, let length = try input.read(upToCount:4),length.count == 4 else { throw invalid }
        let count = length.reduce(0) { $0 * 256 + Int($1) }
        guard count <= 2097152,let data = try input.read(upToCount:count), data.count == count else { throw invalid }
        let backup = try JSONDecoder().decode(Backup.self,from:data)
        try backup.validate()
        guard expected == nil || expected == backup else { throw invalid }
        let total = Int64(magic.count+4+count) + backup.files.reduce(Int64(0)){$0+$1.size}
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(total) else { throw invalid }
        if let extract {
            for f in backup.files {
                let file = extract.appendingPathComponent(f.digest+".ipa")
                try Data().write(to:file,options:.withoutOverwriting)
                let out = try FileHandle(forWritingTo:file)
                defer { try? out.close() }
                guard try copy(input,to:out,size:f.size) == f.digest else { throw invalid }
            }
        }
        return backup
    }
    func merge(into library:URL, defaults:UserDefaults, existing:Set<String>) throws {
        try validate()
        var list = Library.load(library)
        if FileManager.default.fileExists(atPath:library.path) {
            _ = try JSONDecoder().decode([SignedApp].self,from:Data(contentsOf:library))
        }
        let new = apps.filter { row in !existing.contains(row.id) && !list.contains(where:{$0.id == row.id}) }
        list += new.map { SignedApp(id:$0.id,name:$0.name,expiry:$0.expiry) }
        try FileManager.default.createDirectory(at:library.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(list).write(to:library,options:.atomic)
        for row in new {
            if let source = row.source { defaults.set(source,forKey:"source."+row.id) }
            defaults.set(true,forKey:"imported."+row.id)
        }
        for (key,value) in settings { defaults.set(value,forKey:key) }
    }
}
