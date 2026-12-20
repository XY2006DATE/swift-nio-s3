# swift-nio-s3

[简体中文](README.md) · [English](README.en.md) · [日本語](README.ja.md) · **한국어** · [Русский](README.ru.md) · [हिन्दी](README.hi.md)

[EasyConnection Protocols](https://github.com/XY2006DATE/EasyConnection-Protocols)

`NIOS3Async`는 S3 버킷 하나 또는 버킷 안의 지정된 접두사 아래에 있는 객체를 다루는 Swift 비동기 클라이언트입니다. HTTP 통신에는 `URLSession`을, 응답 버퍼 크기를 제한하는 데는 SwiftNIO의 `ByteBuffer`를, AWS Signature Version 4 서명에는 CryptoKit을 사용합니다.

## Swift Package Manager로 설치하기

Swift 6.2 이상이 필요하며 iOS 16 이상, macOS 13 이상, visionOS 1 이상을 지원합니다.

```swift
// 패키지 의존성
.package(url: "https://github.com/XY2006DATE/swift-nio-s3.git", from: "0.1.0")

// 타깃 의존성
.product(name: "NIOS3Async", package: "swift-nio-s3")
```

## 사용 예시

다음 예시는 `team/report.pdf`가 있는지 확인한 뒤, 파일이 있으면 같은 버킷의 `team/report copy.pdf`로 복사합니다.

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

### 연결 설정

- `endpoint`에는 버킷 이름과 경로를 제외한 리전 서비스 URL을 입력하세요. 경로 방식 주소를 쓰는 S3 호환 서비스에서는 `pathStyle: true`를 설정하세요.
- HTTPS를 사용하고 액세스 키는 소스 저장소 밖에서 관리하세요. 클라이언트는 리디렉션을 따르지 않습니다.
- 이 버전은 액세스 키 ID와 보안 액세스 키를 사용합니다. 세션 토큰과 역할 기반 자격 증명 공급자는 지원하지 않습니다. 서버에서 설정한 접두사 아래의 객체 목록을 조회할 수 있어야 합니다.

## 파일 작업

- **경로** · 설정한 접두사를 루트로 삼아 디코딩한 절대 경로를 전달하세요. 대소문자를 구분합니다. 클라이언트는 `.` 또는 `..` 경로 요소, 모호한 이름, 루트 변경을 허용하지 않습니다. 버킷 정책으로 접근 권한을 제어하세요. 빈 폴더는 키가 `/`로 끝나는 0바이트 객체로 표시합니다.
- **읽기 및 업로드** · `ListObjectsV2` 페이지 처리, 조건부 범위 읽기, 새 객체만 쓰기, `ETag` 확인 후 교체를 지원합니다. `read`는 한 번에 최대 64 MiB를 읽습니다. 큰 파일에는 `upload`를 사용하세요. 리더가 파트를 순서대로 제공하며, 파트당 최대 64 MiB씩 10,000개까지 업로드할 수 있습니다.
- **복사** · 같은 버킷 안에서는 `CopyObject` 또는 `UploadPartCopy`를 사용합니다. 폴더를 복사할 때 클라이언트는 메타데이터를 열거합니다. 복사에 실패해도 객체를 내려받아 다시 올리지 않습니다. 대상이 아직 존재하지 않아야 하며 서비스가 조건부 작업을 지원해야 합니다. 멀티파트 복사는 기본 객체 헤더와 사용자 지정 메타데이터를 유지합니다. 파일 API는 태그, ACL, 버전 기록을 관리하지 않습니다.
- **이동** · 클라이언트는 모든 복사본을 검증한 뒤 조건에 맞는 원본을 삭제합니다. 여러 객체에 걸친 작업은 원자적으로 처리되지 않으므로 실패하면 복사본이나 원본 일부가 남을 수 있습니다. 동시 쓰기를 피하고 연결이 끊겼을 때 미완료 멀티파트 업로드를 정리할 수명 주기 규칙을 설정하세요.
- **삭제** · 현재 객체 키를 대상으로 합니다. 버전 관리가 활성화된 버킷에는 이전 버전이 남을 수 있습니다. 클라이언트는 버전 기록을 지우거나 버킷 정책을 변경하지 않습니다.

## 테스트

`swift test`로 서명, XML, 경로 처리를 오프라인에서 테스트합니다.

통합 테스트에는 `localhost` 또는 `127.0.0.1`에 버전 관리를 사용하지 않는 일회용 버킷을 준비하세요. 실행 전에 환경 변수 `S3_TEST_ENDPOINT`, `S3_TEST_REGION`, `S3_TEST_BUCKET`, `S3_TEST_ACCESS_KEY`, `S3_TEST_SECRET_KEY`를 설정하세요. 테스트는 임의의 접두사를 만들고 페이지 처리, 멀티파트 전송과 복사, 취소, 충돌 처리, 이동, 재귀 삭제를 검증합니다.

## 라이선스

Apache 2.0을 따릅니다. 자세한 내용은 [LICENSE.txt](LICENSE.txt)를 참고하세요. 이 패키지는 [SwiftNIO](https://github.com/apple/swift-nio)에 의존합니다.
