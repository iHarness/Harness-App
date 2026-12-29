import Foundation
import CryptoKit

@main enum CatalogTests {
    static func main() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let bytes = Data("test".utf8)
        try bytes.write(to:file)
        let digest = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let json = """
        {"revision":2,"items":[{"id":"test","name":"Test","repo":"iHarness/Harness-App","screenshots":[],"category":"Utilities","summary":"Example","author":"team","versions":[{"version":"1.0","minimum":"17.4","notes":"first","url":"https://github.com/iHarness/Harness-App/releases/download/v1/test.ipa","size":4,"sha256":"\(digest)"}]}]}
        """
        let data = Data(json.utf8)
        let list = try Catalog.parse(data)
        try list.items[0].versions[0].verify(file)
        try Data("fake".utf8).write(to:file)
        precondition((try? list.items[0].versions[0].verify(file)) == nil)
        precondition((try? Catalog.parse(data,floor:3)) == nil)
        precondition((try? Catalog.parse(Data(json.replacingOccurrences(of:"github.com",with:"example.com").utf8))) == nil)
        print("Catalog source, rollback and corrupted IPA checks passed")
    }
}
