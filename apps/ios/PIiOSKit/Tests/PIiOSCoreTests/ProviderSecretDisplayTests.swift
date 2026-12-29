import Foundation
import XCTest
@testable import PIiOSCore

final class ProviderSecretDisplayTests: XCTestCase {
    func testKeyMetadataAndBindingControlSecretDisplayAndAvailability() {
        checkSecretLabelsAndGuidanceReflectStorageAndLocalAvailability()
        XCTAssertNoThrow(try RACPV2ProviderKeyStorageChecks().checkDecodesOptionalKeyStorage())
        checkBindingDistinguishesAvailabilityAndRejectsUnknownFields()
    }

    private func checkSecretLabelsAndGuidanceReflectStorageAndLocalAvailability() {
        let cases: [(String, Bool, String?, ProviderSecretStatus, String)] = [
            ("none", false, nil, .notRequired, "无需密钥"),
            ("api_key", true, "sk-…1234", .serverManaged(mask: "sk-…1234"), "密钥 sk-…1234"),
            ("api_key", false, nil, .missing, "无密钥"),
        ]
        for (authKind, hasApiKey, mask, expected, label) in cases {
            let status = ProviderSecretDisplay.status(authKind: authKind, hasApiKey: hasApiKey,
                                                      apiKeyMask: mask, keyStorage: nil, hasLocalKey: false)
            XCTAssertEqual(status, expected, label)
            XCTAssertEqual(ProviderSecretDisplay.text(status), label)
        }

        for (hasLocalKey, label) in [(true, "本机有密钥"), (false, "本机缺密钥")] {
            let status = ProviderSecretDisplay.status(authKind: "api_key", hasApiKey: true,
                                                      apiKeyMask: nil, keyStorage: "client", hasLocalKey: hasLocalKey)
            XCTAssertEqual(status, .localOnly(hasLocalKey: hasLocalKey), label)
            XCTAssertEqual(ProviderSecretDisplay.text(status), label)
            XCTAssertEqual(ProviderSecretDisplay.localText(hasLocalKey: hasLocalKey), label)
            XCTAssertEqual(ProviderSecretDisplay.text(authKind: "api_key", hasApiKey: true, apiKeyMask: nil,
                                                      keyStorage: nil, hasLocalKey: hasLocalKey), label,
                           "旧记录缺 keyStorage 时仍应区分本机密钥有无")
        }

        XCTAssertNil(ProviderSecretDisplay.missingKeyGuidance(.notRequired))
        XCTAssertNil(ProviderSecretDisplay.missingKeyGuidance(.localOnly(hasLocalKey: true)))
        XCTAssertNil(ProviderSecretDisplay.missingKeyGuidance(.serverManaged(mask: "…")))
        XCTAssertNil(ProviderSecretDisplay.missingKeyGuidance(.missing))

        let guidance = ProviderSecretDisplay.missingKeyGuidance(.localOnly(hasLocalKey: false))
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("重新填写 API Key") == true)
    }
}

struct RACPV2ProviderKeyStorageChecks {
    private let baseJSON = """
    {
      "id": "6f1c2a3e-4b5d-4c7e-8f90-a1b2c3d4e5f6",
      "name": "DeepSeek",
      "vendorKey": "deepseek",
      "type": "openai_compatible",
      "protocol": "openai_completions",
      "baseUrl": "https://api.deepseek.com",
      "authKind": "api_key",
      "hasApiKey": true,
      "apiKeyMask": null,
      "isDefault": true,
      "models": [],
      "createdAt": "2026-11-05T00:00:00.000Z",
      "updatedAt": "2026-11-05T00:00:00.000Z"
    }
    """

    func checkDecodesOptionalKeyStorage() throws {
        let json = baseJSON.replacingOccurrences(
            of: "\"apiKeyMask\": null,",
            with: "\"apiKeyMask\": null,\n  \"keyStorage\": \"client\","
        )
        let provider = try JSONDecoder().decode(RACPV2Provider.self, from: Data(json.utf8))
        XCTAssertEqual(provider.keyStorage, "client")
        XCTAssertTrue(provider.hasApiKey)
        XCTAssertNil(provider.apiKeyMask)
        let olderProvider = try JSONDecoder().decode(RACPV2Provider.self, from: Data(baseJSON.utf8))
        XCTAssertNil(olderProvider.keyStorage)
    }
}
