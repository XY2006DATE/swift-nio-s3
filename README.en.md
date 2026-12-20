# swift-nio-s3

[简体中文](README.md) · **English** · [日本語](README.ja.md) · [한국어](README.ko.md) · [Русский](README.ru.md) · [हिन्दी](README.hi.md)

[EasyConnection Protocols](https://github.com/XY2006DATE/EasyConnection-Protocols)

`NIOS3Async` is an async Swift client for one S3 bucket or a prefix within it. It uses `URLSession` for HTTP, SwiftNIO’s `ByteBuffer` for bounded response buffering and CryptoKit for AWS Signature Version 4.

## Install with Swift Package Manager

Requires Swift 6.2 or later. Supports iOS 16+, macOS 13+ and visionOS 1+.

```swift
// Package dependencies
.package(url: "https://github.com/XY2006DATE/swift-nio-s3.git", from: "0.1.0")

// Target dependencies
.product(name: "NIOS3Async", package: "swift-nio-s3")
```

## Example

This example checks for `team/report.pdf`. If it exists, the client copies it to `team/report copy.pdf` in the same bucket.

```swift
import Foundation
import NIOS3Async

func duplicateReport(accessKey: String, secretKey: String) async throws {
    let client = try S3Client(
        endpoint: URL(string: "https://s3.eu-west-1.amazonaws.com")!,
        region: "eu-west-1", bucket: "example-documents",
        prefix: "team", pathStyle: false,
        accessKey: accessKey, secretKey: secretKey
    )
    defer { client.close() }
    try await client.check()
    let entries = try await client.list("/")
    if entries.contains(where: { $0.path == "/report.pdf" && !$0.isDirectory }) {
        try await client.copy("/report.pdf", to: "/report copy.pdf")
    }
}
```

### Connection settings

- Set `endpoint` to the regional service URL without a bucket name or path. Set `pathStyle: true` for S3-compatible services that use path-style addressing.
- Use HTTPS and keep access keys out of source control. The client never follows redirects.
- This version accepts an access key ID and a secret access key. Session tokens and role credential providers are unsupported. The server must allow listing objects under the configured prefix.

## File operations

- **Paths** · Pass decoded, case-sensitive absolute paths rooted at the configured prefix. The client rejects `.` and `..` segments, ambiguous names and changes to the root. Enforce access with bucket policies. Empty folders use zero-byte objects with keys ending in `/`.
- **Reads and uploads** · The client supports `ListObjectsV2` pagination, conditional range reads, create-only writes and `ETag`-guarded replacements. Each `read` call can fetch up to 64 MiB. Use `upload` for large files. The reader supplies parts sequentially. Each upload can contain up to 10,000 parts, with a limit of 64 MiB per part.
- **Copy** · Same-bucket copies use `CopyObject` or `UploadPartCopy`. The client enumerates metadata for folders. It never downloads and reuploads objects, even if copying fails. The destination must be new and the service must support conditional operations. Multipart copy preserves basic object headers and custom metadata. The file API does not manage tags, ACLs or version history.
- **Move** · The client verifies all copies before conditionally deleting the sources. Multi-object operations are not atomic. A failure may leave completed copies or some source files in place. Avoid concurrent writers and configure a lifecycle rule to clean up incomplete multipart uploads after connection loss.
- **Delete** · Deletion targets current keys. A versioned bucket can retain earlier versions. The client never purges version history or changes bucket policies.

## Tests

Run `swift test` for offline tests of signing, XML and path handling.

For integration tests, use a disposable, unversioned bucket on `localhost` or `127.0.0.1`. Set `S3_TEST_ENDPOINT`, `S3_TEST_REGION`, `S3_TEST_BUCKET`, `S3_TEST_ACCESS_KEY` and `S3_TEST_SECRET_KEY` in the environment before running the tests. The tests create random prefixes and exercise pagination, multipart transfer and copy, cancellation, conflicts, moves and recursive deletion.

## License

Apache 2.0. See [LICENSE.txt](LICENSE.txt). This package depends on [SwiftNIO](https://github.com/apple/swift-nio).
