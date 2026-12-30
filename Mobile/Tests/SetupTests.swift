import Foundation
@main struct SetupTests {
    static func main() throws {
        var fields = ["email":"test@example.org","key":"AQ==","pair":"Ag==","receipt":Data(repeating:1,count:32).base64EncodedString()]
        let data = try JSONEncoder().encode(fields)
        let decoded = try SetupPacket.decode(data)
        precondition(decoded.key == Data([1]) && decoded.pair == Data([2]))
        for key in fields.keys {
            var bad = fields
            bad[key] = ""
            precondition((try? SetupPacket.decode(JSONEncoder().encode(bad))) == nil)
        }
        fields["key"] = Data(repeating:2,count:8193).base64EncodedString()
        precondition((try? SetupPacket.decode(JSONEncoder().encode(fields))) == nil)
        print("Setup packet validation passed")
    }
}
