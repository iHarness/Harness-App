import Foundation

@main enum BackupTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { try? FileManager.default.removeItem(at:root); prefs.removePersistentDomain(forName:suite) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for key in ["token","password","pairing","privateKey","account","autoRefresh","beta"] { prefs.set("SECRET",forKey:key) }
        prefs.set("oled",forKey:"appearance")
        let ipa = root.appendingPathComponent("Test.ipa")
        try Data([80,75,3,4,77]).write(to:ipa)
        let f = try Backup.describe(ipa)
        let b = Backup(apps:[.init(id:"test.example",name:"Test",expiry:300000,source:f.digest)],settings:Backup.preferences(prefs),files:[f])
        let url = root.appendingPathComponent("test.harness")
        try b.write(to:url,sources:[f.digest:ipa])
        var bytes = try Data(contentsOf:url)
        precondition(bytes.range(of:Data("SECRET".utf8)) == nil)
        prefs.removePersistentDomain(forName:suite)
        let result = try Backup.read(url,extract:root,expected:b)
        let lib = root.appendingPathComponent("library.json")
        try result.merge(into:lib,defaults:prefs,existing:[])
        try result.merge(into:lib,defaults:prefs,existing:[])
        precondition(Library.load(lib).count == 1 && prefs.string(forKey:"appearance") == "oled")
        precondition(prefs.string(forKey:"source.test.example") == f.digest && prefs.string(forKey:"account") == nil)
        precondition((try? Backup(apps:[],settings:["beta":"on"],files:[]).validate()) == nil)
        precondition((try? Backup(apps:[],settings:[:],files:[.init(name:"../bad.ipa",digest:f.digest,size:f.size)]).validate()) == nil)
        try FileManager.default.removeItem(at:root.appendingPathComponent(f.digest+".ipa"))
        bytes[bytes.count-1] ^= 1
        try bytes.write(to:url)
        precondition((try? Backup.read(url,extract:root)) == nil)
        print("Backup clean restore, deduplication, exclusions, paths and tamper checks passed")
    }
}
