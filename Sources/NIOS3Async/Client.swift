import Foundation

public enum S3Error: Error, Sendable, Equatable {
    case configuration, invalidPath, missing, conflict, denied, region, authentication
    case invalidResponse, unsupportedCopy, tooLarge, notEmpty, changed, partialMove
    case service(Int, String)
}

public struct S3Item: Sendable, Equatable {
    public let path: String
    public let isDirectory: Bool
    public let size: UInt64
    public let modifiedAt: Date
    public let etag: String?
    public var name: String { path.split(separator: "/").last.map(String.init) ?? "/" }

    static func folder(_ path: String) -> Self {
        Self(path: path, isDirectory: true, size: 0, modifiedAt: .distantPast, etag: nil)
    }
}

struct Object: Sendable, Equatable {
    let key: String
    let size: UInt64
    let etag: String
    let date: Date
    func file(_ path: String) -> S3Item {
        S3Item(path: path, isDirectory: false, size: size, modifiedAt: date, etag: etag)
    }
}

public final class S3Client: Sendable {
    let origin: String
    let bucket: String
    let base: String
    let prefix: String
    let signer: Signer
    let transport = Transport()

    /// Use a regional origin with no bucket or path in it. The configured prefix is
    /// relative to the bucket root and must not contain leading or trailing slashes.
    public init(
        endpoint: URL, region: String, bucket: String, prefix: String = "", pathStyle: Bool = true,
        accessKey: String, secretKey: String
    ) throws {
        guard let scheme = endpoint.scheme, ["https", "http"].contains(scheme),
            endpoint.user == nil, endpoint.password == nil, endpoint.query == nil, endpoint.fragment == nil,
            ["", "/"].contains(endpoint.path), let host = endpoint.host, !host.isEmpty,
            (1...65535).contains(endpoint.port ?? 443),
            !region.isEmpty,
            region.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
            (3...63).contains(bucket.utf8.count), bucket.first != ".", bucket.last != ".",
            bucket.first != "-", bucket.last != "-", !bucket.contains(".."),
            bucket.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }),
            !accessKey.isEmpty, accessKey.utf8.allSatisfy({ (33...126).contains($0) && ![44, 47].contains($0) }),
            !secretKey.isEmpty, pathStyle || !host.contains(":")
        else { throw S3Error.configuration }
        let port = endpoint.port ?? (scheme == "https" ? 443 : 80)
        let portSuffix = port == (scheme == "https" ? 443 : 80) ? "" : ":\(port)"
        let name = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        origin = scheme + "://" + (pathStyle ? "" : bucket + ".") + name.lowercased() + portSuffix
        self.bucket = bucket
        base = pathStyle ? "/" + bucket + "/" : "/"
        self.prefix = prefix.isEmpty ? "" : prefix + "/"
        if !prefix.isEmpty {
            try Self.validate(prefix)
            guard prefix.utf8.count < 1024 else { throw S3Error.configuration }
        }
        signer = Signer(accessKey: accessKey, secretKey: secretKey, region: region)
    }

    public func close() { transport.close() }

    static func validate(_ relative: String) throws {
        guard !relative.isEmpty, relative.utf8.count <= 1024, ("/" + relative).first == "/",
            relative.filter({ $0 == "/" }).count == relative.utf8.filter({ $0 == 47 }).count,
            !relative.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\\" }),
            relative.utf8.split(separator: 47, omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8)
            })
        else { throw S3Error.invalidPath }
    }

    func key(_ path: String, directory: Bool = false) throws -> String {
        if path == "/" && directory { return prefix }
        guard path.first == "/" else { throw S3Error.invalidPath }
        let relative = String(path.dropFirst())
        try Self.validate(relative)
        let key = prefix + relative + (directory ? "/" : "")
        guard key.utf8.count <= 1024 else { throw S3Error.invalidPath }
        return key
    }

    @discardableResult
    func send(
        _ method: String, _ key: String, query: [String: String] = [:], headers: [String: String] = [:],
        data: Data? = nil, limit: Int = 2_097_152
    ) async throws -> Reply {
        let request = try signer.request(
            origin: origin, path: base + key, query: query, method: method,
            headers: headers, body: data)
        let reply = try await transport.send(request, limit: limit)
        if (200...299).contains(reply.status) { return reply }
        let code = (try? Document(reply.data).fields["Code"]) ?? ""
        switch code {
        case "SignatureDoesNotMatch", "InvalidAccessKeyId", "ExpiredToken", "InvalidToken":
            throw S3Error.authentication
        case "AuthorizationHeaderMalformed", "PermanentRedirect", "IncorrectEndpoint": throw S3Error.region
        default: break
        }
        switch reply.status {
        case 301, 302, 307, 308: throw S3Error.region
        case 401, 403: throw S3Error.denied
        case 404: throw S3Error.missing
        case 409, 412: throw S3Error.conflict
        default: throw S3Error.service(reply.status, String(code.prefix(64)))
        }
    }

    func head(_ key: String) async throws -> Object? {
        do {
            let reply = try await send("HEAD", key)
            guard let size = reply.header("Content-Length").flatMap(UInt64.init),
                let tag = reply.header("ETag"), !tag.isEmpty
            else { throw S3Error.invalidResponse }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let date = reply.header("Last-Modified").flatMap(formatter.date(from:)) ?? Date.distantPast
            return Object(key: key, size: size, etag: tag, date: date)
        } catch S3Error.missing { return nil }
    }

    /// Authenticates a scoped ListObjectsV2 request. Empty prefixes are valid.
    public func check() async throws {
        _ = try await page(prefix, delimiter: true, limit: 1)
    }

    public func lookup(_ path: String) async throws -> S3Item? {
        if path == "/" { return .folder("/") }
        let name = try key(path)
        let object = try await head(name)
        if name.utf8.count < 1024 {
            let result = try await page(name + "/", delimiter: false, limit: 1)
            if !result.objects.isEmpty {
                guard object == nil else { throw S3Error.invalidPath }
                return .folder(path)
            }
        }
        return object?.file(path)
    }

    public func info(_ path: String) async throws -> S3Item {
        guard let item = try await lookup(path) else { throw S3Error.missing }
        return item
    }

    public func list(_ path: String = "/", onPage: (@Sendable ([S3Item]) async throws -> Void)? = nil) async throws
        -> [S3Item]
    {
        let directory = try key(path, directory: true)
        var output: [S3Item] = []
        var seen = Set<String>()
        var tokens = Set<String>()
        var token: String?
        repeat {
            let page = try await page(directory, delimiter: true, token: token)
            var items = [S3Item]()
            func child(_ key: String) throws -> String {
                let name = String(decoding: key.utf8.dropFirst(directory.utf8.count), as: UTF8.self)
                guard !name.utf8.contains(47), seen.insert(name).inserted else { throw S3Error.invalidPath }
                return (path == "/" ? "/" : path + "/") + name
            }
            for object in page.objects where !object.key.utf8.elementsEqual(directory.utf8) {
                items.append(try object.file(child(object.key)))
            }
            for folder in page.folders { items.append(try .folder(child(String(folder.dropLast())))) }
            if !items.isEmpty {
                try await onPage?(items)
                output += items
            }
            token = page.token
            if let token, !tokens.insert(token).inserted { throw S3Error.invalidResponse }
        } while token != nil
        return output
    }
}
