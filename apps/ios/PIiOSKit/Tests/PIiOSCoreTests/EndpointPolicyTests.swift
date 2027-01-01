import XCTest

@testable import PIiOSCore

/// 契约 §4.5 / spec AC-04.5：端点预校验的每条拒绝分支都要有中文原因。
final class EndpointPolicyTests: XCTestCase {
    // MARK: 通过

    func testHostValidationClassifiesEndpointSafetyAndResolvesPortPrecedence() {
        checkEndpointAcceptanceAndWarningsDistinguishLoopbackAndPublicHosts()
        checkAC04_5_rejectionsHaveDistinctStableCodesAndReadableReasons()
        checkFirstValidPortWinsAndLegacyProbingRequiresOptIn()
    }

    private func checkEndpointAcceptanceAndWarningsDistinguishLoopbackAndPublicHosts() {
        let cases: [(baseURL: String?, vendor: String)] = [
            ("https://models.example/v1", "custom"),
            ("http://203.0.113.10:8080/v1", "openai_compat"),
            ("https://0.example.com/v1", "custom"),
            (nil, "openai"), ("  ", "openai"), (nil, "anthropic"), (nil, "google"),
        ]
        for (url, vendor) in cases {
            let result = EndpointPolicy.validate(baseUrl: url, vendorKey: vendor)
            let input = "\(vendor), \(String(reflecting: url))"
            XCTAssertTrue(result.isValid, input)
            XCTAssertNil(result.rejection, input)
            XCTAssertNil(result.displayReason, input)
        }

        // 回环地址是产品默认的模型网关（服务名与 Base URL 默认 localhost），必须放行。
        let accepted = [
            "http://localhost:8080/v1",
            "http://localhost:11434/v1",
            "https://api.localhost/v1",
            "http://127.0.0.1:8080/v1",
            "https://[::1]:8443/v1",
            // WHATWG IPv4：十进制整体值、0x 十六进制、省略段、以 0 开头的八进制。
            "http://2130706433/v1",
            "http://0x7f000001/v1",
            "http://127.1/v1",
            "http://0177.0.0.1/v1",
            // IPv6：先展开再判定 ::1 / ::ffff: 变体。
            "http://[0:0:0:0:0:0:0:1]/v1",
        ]

        for denied in ["https://127.3.2.1/v1", "https://[::ffff:127.0.0.1]/v1",
                       "http://[0:0:0:0:0:ffff:127.0.0.1]/v1", "http://[::FFFF:7f00:1]/v1",
                       "https://100.100.100.200/v1",
                       "http://metadata.google.internal/v1",
                       "https://sub.metadata.google.internal/v1",
                       "http://metadata.azure.internal/v1",
                       "http://metadata.oraclecloud.internal/v1",
                       "http://[fd00:ec2::254]/v1",
                       "https://[fd00:0ec2:0:0:0:0:0:254]/v1",
                       "http://[fd20:ce::254]/v1"] {
            XCTAssertFalse(EndpointPolicy.validate(baseUrl: denied, vendorKey: "custom").isValid, denied)
        }
        XCTAssertEqual(EndpointPolicy.implicitBaseURL(forVendorKey: "openai"), "https://api.openai.com/v1")
        XCTAssertEqual(EndpointPolicy.implicitBaseURL(forVendorKey: "anthropic"), "https://api.anthropic.com")
        XCTAssertEqual(EndpointPolicy.implicitBaseURL(forVendorKey: "google"), "https://generativelanguage.googleapis.com/v1beta")
        XCTAssertNil(EndpointPolicy.implicitBaseURL(forVendorKey: "custom"))
        XCTAssertNotNil(EndpointPolicy.hostCompatibilityWarning(baseUrl: "https://100.64.0.1/v1"))
        XCTAssertNil(EndpointPolicy.hostCompatibilityWarning(baseUrl: "https://100.128.0.1/v1"))
        for baseUrl in accepted {
            let result = EndpointPolicy.validate(baseUrl: baseUrl, vendorKey: "custom")
            XCTAssertTrue(result.isValid, "\(baseUrl) 应被放行，实际：\(String(describing: result.rejection))")
            XCTAssertNil(result.displayReason, baseUrl)
        }

        for address in ["http://example.org/v1", "http://192.168.1.20/v1", "http://[::ffff:127.0.0.1]/v1"] {
            let warning = EndpointPolicy.hostCompatibilityWarning(baseUrl: address)
            XCTAssertTrue(warning?.contains("allowedHttpProviderOrigins") == true, address)
            XCTAssertTrue(warning?.contains("HTTPS") == true, address)
        }
        for address in ["http://localhost:8080", "http://127.1/v1", "http://[0:0:0:0:0:0:0:1]/v1", "https://example.org/v1"] {
            XCTAssertNil(EndpointPolicy.hostCompatibilityWarning(baseUrl: address), address)
        }
        XCTAssertTrue(EndpointPolicy.hostCompatibilityWarning(baseUrl: "https://192.168.1.20/v1")?.contains("私网 IP") == true)
    }

    // MARK: 统一要求：任何拒绝都有中文原因与稳定 code

    private func checkAC04_5_rejectionsHaveDistinctStableCodesAndReadableReasons() {
        let inputs: [(String?, String, EndpointRejection)] = [
            (nil, "custom", .missingBaseURL(vendorKey: "custom")),
            ("models.example/v1", "custom", .malformedURL("models.example/v1")),
            ("ftp://models.example/v1", "custom", .unsupportedScheme("ftp")),
            ("ws://models.example/v1", "custom", .unsupportedScheme("ws")),
            ("https://user@models.example/v1", "custom", .userInfoNotAllowed("https://user@models.example/v1")),
            ("https://user:s3cr3t@models.example/v1", "custom", .userInfoNotAllowed("https://user:s3cr3t@models.example/v1")),
            ("https://models.example/v1?a=1", "custom", .queryNotAllowed("https://models.example/v1?a=1")),
            ("https://models.example/v1?api-version=2", "custom", .queryNotAllowed("https://models.example/v1?api-version=2")),
            ("https://models.example/v1#a", "custom", .fragmentNotAllowed("https://models.example/v1#a")),
            ("https://models.example/v1#frag", "custom", .fragmentNotAllowed("https://models.example/v1#frag")),
            ("http://box.local/v1", "custom", .localHostname("box.local")),
            ("https://box.local/v1", "custom", .localHostname("box.local")),
            ("http://0.0.0.0/v1", "custom", .wildcardHost("0.0.0.0")),
            ("http://0.0.0.0:8080/v1", "custom", .wildcardHost("0.0.0.0")),
            ("http://0.1.2.3/v1", "custom", .wildcardHost("0.1.2.3")),
            ("http://169.254.1.1/v1", "custom", .linkLocalHost("169.254.1.1")),
            ("http://169.254.10.20/v1", "custom", .linkLocalHost("169.254.10.20")),
            ("http://metadata.google.internal/v1", "custom", .metadataHost("metadata.google.internal")),
            ("https://sub.metadata.azure.internal/v1", "custom", .metadataHost("sub.metadata.azure.internal")),
            ("http://metadata.oraclecloud.internal/v1", "custom", .metadataHost("metadata.oraclecloud.internal")),
            ("http://[fd00:ec2::254]/v1", "custom", .metadataHost("fd00:ec2::254")),
            ("https://[fd20:ce::254]/v1", "custom", .metadataHost("fd20:ce::254")),
            ("http://[::]/v1", "custom", .ipv6Unspecified("::")),
            ("https://[::]/v1", "custom", .ipv6Unspecified("::")),
            ("https://[::ffff:10.0.0.1]/v1", "custom", .ipv4MappedIPv6("::ffff:10.0.0.1")),
            ("https://models.example/v1", "ollama", .excludedVendorKey("ollama")),
            ("https://models.example/v1", "lmstudio", .excludedVendorKey("lmstudio")),
            ("https://models.example/v1", "local", .excludedVendorKey("local")),
            ("https://models.example/v1", "OLLAMA", .excludedVendorKey("ollama")),
        ]

        for (baseUrl, vendorKey, expected) in inputs {
            let result = EndpointPolicy.validate(baseUrl: baseUrl, vendorKey: vendorKey)
            let input = "\(vendorKey), \(String(reflecting: baseUrl))"
            XCTAssertFalse(result.isValid, input)
            guard let rejection = result.rejection else {
                XCTFail("期望被拒绝：\(input)")
                continue
            }
            XCTAssertEqual(rejection, expected, input)
            XCTAssertFalse(rejection.code.isEmpty, input)
            XCTAssertFalse(rejection.message.isEmpty, input)
            XCTAssertTrue(
                rejection.message.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
                "\(input) 拒绝原因应为中文：\(rejection.message)"
            )
        }

        let codes = EndpointPolicyTests.allRejections.map(\.code)
        XCTAssertEqual(Set(codes).count, codes.count, "每个拒绝分支的 code 必须唯一：\(codes)")
        for rejection in EndpointPolicyTests.allRejections {
            XCTAssertFalse(rejection.message.isEmpty)
        }
        XCTAssertTrue(
            EndpointRejection.ipv6Loopback("0::1").message.contains("仅允许原生 ::1"),
            "ipv6Loopback 文案不得误称原生 ::1 被拒绝"
        )
    }

    private static let allRejections: [EndpointRejection] = [
        .excludedVendorKey("ollama"),
        .missingBaseURL(vendorKey: "custom"),
        .malformedURL("x"),
        .unsupportedScheme("ftp"),
        .userInfoNotAllowed("x"),
        .queryNotAllowed("x"),
        .fragmentNotAllowed("x"),
        .loopbackHost("localhost"),
        .localHostname("box.local"),
        .wildcardHost("0.0.0.0"),
        .linkLocalHost("169.254.1.1"),
        .metadataHost("metadata.google.internal"),
        .ipv6Unspecified("::"),
        .ipv6Loopback("::1"),
        .ipv4MappedIPv6("::ffff:127.0.0.1"),
    ]
}
