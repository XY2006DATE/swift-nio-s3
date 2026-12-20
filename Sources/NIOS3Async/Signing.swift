import CryptoKit
import Foundation

extension Sequence where Element == UInt8 {
    fileprivate var hex: String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
}

struct Signer: Sendable {
    let accessKey: String
    let secretKey: String
    let region: String

    static func escape(_ value: String, preserveSlash: Bool = false) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var bytes: [UInt8] = []
        for c in value.utf8 {
            switch c {
            case 65...90, 97...122, 48...57, 45, 46, 95, 126: bytes.append(c)
            case 47 where preserveSlash: bytes.append(c)
            default: bytes += [37, digits[Int(c >> 4)], digits[Int(c & 15)]]
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func request(
        origin: String, path: String, query: [String: String], method: String,
        headers: [String: String], body: Data?, now: Date = Date()
    ) throws -> URLRequest {
        let uri = Self.escape(path, preserveSlash: true)
        let params = query.map { Self.escape($0.key) + "=" + Self.escape($0.value) }.sorted().joined(separator: "&")
        guard let url = URL(string: origin + uri + (params.isEmpty ? "" : "?" + params)),
            let authority = origin.components(separatedBy: "://").last
        else { throw S3Error.configuration }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = formatter.string(from: now)
        let day = String(timestamp.prefix(8))
        let scope = day + "/" + region + "/s3/aws4_request"
        let payload = SHA256.hash(data: body ?? Data()).hex
        var fields = headers
        fields["host"] = authority
        fields["x-amz-date"] = timestamp
        fields["x-amz-content-sha256"] = payload
        guard fields.values.allSatisfy({ !$0.utf8.contains(where: { $0 < 32 || $0 == 127 }) }) else {
            throw S3Error.invalidResponse
        }
        let names = fields.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonical = names.map { $0 + ":" + fields[$0]!.split(separator: " ").joined(separator: " ") + "\n" }
            .joined()
        let request = [method, uri, params, canonical, signed, payload].joined(separator: "\n")
        let input = ["AWS4-HMAC-SHA256", timestamp, scope, SHA256.hash(data: Data(request.utf8)).hex].joined(
            separator: "\n")
        var key = Data(("AWS4" + secretKey).utf8)
        for component in [day, region, "s3", "aws4_request", input] {
            key = Data(HMAC<SHA256>.authenticationCode(for: Data(component.utf8), using: SymmetricKey(data: key)))
        }
        var result = URLRequest(url: url)
        result.httpMethod = method
        result.httpBody = body
        result.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (name, value) in fields { result.setValue(value, forHTTPHeaderField: name) }
        let auth =
            "AWS4-HMAC-SHA256 Credential=" + accessKey + "/" + scope + ", SignedHeaders=" + signed + ", Signature="
            + key.hex
        result.setValue(auth, forHTTPHeaderField: "Authorization")
        return result
    }
}
