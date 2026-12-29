import Foundation

@main
struct StorageTests {
    static func main() throws {
        let fm = FileManager.default
        // The build script substitutes the private test root for Application Support.
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        precondition(LocalFiles.base.deletingLastPathComponent().path == root.path)
        precondition(Transfer.directory.deletingLastPathComponent().path == root.path)
        let source = root.appendingPathComponent("Example.ipa")
        let data = Data([80,75,3,4,42])
        try data.write(to:source)
        let first = try LocalFiles.save(source)
        let second = try LocalFiles.save(source,asName:"Copy.ipa")
        precondition(first == second && LocalFiles.list().map { $0.resolvingSymlinksInPath().path } == [first.resolvingSymlinksInPath().path])
        let id = "test." + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey:"source." + id) }
        LocalFiles.remember(id:id,url:first)
        precondition(LocalFiles.source(id:id)?.resolvingSymlinksInPath().path == first.resolvingSymlinksInPath().path)
        precondition(LocalFiles.source(id:id + ".other") == nil)
        try Data("HTML".utf8).write(to:source)
        do {
            _ = try LocalFiles.save(source)
            fatalError("Accepted invalid archive")
        } catch let error as CocoaError { precondition(error.code == .fileReadCorruptFile) }
        let copy = try Data(contentsOf:first)
        precondition(copy == data)
        precondition(Transfer.network.configuration.allowsCellularAccess)
        precondition(Transfer.network.configuration.allowsExpensiveNetworkAccess)
        precondition((0..<Transfer.count).map(Transfer.length).reduce(0,+) == Transfer.size)
        try fm.createDirectory(at:Transfer.directory,withIntermediateDirectories:true)
        try data.write(to:Transfer.file)
        do {
            try Transfer.verifyAndSave()
            fatalError("Accepted damaged download")
        } catch let error as CocoaError { precondition(error.code == .fileReadCorruptFile) }
        precondition(!Transfer.saved)
        print("Local IPA persistence, deduplication, invalid input, cellular configuration and cache integrity passed")
    }
}
