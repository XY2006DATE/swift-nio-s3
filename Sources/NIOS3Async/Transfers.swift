import Foundation

extension S3Client {
    public func read(_ path: String, offset: UInt64 = 0, length: Int, ifMatch etag: String? = nil) async throws
        -> Data
    {
        let key = try key(path)
        guard length > 0 else { return Data() }
        guard length <= 64 << 20, UInt64(length) <= UInt64.max - offset else { throw S3Error.tooLarge }
        var headers = ["range": "bytes=\(offset)-\(offset + UInt64(length) - 1)"]
        headers["if-match"] = etag
        let reply = try await send("GET", key, headers: headers, limit: length)
        guard reply.status == 206, !reply.data.isEmpty,
            let range = reply.header("Content-Range"),
            range.hasPrefix("bytes \(offset)-\(offset + UInt64(reply.data.count) - 1)/"),
            let total = range.split(separator: "/").last.flatMap({ UInt64($0) }),
            total > offset, min(UInt64(length), total - offset) == UInt64(reply.data.count),
            etag == nil || reply.header("ETag") == etag
        else { throw S3Error.changed }
        return reply.data
    }

    public func write(_ path: String, data: Data, replacing etag: String? = nil) async throws {
        try await upload(path, size: UInt64(data.count), replacing: etag) { start, count in
            let index = data.startIndex + Int(start)
            return data.subdata(in: index..<(index + count))
        }
    }

    /// The reader is called in order, once per part. Passing no ETag requests exclusive creation.
    public func upload(
        _ path: String, size: UInt64, replacing etag: String? = nil,
        read: @Sendable (UInt64, Int) async throws -> Data
    ) async throws {
        let key = try key(path)
        let condition = etag.map { ["if-match": $0] } ?? ["if-none-match": "*"]
        guard size <= 10_000 * UInt64(64 << 20) else { throw S3Error.tooLarge }
        if etag == nil, try await lookup(path) != nil { throw S3Error.conflict }
        let partSize = max(8 << 20, Int((size + 9999) / 10000))
        if size <= partSize {
            let body = try await read(0, Int(size))
            guard body.count == size else { throw S3Error.changed }
            try await send("PUT", key, headers: condition, data: body)
            return
        }
        try await multipart(key, size: size, partSize: partSize, condition: condition) { query, start, length in
            let body = try await read(start, length)
            guard body.count == length else { throw S3Error.changed }
            let reply = try await self.send("PUT", key, query: query, data: body)
            guard let tag = reply.header("ETag"), !tag.isEmpty else { throw S3Error.invalidResponse }
            return tag
        }
    }

    @discardableResult
    func multipart(
        _ key: String, size: UInt64, partSize: Int, condition: [String: String],
        metadata: [String: String] = [:], shouldContinue: @Sendable () async -> Bool = { true },
        part: ([String: String], UInt64, Int) async throws -> String
    ) async throws -> String {
        guard partSize > 0, partSize <= 5_368_709_120, size <= UInt64(partSize) * 10_000 else {
            throw S3Error.tooLarge
        }
        let start = try await send("POST", key, query: ["uploads": ""], headers: metadata)
        let doc = try Document(start.data, expected: "InitiateMultipartUploadResult")
        guard let id = doc.fields["UploadId"], !id.isEmpty else { throw S3Error.invalidResponse }
        do {
            var offset: UInt64 = 0
            var number = 1
            var xml = "<CompleteMultipartUpload>"
            while offset < size {
                try Task.checkCancellation()
                guard number <= 10_000 else { throw S3Error.tooLarge }
                let length = Int(min(UInt64(partSize), size - offset))
                let tag = try await part(["uploadId": id, "partNumber": String(number)], offset, length)
                xml += "<Part><PartNumber>\(number)</PartNumber><ETag>\(Document.escape(tag))</ETag></Part>"
                number += 1
                offset += UInt64(length)
            }
            xml += "</CompleteMultipartUpload>"
            var headers = condition
            headers["content-type"] = "application/xml"
            guard !Task.isCancelled, await shouldContinue() else { throw CancellationError() }
            let reply = try await send("POST", key, query: ["uploadId": id], headers: headers, data: Data(xml.utf8))
            let result = try Document(reply.data, expected: "CompleteMultipartUploadResult")
            guard let tag = result.fields["ETag"], !tag.isEmpty else { throw S3Error.invalidResponse }
            return tag
        } catch {
            _ = await Task { try? await self.send("DELETE", key, query: ["uploadId": id]) }.value
            throw error
        }
    }
}
