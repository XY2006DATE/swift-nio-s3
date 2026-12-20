# swift-nio-s3

[简体中文](README.md) · [English](README.en.md) · **日本語** · [한국어](README.ko.md) · [Русский](README.ru.md) · [हिन्दी](README.hi.md)

[EasyConnection Protocols](https://github.com/XY2006DATE/EasyConnection-Protocols)

`NIOS3Async` は、S3 バケット全体または指定したプレフィックス配下のオブジェクトを扱う Swift の非同期クライアントです。HTTP 通信には `URLSession`、応答を一定サイズまで保持するバッファーには SwiftNIO の `ByteBuffer`、AWS Signature Version 4 の署名には CryptoKit を使います。

## Swift Package Manager でのインストール

Swift 6.2 以降が必要です。iOS 16 以降、macOS 13 以降、visionOS 1 以降に対応しています。

```swift
// パッケージの依存関係
.package(url: "https://github.com/XY2006DATE/swift-nio-s3.git", from: "0.1.0")

// ターゲットの依存関係
.product(name: "NIOS3Async", package: "swift-nio-s3")
```

## 使用例

この例では `team/report.pdf` の有無を確認し、存在すれば同じバケット内の `team/report copy.pdf` にコピーします。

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

### 接続設定

- `endpoint` には、バケット名やパスを含まないリージョンのサービス URL を指定します。パス形式のアドレスを使う S3 互換サービスでは `pathStyle: true` を指定してください。
- HTTPS を使い、アクセスキーはソース管理の対象から外してください。クライアントはリダイレクトを追跡しません。
- このバージョンではアクセスキー ID とシークレットアクセスキーを使います。セッショントークンやロールの認証情報プロバイダーには対応していません。指定したプレフィックス配下のオブジェクトを一覧表示できる権限が必要です。

## ファイル操作

- **パス** · 指定したプレフィックスをルートとする、デコード済みの絶対パスを渡します。大文字と小文字は区別されます。`.` や `..` というパス要素、曖昧な名前、ルートの変更は受け付けません。アクセス制御にはバケットポリシーを使ってください。空のフォルダーは、キーが `/` で終わる 0 バイトのオブジェクトで表します。
- **読み取りとアップロード** · `ListObjectsV2` のページ分割、条件付きの範囲読み取り、新規作成時のみの書き込み、`ETag` を照合した置き換えに対応します。`read` で一度に読み取れるのは最大 64 MiB です。大きなファイルには `upload` を使います。リーダーが順番に渡すパートは、各パート最大 64 MiB、合計 10,000 個までです。
- **コピー** · 同一バケット内では `CopyObject` または `UploadPartCopy` を使います。フォルダーの場合、クライアントはメタデータを列挙します。コピーに失敗しても、オブジェクトをダウンロードして再アップロードすることはありません。コピー先が存在せず、サービスが条件付き操作に対応している必要があります。マルチパートコピーでは、基本的なオブジェクトヘッダーとカスタムメタデータを引き継ぎます。タグ、ACL、バージョン履歴はファイル API の対象外です。
- **移動** · すべてのコピーを検証してから、条件付きで移動元を削除します。複数オブジェクトの操作はアトミックではないため、失敗するとコピー済みのオブジェクトや移動元の一部が残る場合があります。同時書き込みを避け、接続が切れた際に未完了のマルチパートアップロードを削除するライフサイクルルールを設定してください。
- **削除** · 現在のキーを対象とします。バージョニングが有効なバケットでは、過去のバージョンが残ることがあります。クライアントはバージョン履歴を消去したり、バケットポリシーを変更したりしません。

## テスト

`swift test` で署名、XML、パス処理のオフラインテストを実行します。

結合テストには `localhost` または `127.0.0.1` 上に、バージョニングを有効にしていない使い捨てのバケットを用意します。実行前に環境変数 `S3_TEST_ENDPOINT`、`S3_TEST_REGION`、`S3_TEST_BUCKET`、`S3_TEST_ACCESS_KEY`、`S3_TEST_SECRET_KEY` を設定してください。テストではランダムなプレフィックスを作成し、ページ分割、マルチパート転送とコピー、キャンセル、競合、移動、再帰削除を検証します。

## ライセンス

Apache 2.0 です。詳細は [LICENSE.txt](LICENSE.txt) をご覧ください。このパッケージは [SwiftNIO](https://github.com/apple/swift-nio) に依存しています。
