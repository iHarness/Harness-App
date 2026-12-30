import Foundation

struct SetupPacket: Decodable {
    let email: String
    let key: Data
    let pair: Data
    let receipt: Data
    static func decode(_ data:Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self,from:data)
        guard !value.email.isEmpty, value.email.utf8.count <= 320,
              value.email.rangeOfCharacter(from:.controlCharacters) == nil,
              (1...8192).contains(value.key.count), (1...1048576).contains(value.pair.count),
              value.receipt.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
}
