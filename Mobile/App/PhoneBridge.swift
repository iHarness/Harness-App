import Foundation
import CryptoKit
import Security
import UIKit

struct SavedAccount: Codable, Sendable {
    let email: String
    let password: String
    static let key = "account.v1"
    var digest: SHA256.Digest { SHA256.hash(data:Data(email.trimmingCharacters(in:.whitespacesAndNewlines).lowercased().utf8)) }
    var importID: String { "usb.sign." + digest.map { String(format:"%02x",$0) }.joined() }

    static func load() -> Self? {
        guard let bytes = try? Vault.read(key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }
    func save() throws { try Vault.write(Self.key, JSONEncoder().encode(self)) }
}

struct Certificate: Decodable, Identifiable, Sendable {
    let serial: String
    let name: String
    let expires: Double?
    var id: String { serial }
    static func normalized(_ input: String) -> String {
        String(input.uppercased().filter { $0.isHexDigit }.drop(while: { $0 == "0" }))
    }
    static let protectedSerials: Set<String> = {
        let certs = Library.profile["DeveloperCertificates"] as? [Data] ?? []
        let binary = Bundle.main.executableURL.flatMap { try? Data(contentsOf: $0,options:.mappedIfSafe) }
        let matches = certs.filter { binary?.range(of:$0) != nil }
        return Set((matches.isEmpty ? certs : matches).compactMap { data -> String? in
            guard let cert = SecCertificateCreateWithData(nil,data as CFData),
                  let bytes = SecCertificateCopySerialNumberData(cert,nil) as Data? else { return nil }
            return normalized(bytes.map { String(format:"%02X",$0) }.joined())
        })
    }()
    var protected: Bool { Self.protectedSerials.contains(Self.normalized(serial)) }
    var canRemove: Bool { !Self.protectedSerials.isEmpty && !Self.normalized(serial).isEmpty && !protected }
}

enum AppImages {
    struct Payload: Decodable { let id:String; let image:Data }
    static func url(_ id:String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format:"%02x",$0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("orbit-" + key + ".png")
    }
    static func store(_ bytes: Data) {
        guard let value = try? JSONDecoder().decode(Payload.self, from:bytes), UIImage(data:value.image) != nil else { return }
        try? value.image.write(to:url(value.id),options:.atomic)
    }
    static func read(_ id:String) -> Data? { try? Data(contentsOf:url(id)) }
    static func embedded(_ dir:URL, _ info:NSDictionary) -> Data? {
        let primary = (info["CFBundleIcons"] as? [String:Any])?["CFBundlePrimaryIcon"] as? [String:Any]
        let names = (primary?["CFBundleIconFiles"] as? [String] ?? []) + (info["CFBundleIconFiles"] as? [String] ?? []) + [info["CFBundleIconFile"] as? String ?? "AppIcon"]
        let stems = names.map { ($0 as NSString).deletingPathExtension.lowercased() }.filter { !$0.isEmpty }
        let urls = (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)) ?? []
        let files = urls.filter { file in
            let name = file.lastPathComponent.lowercased()
            return name.hasSuffix(".png") && stems.contains { name.hasPrefix($0) }
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for file in files.prefix(12) {
            if let data = try? Data(contentsOf:file),data.count < 2000000,let image = UIImage(data:data),let png = image.pngData() { return png }
        }
        return nil
    }
}


enum Vault {
    static let pairing = "pairing.v1"
    static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: id, kSecAttrService as String: "com.smokedevv.orbit.phone"]
    }
    static func read(_ id: String) throws -> Data? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw CocoaError(.fileReadNoPermission) }
        return bytes
    }
    static func write(_ id: String, _ bytes: Data) throws {
        var q = query(id)
        let attributes = [kSecValueData as String: bytes, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(attributes) { _, new in new }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
    }
    static func remove(_ id: String) -> OSStatus { SecItemDelete(query(id) as CFDictionary) }

    static func importPair(_ data: Data) throws {
        guard data.count <= 1048576,
              let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              (p["private_key"] as? Data)?.count == 32 || p["HostPrivateKey"] is Data else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try write(pairing, data)
    }

    static let request = URL.documentsDirectory.appendingPathComponent("OrbitUSB.pub")
    static let response = URL.documentsDirectory.appendingPathComponent("OrbitUSB.box")
    static let signRequest = URL.documentsDirectory.appendingPathComponent("OrbitSign.pub")
    static func requestPair(signing: Bool = false) throws -> String {
        clearRequest()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try write("usb", key.rawRepresentation)
        try? FileManager.default.removeItem(at: response)
        let bytes = key.publicKey.rawRepresentation
        try bytes.write(to: signing ? signRequest : request, options: .atomic)
        return SHA256.hash(data: bytes).prefix(4).map { String(format: "%02X", $0) }.joined()
    }
    static func receive(signing: Bool) throws -> Bool {
        guard FileManager.default.fileExists(atPath: response.path), let raw = try read("usb") else { return false }
        let msg = try Data(contentsOf: response)
        guard msg.count > 60, msg.count < 1048700 else { throw CocoaError(.fileReadCorruptFile) }
        let data = try decrypt(msg, raw)
        if signing {
            guard let account = SavedAccount.load(), data.count > 32, data.count <= 8224,
                  data.prefix(32) == Data(account.digest) else { throw CocoaError(.fileReadNoPermission) }
            let der = Data(data.dropFirst(32))
            try verifyKey(der)
            try write(account.importID, der.base64EncodedData())
        } else { try importPair(data) }
        clearRequest()
        return true
    }
    static func decrypt(_ msg: Data, _ raw: Data) throws -> Data {
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: msg.prefix(32))
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Orbit USB v1".utf8), sharedInfo: privateKey.publicKey.rawRepresentation, outputByteCount: 32)
        let box = try ChaChaPoly.SealedBox(combined: Data(msg.dropFirst(32)))
        return try ChaChaPoly.open(box, using: key)
    }
    static func verifyKey(_ der: Data) throws {
            guard let certs = Library.profile["DeveloperCertificates"] as? [Data],
                  let binary = Bundle.main.executableURL.flatMap({ try? Data(contentsOf:$0,options:.mappedIfSafe) })
            else { throw CocoaError(.fileReadNoPermission) }
            let valid = certs.contains { cert in
                guard binary.range(of:cert) != nil else { return false }
                return der.withUnsafeBytes { (k:UnsafeRawBufferPointer) in
                    cert.withUnsafeBytes { (c:UnsafeRawBufferPointer) in
                        orbit_key_matches(k.bindMemory(to:UInt8.self).baseAddress,Int32(k.count),
                                          c.bindMemory(to:UInt8.self).baseAddress,Int32(c.count)) == 1
                    }
                }
            }
            guard valid else { throw CocoaError(.fileReadNoPermission) }
    }
    static func clearRequest() {
        _ = remove("usb")
        for url in [request,signRequest,response] { try? FileManager.default.removeItem(at: url) }
    }
}

private let store: OrbitStore = { action, name, buffer, size in
    guard let name, size >= 0 else { return -2 }
    let id = "sign." + SHA256.hash(data: Data(String(cString: name).utf8)).map { String(format:"%02x",$0) }.joined()
    do {
        if action == 2 { return Vault.remove(id) == errSecSuccess ? 0 : -1 }
        guard let buffer else { return -2 }
        if action == 1 { try Vault.write(id, Data(bytes: buffer, count: Int(size))); return 0 }
        let nameString = String(cString:name)
        let imported = nameString.hasSuffix("/key") ? try Vault.read("usb.sign." + String(nameString.dropLast(4))) : nil
        guard let bytes = try imported ?? Vault.read(id) else { return -1 }
        guard bytes.count <= size else { return -2 }
        bytes.copyBytes(to: buffer, count: bytes.count)
        return Int32(bytes.count)
    } catch { return -2 }
}

final class PhoneBridge: ObservableObject, @unchecked Sendable {
    static let shared = PhoneBridge()
    @Published var stage: Int32 = 0
    @Published var percent: Int32 = 0
    private let routeGate = NSCondition()
    @Published var routeReason:Int32 = 0
    @Published var routeDeadline = Date.distantPast
    private var routeChoice: Bool?
    private var resumedPorts: [Int] = []
    private func advertisedPort(_ index:Int32) -> Int32 {
        routeGate.lock()
        defer { routeGate.unlock() }
        return resumedPorts.indices.contains(Int(index)) ? Int32(resumedPorts[Int(index)]) : 0
    }
    func resumeRoute(_ choice:Bool, ports:[Int] = []) {
        routeGate.lock()
        if routeChoice == nil { resumedPorts = ports; routeChoice = choice; routeGate.signal() }
        routeGate.unlock()
    }
    private func waitForRoute(_ round:Int32) -> Int32 {
        routeGate.lock()
        defer { routeGate.unlock() }
        routeChoice = nil
        let deadline = Date().addingTimeInterval(180)
        DispatchQueue.main.async {
            self.routeDeadline = deadline
            self.routeReason = round % 100
            self.percent = round / 100
            self.stage = 16
        }
        while routeChoice == nil && routeGate.wait(until:deadline) {}
        guard let choice = routeChoice else { return -1 }
        return choice ? 1 : 0
    }
    private let gate = NSCondition()
    private var answer: Int32?
    func submit(_ n: Int32) {
        gate.lock(); answer = n; gate.signal(); gate.unlock()
    }
    func challenge() -> Int32 {
        gate.lock()
        defer { answer = nil; gate.unlock() }
        let deadline = Date().addingTimeInterval(120)
        while answer == nil { if !gate.wait(until: deadline) { break } }
        return answer ?? -1
    }
    func status(_ s: Int32, _ n: Int32 = 0) {
        DispatchQueue.main.async { self.stage = s; self.percent = n }
    }
    @Published var appleError: Int32 = 0
    @Published var certs: [Certificate] = []
    static let events: OrbitEvent = { s, n, path in
        switch s {
        case 9:
            if let path { receipt(URL(fileURLWithPath:String(cString:path))) }
        case 10:
            if let path { AppImages.store(Data(String(cString:path).utf8)) }
            return 0
        case 11:
            UserDefaults.standard.set(Int(n),forKey:"workingPort")
            return 0
        case 21:
            guard let path, let own = Bundle.main.bundleIdentifier,
                  let result = try? JSONDecoder().decode([[String]].self,from:Data(String(cString:path).utf8)),
                  AppPresence.apply(result,own:own) else { return 73 }
            return 0
        case 19:
            guard let path else { return 67 }
            let dir = URL(fileURLWithPath:String(cString:path))
            let next = Library.readProfile(dir)
            guard let id = Bundle.main.bundleIdentifier,
                  NSDictionary(contentsOf:dir.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String == id,
                  let team = (Library.profile["TeamIdentifier"] as? [String])?.first,
                  (next["TeamIdentifier"] as? [String])?.first == team,
                  let current = Library.orbit, let expiry = next["ExpirationDate"] as? Date else { return 67 }
            let version = NSDictionary(contentsOf:dir.appendingPathComponent("Info.plist"))?["CFBundleVersion"] as? String
            let build = Int(version ?? "") ?? -1
            guard build >= PhoneRelease.current, expiry > Date.now else { return 67 }
            return expiry > current.deadline || (build > PhoneRelease.current && expiry == current.deadline) ? 0 : 66
        case 18:
            if let path, let record = try? JSONDecoder().decode([String].self,from:Data(String(cString:path).utf8)),record.count == 2 {
                LocalFiles.remember(id:record[0],url:URL(fileURLWithPath:record[1]))
            }
            return 0
        case 20: return PhoneBridge.shared.advertisedPort(n)
        case 16: return PhoneBridge.shared.waitForRoute(n)
        case 14: return SpotifyFetch.waitForFile()
        case 13:
            DispatchQueue.main.async { PhoneBridge.shared.appleError = n }
            return 0
        case 12:
            if let path,let items = try? JSONDecoder().decode([Certificate].self,from:Data(String(cString:path).utf8)) {
                DispatchQueue.main.async { PhoneBridge.shared.certs = items }
            }
            return 0
        default: break
        }
        PhoneBridge.shared.status(s,n)
        return s == 4 ? PhoneBridge.shared.challenge() : 0
    }
    func certificates(_ account: SavedAccount, remove: Certificate?) -> Int32 {
        guard let team = (Library.profile["TeamIdentifier"] as? [String])?.first else { return 23 }
        if let remove, !remove.canRemove { return 44 }
        return orbit_certificates(account.email,account.password,team,remove?.serial ?? "",Self.events,store)
    }
    static let quiet: OrbitEvent = { stage, n, path in
        switch stage {
        case 4, 16, 14: return -1
        case 9, 10, 11, 18, 19, 21: return PhoneBridge.events(stage,n,path)
        default: return 0
        }
    }
    func execute(url: URL?, ports: [Int], spotify: Bool = false, expectedID:String = "", background:Bool = false, inventory:Bool = false) -> Int32 {
        if let url, url.pathExtension.lowercased() != "ipa" {
            guard url == Bundle.main.url(forResource:"Harness",withExtension:"seed") || PhoneRelease.trusted(url),
                  expectedID == Bundle.main.bundleIdentifier, !spotify else { return 67 }
        }
        do {
            guard let pair = try Vault.read(Vault.pairing), !pair.isEmpty else { return 10 }
            let remote = if #available(iOS 26.4, *) { true } else {
                (try? PropertyListSerialization.propertyList(from: pair, format: nil) as? [String:Any])?["HostPrivateKey"] == nil
            }
            let team = (Library.profile["TeamIdentifier"] as? [String])?.first ?? ""
            if url != nil && team.isEmpty { return 23 }
            if !background { status(-1) }
            let mode = try ProbeKeys.load().check()
            guard mode > 0 else { return mode == -2 ? 41 : mode == -1 ? 57 : 16 }
            var discovered = [UInt16](repeating:0,count:10)
            let count: Int32
            if remote {
                if !background { status(15) }
                count = discovered.withUnsafeMutableBufferPointer { orbit_discover($0.baseAddress,Int32($0.count)) }
            } else { count = 0 }
            let access = url?.startAccessingSecurityScopedResource() ?? false
            defer { if access { url?.stopAccessingSecurityScopedResource() } }
            let path = url?.path ?? ""
            let account = SavedAccount.load()
            if url != nil && account == nil { return 46 }
            let list = Library.load(URL.documentsDirectory.appendingPathComponent("orbit-library.json")) + Library.load(Library.installed)
            var tracked = ""
            if inventory || !expectedID.isEmpty {
                guard let own = Bundle.main.bundleIdentifier else { return 73 }
                var keys = Set(list.map(\.id))
                if !expectedID.isEmpty { keys.insert(expectedID) }
                keys.subtract(["orbit",own,""])
                tracked = String(decoding:try JSONEncoder().encode([own]+keys.sorted()),as:UTF8.self)
            }
            let ids = Set(list.filter { $0.icon == nil && AppImages.read($0.id) == nil }.map(\.id)).sorted().joined(separator:",")
            let local = discovered.filter { $0 > 0 }.map { Int($0) }
            let cached = UserDefaults.standard.integer(forKey:"workingPort")
            let candidates = (local + ports + [cached]).map(String.init).joined(separator:",")
            let verified = InstallationDevice.verified(pair:pair,profile:Library.profile)
            let result = pair.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                orbit_install(path, account?.email ?? "", account?.password ?? "", team, bytes.bindMemory(to: UInt8.self).baseAddress,
                              Int32(pair.count), remote ? 1 : 0, candidates, ids, tracked, mode, spotify ? 1 : 0, expectedID, verified, background ? Self.quiet : Self.events, store)
            }
            if result == 12 || result == 56 {
                if count < 0 && ports.isEmpty { return 58 }
                if remote && local.isEmpty && ports.isEmpty { return 59 }
            }
            return result
        } catch { return 36 }
    }

    static func receipt(_ dir: URL) {
        guard let info = NSDictionary(contentsOf: dir.appendingPathComponent("Info.plist")),
              let id = info["CFBundleIdentifier"] as? String,
              let data = try? Data(contentsOf: dir.appendingPathComponent("embedded.mobileprovision")),
              let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8),in:start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound),format:nil) as? [String:Any],
              let expiry = profile["ExpirationDate"] as? Date else { return }
        AppPresence.restored(id)
        var rows = Library.load(Library.installed).filter { $0.id != id }
        rows.append(SignedApp(id:id,name:info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? id,icon:AppImages.read(id) ?? AppImages.embedded(dir,info),expiry:expiry.timeIntervalSince1970))
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory,withIntermediateDirectories:true)
        try? JSONEncoder().encode(rows).write(to:Library.installed,options:.atomic)
    }
}
