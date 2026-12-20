# swift-nio-s3

**简体中文** · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Русский](README.ru.md) · [हिन्दी](README.hi.md)

[EasyConnection Protocols](https://github.com/XY2006DATE/EasyConnection-Protocols)

`NIOS3Async` 是一个异步 Swift 客户端。每个实例负责一个 S3 存储桶，或桶内指定前缀下的对象。客户端用 `URLSession` 发送 HTTP 请求，用 SwiftNIO 的 `ByteBuffer` 限制响应缓冲区的大小，并用 CryptoKit 生成 AWS Signature Version 4 签名。

## 通过 Swift Package Manager 安装

需要 Swift 6.2 或更高版本，支持 iOS 16+、macOS 13+ 和 visionOS 1+。

```swift
// 包依赖
.package(url: "https://github.com/XY2006DATE/swift-nio-s3.git", from: "0.1.0")

// 目标依赖
.product(name: "NIOS3Async", package: "swift-nio-s3")
```

## 示例

下面的示例检查 `team/report.pdf` 是否存在。如果文件存在，客户端会在同一存储桶内将它复制为 `team/report copy.pdf`。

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

### 连接设置

- `endpoint` 填写区域服务地址，不要包含桶名或路径。若自建的 S3 兼容服务使用路径式寻址，请设置 `pathStyle: true`。
- 使用 HTTPS，将密钥保存在代码仓库之外。客户端不跟随重定向。
- 此版本使用访问密钥 ID 和秘密访问密钥，不支持会话令牌或角色凭据提供程序。服务端必须允许列出所配置前缀下的对象。

## 文件操作

- **路径** · 传入相对于配置前缀的绝对路径，需先解码并保留大小写。客户端拒绝含 `.` 或 `..` 路径段的路径、有歧义的名称以及对根目录的修改。请用存储桶策略控制访问权限。空目录以零字节对象表示，对象键以 `/` 结尾。
- **读取和上传** · 支持 `ListObjectsV2` 分页、带条件的范围读取、仅在目标不存在时写入，以及通过 `ETag` 校验后替换。每次调用 `read` 最多读取 64 MiB。大文件请用 `upload`，读取器按顺序提供分片。每次上传最多 10,000 个分片，每片最大 64 MiB。
- **复制** · 同一桶内通过 `CopyObject` 或 `UploadPartCopy` 在服务端复制文件。复制目录时，客户端枚举元数据。即使复制失败，客户端也不会下载对象再上传。目标必须不存在，服务端必须支持条件操作。分片复制保留基本对象头和自定义元数据。此文件接口不管理标签、ACL 或版本历史。
- **移动** · 客户端先验证所有副本，再按条件删除源对象。涉及多个对象的操作不具备原子性，失败时可能留下已复制的对象或部分源文件。请避免并发写入，并配置生命周期规则，清理断线后未完成的分片上传。
- **删除** · 删除操作只针对当前对象键。开启版本控制的存储桶可能保留旧版本。客户端不会清除版本历史或更改存储桶策略。

## 测试

运行 `swift test`，离线测试签名、XML 和路径处理。

集成测试需要在 `localhost` 或 `127.0.0.1` 上准备一个可丢弃、未启用版本控制的测试桶。设置环境变量 `S3_TEST_ENDPOINT`、`S3_TEST_REGION`、`S3_TEST_BUCKET`、`S3_TEST_ACCESS_KEY` 和 `S3_TEST_SECRET_KEY` 后再运行测试。测试会创建随机前缀，验证分页、分片传输与复制、取消、冲突处理、移动及递归删除。

## 许可证

采用 Apache 2.0 许可证，详见 [LICENSE.txt](LICENSE.txt)。本包依赖 [SwiftNIO](https://github.com/apple/swift-nio)。
