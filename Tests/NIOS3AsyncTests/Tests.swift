import Foundation
import Testing

@testable import NIOS3Async

func fixture() throws -> S3Client {
    let env = ProcessInfo.processInfo.environment
    let url = try #require(URL(string: env["S3_TEST_ENDPOINT"] ?? ""))
    guard ["127.0.0.1", "localhost"].contains(url.host ?? "") else { throw S3Error.configuration }
    return try S3Client(
        endpoint: url, region: try #require(env["S3_TEST_REGION"]),
        bucket: try #require(env["S3_TEST_BUCKET"]), prefix: "qa-" + UUID().uuidString,
        accessKey: try #require(env["S3_TEST_ACCESS_KEY"]), secretKey: try #require(env["S3_TEST_SECRET_KEY"]))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["S3_TEST_ENDPOINT"] != nil))
func loopback() async throws {
    let client = try fixture()
    defer { client.close() }
    try await client.check()
    let results = try await client.list()
    #expect(results.isEmpty)
}

@Test func signingAndPaths() throws {
    #expect(Signer.escape("/a b/测试+&?%()", preserveSlash: true) == "/a%20b/%E6%B5%8B%E8%AF%95%2B%26%3F%25%28%29")
    for name in ["a/../b", ".", "x//y", "/absolute", "x\\y", "x/\u{0}"] {
        #expect(throws: S3Error.invalidPath) { try S3Client.validate(name) }
    }
    #expect(throws: S3Error.service(200, "UnsupportedOperation")) {
        try Document(Data("<Error><Code>UnsupportedOperation</Code></Error>".utf8), expected: "CopyObjectResult")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["S3_TEST_ENDPOINT"] != nil))
func operations() async throws {
    let client = try fixture()
    defer { client.close() }
    let path = "/相册 +%/a & b#?.txt"
    let bytes = Data("café 内容".utf8)
    try await client.createDirectory("/相册 +%")
    try await client.createDirectory("/相册 +%/empty")
    try await client.write(path, data: bytes)
    let file = try await client.info(path)
    #expect(file.size == bytes.count)
    let part = try await client.read(path, offset: 1, length: 4, ifMatch: file.etag)
    #expect(part == bytes[1..<5])
    await #expect(throws: S3Error.conflict) { try await client.write(path, data: Data()) }
    await #expect(throws: S3Error.conflict) { try await client.write(path, data: Data(), replacing: "\"different\"") }
    try await client.copy("/相册 +%", to: "/duplicate")
    #expect(try await client.list("/duplicate").count == 2)
    try await client.move("/duplicate", to: "/moved")
    #expect(try await client.lookup("/duplicate") == nil)
    #expect(try await client.read("/moved/a & b#?.txt", length: bytes.count) == bytes)
    await #expect(throws: S3Error.notEmpty) { try await client.removeEmptyDirectory("/moved") }
    try await client.write(path, data: Data(), replacing: file.etag)
    #expect(try await client.info(path).size == 0)
    try await client.remove("/moved", isDirectory: true)
    try await client.remove("/相册 +%", isDirectory: true)
    #expect(try await client.list().isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["S3_TEST_ENDPOINT"] != nil))
func multipart() async throws {
    let client = try fixture()
    defer { client.close() }
    var bytes = Data(repeating: 15, count: 9_000_000)
    bytes.replaceSubrange(6_000_000..<9_000_000, with: Data(repeating: 3, count: 3_000_000))
    try await client.write("/large", data: bytes)
    guard let object = try await client.head(client.key("/large")) else { throw S3Error.missing }
    let tag = try await client.copyObject(
        object, to: client.key("/target"), singleLimit: 1024,
        partSize: 5_242_880, shouldContinue: { true })
    let downloaded = try await client.read("/target", length: bytes.count, ifMatch: tag)
    #expect(bytes == downloaded)
    try await client.remove("/large", isDirectory: false)
    try await client.remove("/target", isDirectory: false)
    #expect(try await client.list().isEmpty)
}

@Test func referenceSignature() throws {
    // Fixed input verified independently with botocore's S3SigV4Auth.
    let signer = Signer(accessKey: "EXAMPLE", secretKey: "unit-test-only", region: "eu-west-1")
    let request = try signer.request(
        origin: "https://photos.s3.eu-west-1.amazonaws.com", path: "/a b/文+%.txt",
        query: ["uploadId": "a+b=", "partNumber": "12"], method: "GET",
        headers: ["range": "bytes=0-9"], body: nil,
        now: Date(timeIntervalSince1970: 1_735_689_600))
    let expected = "1ea85387f42f234aa35b1f927852db2137b2b36362a516341c1649b4f97e4692"
    #expect(request.value(forHTTPHeaderField: "Authorization")?.hasSuffix("Signature=" + expected) == true)
}

@Test func virtualBucketAndClose() async throws {
    let client = try S3Client(
        endpoint: URL(string: "https://s3.eu-west-1.amazonaws.com:443")!,
        region: "eu-west-1", bucket: "photos", prefix: "folder", pathStyle: false,
        accessKey: "EXAMPLE", secretKey: "unit-test-only")
    #expect(client.origin == "https://photos.s3.eu-west-1.amazonaws.com")
    #expect(try client.key("/test") == "folder/test")
    for path in ["/", "/../x", "/dir/\u{301}x", "/\u{0300}", "relative"] {
        #expect(throws: S3Error.invalidPath) { try client.key(path) }
    }
    client.close()
    await #expect(throws: CancellationError.self) { try await client.check() }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["S3_TEST_ENDPOINT"] != nil))
func pagesAndCancellation() async throws {
    let client = try fixture()
    defer { client.close() }
    for path in ["/a", "/b", "/c"] { try await client.write(path, data: Data()) }
    let first = try await client.page(client.prefix, delimiter: true, limit: 2)
    let token = try #require(first.token)
    let last = try await client.page(client.prefix, delimiter: true, limit: 2, token: token)
    #expect(first.objects.count == 2 && last.objects.count == 1 && last.token == nil)
    await #expect(throws: CancellationError.self) {
        try await client.copy("/a", to: "/copy", shouldContinue: { false })
    }
    #expect(try await client.lookup("/copy") == nil)
    try await client.send("PUT", client.key("/a", directory: true), data: Data())
    await #expect(throws: S3Error.invalidPath) { try await client.list() }
    await #expect(throws: S3Error.invalidPath) { try await client.move("/a", to: "/b2") }
    try await client.removeEmptyDirectory("/a")
    for path in ["/a", "/b", "/c"] { try await client.remove(path, isDirectory: false) }
}
