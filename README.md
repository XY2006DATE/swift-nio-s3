# swift-nio-s3

NIOS3Async is an async Swift client for one S3 bucket or a prefix within it.
It uses URLSession for HTTP, SwiftNIO ByteBuffer for bounded response buffering,
and CryptoKit for AWS Signature Version 4. It targets iOS 16+, macOS 13+ and
visionOS 1+ with Swift 6.2 or newer.

## Add to a Swift package

```swift
// Package dependencies
.package(url: "https://github.com/XY2006DATE/swift-nio-s3.git", from: "0.1.0")

// Target dependencies
.product(name: "NIOS3Async", package: "swift-nio-s3")
```

## Example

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

Supply the regional endpoint without the bucket name or any path. Set
`pathStyle: true` for an endpoint such as a private S3-compatible server.
Use HTTPS, keeping access keys outside source control. Requests never follow
redirects. This version uses an access key ID and secret, with no session-token
or role provider. The server must permit listing the configured prefix.

## File operations

- Pass decoded, case-sensitive absolute paths under the configured prefix.
  Dot segments, ambiguous names and modifications of the root are rejected.
  Use bucket policies to enforce access. Empty folders use zero-byte keys ending in a slash.
- ListObjectsV2 pagination, conditional range reads, exclusive writes and
  ETag-guarded replacement are supported. Use `upload` for large files.
  The reader supplies parts sequentially. Use ranged `read` calls of up to
  64 MiB each. Uploads allow 10,000 parts of up to 64 MiB.
- Same-bucket copies use CopyObject or UploadPartCopy with no object download.
  Folder operations enumerate metadata. A failed copy never switches to a
  client-side file relay. Copies have new destinations and require a service
  supporting conditional operations. Basic object headers and custom metadata
  are carried over on multipart copy. Tags, ACLs and version history are outside
  the file abstraction.
- Moves verify the copies before issuing conditional source deletes. Multi-object
  operations are not atomic. A failure can leave completed copies or some source
  files in place. Avoid concurrent writers and configure lifecycle cleanup for
  incomplete multipart uploads if a connection is lost.
- Deletion targets current keys. A versioned bucket can retain earlier versions.
  The client never purges version history or changes bucket policies.

## Verification

Run `swift test` for offline signing, XML and path tests. For integration tests,
use a disposable unversioned bucket on localhost or 127.0.0.1. Set
`S3_TEST_ENDPOINT`, `S3_TEST_REGION`, `S3_TEST_BUCKET`, `S3_TEST_ACCESS_KEY`
and `S3_TEST_SECRET_KEY` in the environment. These tests create random prefixes
and exercise pagination, multipart transfer and copy, cancellation, conflicts,
moves and recursive removal.

## License

Apache 2.0. See [LICENSE.txt](LICENSE.txt). The package depends on
[SwiftNIO](https://github.com/apple/swift-nio).
