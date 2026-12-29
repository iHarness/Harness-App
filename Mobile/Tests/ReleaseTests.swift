import Foundation
import CryptoKit

@main
struct ReleaseTests {
    static func main() throws {
        let payload = Data("test archive".utf8)
        let digest = SHA256.hash(data:payload).map { String(format:"%02x",$0) }.joined()
        let bytes = try JSONSerialization.data(withJSONObject:[
            "version":"4.4.0","build":47,"size":payload.count,"sha256":digest
        ])
        let key = Curve25519.Signing.PrivateKey()
        let signature = try key.signature(for:bytes)
        func envelope(_ message:Data) throws -> Data {
            try JSONSerialization.data(withJSONObject:[
                "message":message.base64EncodedString(),"signature":signature.base64EncodedString()
            ])
        }
        let release = try PhoneRelease.validate(envelope(bytes),publicKey:key.publicKey.rawRepresentation)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        try payload.write(to:temp)
        let valid = try release.matches(temp)
        precondition(valid)
        try Data(repeating:0,count:payload.count).write(to:temp)
        let modified = try release.matches(temp)
        precondition(!modified)
        let edited = try envelope(bytes+Data([32]))
        precondition((try? PhoneRelease.validate(edited,publicKey:key.publicKey.rawRepresentation)) == nil)
        precondition((try? PhoneRelease.validate(envelope(bytes))) == nil)
        print("Release integrity checks passed")
    }
}
