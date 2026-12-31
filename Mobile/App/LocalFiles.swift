import SwiftUI
import CryptoKit

struct AuthorLink: View {
    var body: some View {
        Link(destination:URL(string:"https://github.com/smokedevv")!) {
            Label("Harness · @smokedevv",systemImage:"arrow.up.right.circle")
                .font(.footnote.weight(.medium)).foregroundStyle(.blue)
        }
    }
}

enum LocalFiles {
    static let base = URL.applicationSupportDirectory.appendingPathComponent("LocalIPA",isDirectory:true)
    static func remember(id:String, url:URL) {
        let ref = url.path == Transfer.file.path ? "spotify" : url.deletingLastPathComponent().lastPathComponent
        UserDefaults.standard.set(ref,forKey:"source." + id)
    }
    static func source(id:String) -> URL? {
        guard let ref = UserDefaults.standard.string(forKey:"source." + id) else { return nil }
        if ref == "spotify" { return Transfer.saved ? Transfer.file : nil }
        return list().first { $0.deletingLastPathComponent().lastPathComponent == ref }
    }
    static func list() -> [URL] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at:base,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        return dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at:$0,includingPropertiesForKeys:nil)) ?? [] }
            .filter { $0.pathExtension.lowercased() == "ipa" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    static func save(_ url:URL,asName:String? = nil) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var directory = base
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let tmp = directory.appendingPathComponent("." + UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:tmp) }
        guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        guard try input.read(upToCount:4) == Data([80,75,3,4]) else { throw CocoaError(.fileReadCorruptFile) }
        try input.seek(toOffset:0)
        let dest = tmp.appendingPathComponent(asName ?? url.lastPathComponent)
        try Data().write(to:dest)
        let out = try FileHandle(forWritingTo:dest)
        defer { try? out.close() }
        var hash = SHA256()
        while let bytes = try input.read(upToCount:1048576), !bytes.isEmpty {
            try out.write(contentsOf:bytes)
            hash.update(data:bytes)
        }
        try out.synchronize()
        let key = hash.finalize().map { String(format:"%02x",$0) }.joined()
        let folder = directory.appendingPathComponent(key,isDirectory:true)
        // A second transfer may finish with identical bytes under a different name.
        do { try fm.moveItem(at:tmp,to:folder) }
        catch {
            guard fm.fileExists(atPath:folder.path) else { throw error }
            let names = try fm.contentsOfDirectory(atPath:folder.path)
            guard let existing = names.first(where: { $0.lowercased().hasSuffix(".ipa") }) else { throw CocoaError(.fileReadCorruptFile) }
            return folder.appendingPathComponent(existing,isDirectory:false)
        }
        return folder.appendingPathComponent(dest.lastPathComponent,isDirectory:false)
    }
}
