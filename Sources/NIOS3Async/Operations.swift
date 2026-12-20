import Foundation

extension S3Client {
    public func createDirectory(_ path: String) async throws {
        let folder = try key(path, directory: true)
        guard path != "/", try await lookup(path) == nil else { throw S3Error.conflict }
        try await send(
            "PUT", folder, headers: ["if-none-match": "*", "content-type": "application/x-directory"], data: Data())
    }

    public func removeEmptyDirectory(_ path: String) async throws {
        _ = try key(path)
        let folder = try key(path, directory: true)
        let items = try await page(folder, delimiter: false, limit: 2)
        guard items.objects.count == 1, let marker = items.objects.first, marker.key.utf8.elementsEqual(folder.utf8),
            marker.size == 0, items.token == nil
        else { throw S3Error.notEmpty }
        try await erase(marker)
    }

    private func erase(_ object: Object) async throws {
        try await send("DELETE", object.key, headers: ["if-match": object.etag])
    }

    public func remove(_ path: String, isDirectory: Bool) async throws {
        let objects = try await tree(path, directory: isDirectory)
        for object in objects.reversed() {
            try Task.checkCancellation()
            try await erase(object)
        }
    }

    /// Copy within this bucket. No GET of object data is ever used for copy or move.
    public func copy(
        _ path: String, to destination: String,
        shouldContinue: @Sendable () async -> Bool = { true }
    ) async throws {
        try await transfer(path, to: destination, moving: false, shouldContinue: shouldContinue)
    }

    public func move(_ path: String, to destination: String) async throws {
        try await transfer(path, to: destination, moving: true, shouldContinue: { true })
    }

    private func transfer(
        _ path: String, to destination: String, moving: Bool,
        shouldContinue: @Sendable () async -> Bool
    ) async throws {
        let from = try key(path)
        let to = try key(destination)
        guard from != to, !to.hasPrefix(from + "/"), !from.hasPrefix(to + "/") else { throw S3Error.invalidPath }
        guard await shouldContinue() else { throw CancellationError() }
        let item = try await info(path)
        guard try await lookup(destination) == nil else { throw S3Error.conflict }
        let objects = try await tree(path, directory: item.isDirectory)
        guard objects.allSatisfy({ $0.key.utf8.count - from.utf8.count + to.utf8.count <= 1024 }) else {
            throw S3Error.invalidPath
        }
        var copied = [(source: Object, target: String, tag: String)]()
        for object in objects {
            guard !Task.isCancelled, await shouldContinue() else { throw CancellationError() }
            let target = to + String(decoding: object.key.utf8.dropFirst(from.utf8.count), as: UTF8.self)
            let tag = try await copyObject(object, to: target, shouldContinue: shouldContinue)
            guard let saved = try await head(target), saved.size == object.size, saved.etag == tag else {
                throw S3Error.changed
            }
            copied.append((object, target, tag))
        }
        guard moving else { return }
        // A rename on S3 is a sequence of requests. Never remove a source before every copy succeeds.
        for pair in copied {
            guard let current = try await head(pair.source.key), current.etag == pair.source.etag,
                current.size == pair.source.size, try await head(pair.target)?.etag == pair.tag
            else {
                throw S3Error.changed
            }
        }
        var removed = 0
        do {
            for pair in copied.reversed() {
                try Task.checkCancellation()
                guard let target = try await head(pair.target), target.size == pair.source.size,
                    target.etag == pair.tag
                else { throw S3Error.changed }
                try await erase(pair.source)
                removed += 1
            }
            if item.isDirectory {
                let remaining = try await page(from + "/", delimiter: false, limit: 1)
                if !remaining.objects.isEmpty { throw S3Error.partialMove }
            }
        } catch {
            if removed > 0 { throw S3Error.partialMove }
            throw error
        }
    }

    func copyObject(
        _ object: Object, to target: String, singleLimit: UInt64 = 5_000_000_000,
        partSize: Int = 536_870_912, shouldContinue: @Sendable () async -> Bool
    ) async throws -> String {
        let source = Signer.escape("/" + bucket + "/" + object.key, preserveSlash: true)
        let headers = ["x-amz-copy-source": source, "x-amz-copy-source-if-match": object.etag]
        do {
            if object.size <= singleLimit {
                var copyHeaders = headers
                copyHeaders["if-none-match"] = "*"
                let reply = try await send("PUT", target, headers: copyHeaders)
                let doc = try Document(reply.data, expected: "CopyObjectResult")
                guard let tag = doc.fields["ETag"], !tag.isEmpty else { throw S3Error.invalidResponse }
                return tag
            }
            let info = try await send("HEAD", object.key, headers: ["if-match": object.etag])
            let allowed = [
                "content-type", "content-encoding", "content-disposition", "content-language",
                "cache-control", "expires", "x-amz-website-redirect-location",
            ]
            var metadata: [String: String] = [:]
            for (rawName, rawValue) in info.http.allHeaderFields {
                guard let name = (rawName as? String)?.lowercased(), let value = rawValue as? String,
                    name.hasPrefix("x-amz-meta-") || allowed.contains(name)
                else { continue }
                metadata[name] = value
            }
            let minimum = Int(object.size / 10000) + 1
            return try await multipart(
                target, size: object.size, partSize: max(partSize, minimum),
                condition: ["if-none-match": "*"], metadata: metadata,
                shouldContinue: shouldContinue
            ) { query, start, count in
                guard await shouldContinue() else { throw CancellationError() }
                var partHeaders = headers
                partHeaders["x-amz-copy-source-range"] = "bytes=\(start)-\(start + UInt64(count) - 1)"
                let reply = try await self.send("PUT", target, query: query, headers: partHeaders)
                let doc = try Document(reply.data, expected: "CopyPartResult")
                guard let tag = doc.fields["ETag"], !tag.isEmpty else { throw S3Error.invalidResponse }
                return tag
            }
        } catch S3Error.service(let status, let code)
            where [405, 501].contains(status)
            || ["NotImplemented", "UnsupportedOperation", "NotSupported"].contains(code)
        {
            throw S3Error.unsupportedCopy
        }
    }
}
