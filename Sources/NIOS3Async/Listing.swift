import Foundation

struct Page {
    let objects: [Object]
    let folders: [String]
    let token: String?
}

extension S3Client {
    func page(_ prefix: String, delimiter: Bool, limit: Int = 1000, token: String? = nil) async throws -> Page {
        var query = ["list-type": "2", "prefix": prefix, "max-keys": String(limit), "encoding-type": "url"]
        if delimiter { query["delimiter"] = "/" }
        query["continuation-token"] = token
        let reply = try await send("GET", "", query: query, limit: 8_388_608)
        let doc = try Document(reply.data, expected: "ListBucketResult")
        let encoded = doc.fields["EncodingType"] == "url"
        func decode(_ name: String) throws -> String {
            guard let value = encoded ? name.removingPercentEncoding : name,
                !value.isEmpty, value.utf8.starts(with: prefix.utf8), value.utf8.count <= 1024
            else { throw S3Error.invalidResponse }
            try Self.validate(value.hasSuffix("/") ? String(value.dropLast()) : value)
            return value
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let objects = try doc.objects.map { record -> Object in
            guard let key = record["Key"], let tag = record["ETag"], !tag.isEmpty,
                let size = record["Size"].flatMap(UInt64.init)
            else { throw S3Error.invalidResponse }
            let date = record["LastModified"].flatMap { parser.date(from: $0) ?? plain.date(from: $0) }
            return Object(key: try decode(key), size: size, etag: tag, date: date ?? .distantPast)
        }
        let folders = try doc.folders.map { raw in
            let name = try decode(raw)
            guard delimiter, name.hasSuffix("/"), name.utf8.count > prefix.utf8.count else {
                throw S3Error.invalidResponse
            }
            return name
        }
        let next = doc.fields["NextContinuationToken"]
        guard let truncated = doc.fields["IsTruncated"], ["true", "false"].contains(truncated),
            truncated == "false" || next?.isEmpty == false
        else { throw S3Error.invalidResponse }
        return Page(objects: objects, folders: folders, token: truncated == "true" ? next : nil)
    }

    func tree(_ path: String, directory: Bool) async throws -> [Object] {
        let key = try key(path)
        if !directory {
            guard let original = try await head(key) else { throw S3Error.missing }
            return [original]
        }
        var result = [Object]()
        var tokens = Set<String>()
        var token: String?
        repeat {
            try Task.checkCancellation()
            let batch = try await page(key + "/", delimiter: false, token: token)
            result += batch.objects
            token = batch.token
            if let token, !tokens.insert(token).inserted { throw S3Error.invalidResponse }
        } while token != nil
        guard !result.isEmpty else { throw S3Error.missing }
        return result
    }
}
