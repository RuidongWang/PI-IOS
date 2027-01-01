import XCTest

@testable import PIiOSCore

/// 契约 §4.2 / §4.3 / §4.4 / §4.6 / §4.7；spec AC-04.2 / AC-04.5 / AC-04.6 / AC-04.7 / AC-05.3。
final class ProviderImportPayloadTests: XCTestCase {
    // MARK: - golden fixture（契约 §4.7）

    func testAC04_2_importSchemaChecksCredentialsHeadersAndReceipts() {
        XCTAssertNoThrow(try checkAC04_2_goldenFixtureEncodesFieldByField())
        checkAC04_2_schemaAcceptsOptionalDefaultsButRejectsMissingOrUnknownFields()
        checkAC04_2_authKindControlsSecretPresenceAndByteLimits()
        checkAC04_2_headersEnforceShapeNamesCountsAndByteLimits()
        checkAC04_6_parsesSuccessReceipt()
        checkAC04_6_explainsEachSkippedReasonWithoutAutoRetry()
        checkAC04_6_preservesUnknownSkippedReason()
        checkFix8_successReceiptToleratesMissingOptionalFields()
        checkAC04_6_parsesKnownAndUnknownFailureCodes()
        checkAdminUnavailableGuidanceUsesPIAdaptorUnit()
        checkAC04_6_reportsUnparseableOutput()
        checkFix7_nonZeroExitCodeWithOnlySuccessMarkerIsNotSuccess()
    }

    private func checkAC04_2_goldenFixtureEncodesFieldByField() throws {
        let model = ProviderModelSpec(
            id: "model/a",
            contextWindow: 120_000,
            maxTokens: 8_000,
            thinkingLevels: ["off", "high"],
            defaultThinkingLevel: "high",
            thinkingProtocol: "adaptive",
            nativeWebSearch: true
        )
        let input = ProviderCreateInput(
            name: "Custom",
            vendorKey: "custom",
            type: "openai_compatible",
            protocol: "openai_compatible",
            authKind: "api_key_and_base_url",
            baseUrl: "https://models.example/v1",
            models: [model],
            secretValue: "{{API_KEY}}",
            temperature: 0
        )
        let payload = ProviderImportPayload.make(
            inputs: [input],
            defaultSelection: ProviderImportDefaultSelection(providerIndex: 0, modelId: "model/a")
        )

        let sourceId = payload.providers[0].sourceId
        // Independent known vector (computed offline from the contract's
        // canonical string), not copied back from the implementation.
        XCTAssertEqual(sourceId, "14d53a9a2984764da07e47b92bc5e9c2")

        let encoded = try ProviderImportEncoder.encode(payload)
        let actual = try JSONDecoder().decode(JSONValue.self, from: encoded)

        let expectedJSON = """
        {
          "version": 1,
          "providers": [
            {
              "sourceId": "\(sourceId)",
              "input": {
                "name": "Custom",
                "vendorKey": "custom",
                "type": "openai_compatible",
                "protocol": "openai_compatible",
                "baseUrl": "https://models.example/v1",
                "authKind": "api_key_and_base_url",
                "secretValue": "{{API_KEY}}",
                "temperature": 0,
                "models": [
                  {
                    "id": "model/a",
                    "contextWindow": 120000,
                    "maxTokens": 8000,
                    "thinkingLevels": ["off", "high"],
                    "defaultThinkingLevel": "high",
                    "thinkingProtocol": "adaptive",
                    "nativeWebSearch": true
                  }
                ]
              }
            }
          ],
          "defaultModel": { "sourceId": "\(sourceId)", "modelId": "model/a" }
        }
        """
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(expectedJSON.utf8))

        XCTAssertEqual(actual, expected, "编码结果必须与契约 §4.7 golden fixture 同形（逐字段等价）")
        let text = try ProviderImportEncoder.encodeToString(ProviderImportPayload.make(inputs: [Self.validInput()]))
        XCTAssertFalse(text.contains("\n"), "stdin 载荷应为单行 JSON")
        XCTAssertTrue(text.hasPrefix("{"))
    }

    // MARK: - sourceId 确定性（AC-05.3）

    func testAC04_7_importValidatesModelIdentityLimitsAndProtocolFields() {
        checkAC05_3_sourceIdentityDependsOnExactVendorEndpointAndModelSet()
        checkAC04_7_validateProtocolTextAndNumericFields()
        checkModelLimitSourcesRoundTripOnlyCatalogOrUserAndRejectNull()
        checkAC04_7_providerAndModelListsEnforceBoundsUniquenessAndEffort()
    }

    private func checkAC05_3_sourceIdentityDependsOnExactVendorEndpointAndModelSet() {
        let input = Self.validInput()
        let first = ProviderSourceID.make(vendorKey: input.vendorKey, baseUrl: input.baseUrl, modelIds: input.models.map(\.id))
        let second = ProviderSourceID.make(vendorKey: input.vendorKey, baseUrl: input.baseUrl, modelIds: input.models.map(\.id))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, input.computedSourceId)
        XCTAssertEqual(ProviderImportEntry.make(input: input).sourceId, first)
        let a = ProviderSourceID.make(vendorKey: "custom", baseUrl: "https://models.example/v1", modelIds: ["model/a", "model/b"])
        let b = ProviderSourceID.make(vendorKey: "custom", baseUrl: "https://models.example/v1", modelIds: ["model/b", "model/a"])
        XCTAssertEqual(a, b, "模型 id 列表排序后参与哈希，声明顺序不影响 sourceId")

        let changed = ProviderSourceID.make(vendorKey: "custom", baseUrl: "https://models.example/v1", modelIds: ["model/a", "model/c"])
        XCTAssertNotEqual(a, changed, "改动任一 model id 必须得到不同 sourceId")

        do {
            var input = Self.validInput()
            let precomposed = "\u{00E9}"
            let decomposed = "e\u{0301}"
            input.models = [precomposed, decomposed].map {
                ProviderModelSpec(id: $0, contextWindow: 120_000, maxTokens: 8_000, thinkingLevels: [])
            }
            input.defaultModelId = decomposed
            let payload = ProviderImportPayload.make(
                inputs: [input],
                defaultSelection: ProviderImportDefaultSelection(providerIndex: 0, modelId: decomposed)
            )
            XCTAssertEqual(ProviderImportValidation.issues(in: payload), [])
            input.models.reverse()
            XCTAssertEqual(input.computedSourceId, payload.providers[0].sourceId)
            input.models.removeFirst()
            let missing = ProviderImportPayload.make(inputs: [input])
            XCTAssertTrue(ProviderImportValidation.issues(in: missing).contains { $0.kind == .defaultNotInList })
        }

        let base = ProviderSourceID.make(vendorKey: "custom", baseUrl: "https://models.example/v1", modelIds: ["model/a"])
        let otherVendor = ProviderSourceID.make(vendorKey: "openai", baseUrl: "https://models.example/v1", modelIds: ["model/a"])
        let otherBase = ProviderSourceID.make(vendorKey: "custom", baseUrl: "https://other.example/v1", modelIds: ["model/a"])
        let noBase = ProviderSourceID.make(vendorKey: "custom", baseUrl: nil, modelIds: ["model/a"])
        XCTAssertEqual(Set([base, otherVendor, otherBase, noBase]).count, 4)

        var payload = ProviderImportPayload.make(inputs: [Self.validInput()])
        payload.providers[0].sourceId = UUID().uuidString
        let issues = ProviderImportValidation.issues(in: payload)
        XCTAssertTrue(issues.contains { $0.kind == .sourceIdNotDeterministic })

        let single = ProviderSourceID.make(vendorKey: "custom", baseUrl: nil, modelIds: ["a,b"])
        let two = ProviderSourceID.make(vendorKey: "custom", baseUrl: nil, modelIds: ["a", "b"])
        XCTAssertNotEqual(single, two, "[\"a,b\"] 与 [\"a\",\"b\"] 不能撞成同一 sourceId")

        // 字段边界也不能靠换行区分：长度前缀让 a\nb 作为 model id 与作为 baseUrl 不同。
        let newlineModel = ProviderSourceID.make(vendorKey: "custom", baseUrl: nil, modelIds: ["a\nb"])
        let newlineBase = ProviderSourceID.make(vendorKey: "custom", baseUrl: "a\nb", modelIds: [])
        XCTAssertNotEqual(newlineModel, newlineBase)
    }

    // MARK: - 合法载荷通过

    private func checkAC04_2_schemaAcceptsOptionalDefaultsButRejectsMissingOrUnknownFields() {
        let input = Self.validInput()
        var noThinking = input
        noThinking.models = [ProviderModelSpec(id: "model/plain", contextWindow: 8_000, maxTokens: 1_000, thinkingLevels: [])]
        var omitDefault = input
        omitDefault.models[0].defaultThinkingLevel = ProviderVendorSchema.defaultThinkingLevelOmit
        for (label, value) in [("minimal", input), ("empty levels", noThinking), ("omitted default", omitDefault)] {
            let payload = ProviderImportPayload.make(inputs: [value])
            XCTAssertEqual(ProviderImportValidation.issues(in: payload), [], label)
            XCTAssertNoThrow(try ProviderImportValidation.validate(payload), label)
        }

        do {
            // name 为空串：解码通过，校验按字段级拦截。
            let emptyName = """
            {"version":1,"providers":[{"sourceId":"deadbeefdeadbeefdeadbeefdeadbeef","input":{
              "name":"","vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
              "authKind":"api_key","baseUrl":"https://models.example/v1","secretValue":"x",
              "models":[{"id":"m","contextWindow":1,"maxTokens":1,"thinkingLevels":[]}]
            }}]}
            """
            let issues = ProviderImportValidation.issues(in: try Self.jsonValue(emptyName))
            XCTAssertTrue(issues.contains { $0.kind == .emptyField && $0.path.hasSuffix(".name") }, "\(issues)")

            // name 整个缺失：必填字段缺失，解码即失败（不得静默通过）。
            let missingName = """
            {"version":1,"providers":[{"sourceId":"deadbeefdeadbeefdeadbeefdeadbeef","input":{
              "vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
              "authKind":"api_key","baseUrl":"https://models.example/v1","secretValue":"x",
              "models":[{"id":"m","contextWindow":1,"maxTokens":1,"thinkingLevels":[]}]
            }}]}
            """
            let missingMaxTokens = """
            {"version":1,"providers":[{"sourceId":"x","input":{
              "name":"n","vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
              "authKind":"api_key","secretValue":"x",
              "models":[{"id":"m","contextWindow":1,"thinkingLevels":[]}]
            }}]}
            """
            for (field, json) in [("name", missingName), ("maxTokens", missingMaxTokens)] {
                let issues = ProviderImportValidation.issues(in: try Self.jsonValue(json))
                XCTAssertTrue(issues.contains { $0.kind == .undecodablePayload }, "缺 \(field) 必须解码失败：\(issues)")
            }
        } catch {
            XCTFail("AC04_2_rejectsEmptyAndMissingRequiredFields: \(error)")
        }

        let json = """
        {"version":1,"providers":[{"sourceId":"x","input":{
          "name":"n","vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
          "authKind":"api_key","secretValue":"x","unexpectedField":true,
          "models":[{"id":"m","contextWindow":1,"maxTokens":1,"thinkingLevels":[],"surprise":1}]
        }}]}
        """
        let issues = ProviderImportValidation.issues(in: Self.rawJSON(json))
        XCTAssertTrue(issues.contains { $0.kind == .unknownField && $0.path.contains("unexpectedField") }, "\(issues)")
        XCTAssertTrue(issues.contains { $0.kind == .unknownField && $0.path.contains("surprise") }, "\(issues)")
    }

    // MARK: - 必填与枚举（AC-04.2）

    private func validationIssues(_ modify: (inout ProviderCreateInput) -> Void) -> [ProviderImportIssue] {
        var input = Self.validInput()
        modify(&input)
        return ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: [input]))
    }

    private func checkAC04_2_authKindControlsSecretPresenceAndByteLimits() {
        for authKind in ["azure_api_key", "oauth"] {
            let issues = validationIssues { $0.authKind = authKind }
            XCTAssertTrue(issues.contains { $0.kind == .invalidEnumValue && $0.path.hasSuffix("authKind") }, "\(authKind): \(issues)")
        }
        let withSecret = validationIssues { $0.authKind = "none" }
        XCTAssertTrue(withSecret.contains { $0.kind == .secretNotAllowed }, "\(withSecret)")
        XCTAssertFalse(withSecret.contains { $0.kind == .invalidEnumValue && $0.path.hasSuffix("authKind") }, "\(withSecret)")
        XCTAssertEqual(validationIssues {
            $0.authKind = "none"
            $0.secretValue = nil
        }, [])

        let limit = String(repeating: "k", count: ProviderVendorSchema.maxSecretBytes)
        XCTAssertEqual(validationIssues { $0.secretValue = limit }, [])
        let invalid: [(String?, ProviderImportIssue.Kind)] = [(nil, .missingRequiredField), (limit + "k", .tooLong)]
        for (secret, expected) in invalid {
            let issues = validationIssues { $0.secretValue = secret }
            XCTAssertTrue(issues.contains { $0.kind == expected && $0.path.hasSuffix("secretValue") }, "\(expected): \(issues)")
        }
    }

    private func checkAC04_7_validateProtocolTextAndNumericFields() {
        checkAC04_5_endpoints()
        let issues = validationIssues {
            $0.type = "ollama_native"
            $0.protocol = "grpc"
        }
        XCTAssertTrue(issues.contains { $0.kind == .invalidEnumValue && $0.path.hasSuffix(".type") })
        XCTAssertTrue(issues.contains { $0.kind == .invalidEnumValue && $0.path.hasSuffix(".protocol") })

        let cases: [(String, ProviderImportIssue.Kind, (inout ProviderCreateInput) -> Void)] = [
            ("name", .tooLong, { $0.name = String(repeating: "n", count: ProviderVendorSchema.maxNameLength + 1) }),
            ("vendorKey", .tooLong, { $0.vendorKey = String(repeating: "v", count: ProviderVendorSchema.maxVendorKeyLength + 1) }),
            ("secretValue", .invalidTextValue, { $0.secretValue = " key\n" }),
            ("baseUrl", .invalidTextValue, { $0.baseUrl = "https://models.example/v1\n" }),
            ("models[0].id", .invalidTextValue, { $0.models[0].id = "model/a\tcopy" }),
            ("models[0].id", .tooLong, { $0.models[0].id = String(repeating: "m", count: ProviderVendorSchema.maxTextLength + 1) }),
            ("models[0].alias", .tooLong, { $0.models[0].alias = String(repeating: "a", count: ProviderVendorSchema.maxAliasLength + 1) }),
            ("thinkingProtocol", .invalidEnumValue, { $0.models[0].thinkingProtocol = "adaptive_v2" }),
        ]
        for (field, expected, modify) in cases {
            let issues = validationIssues(modify)
            XCTAssertTrue(issues.contains { $0.kind == expected && $0.path.hasSuffix(field) }, "\(field): \(expected) in \(issues)")
        }

        let numeric = validationIssues {
            $0.models[0].contextWindow = -1
            $0.models[0].maxTokens = ProviderVendorSchema.maxSafeInteger + 1
        }
        XCTAssertTrue(numeric.contains { $0.kind == .negativeNumber && $0.path.hasSuffix("contextWindow") })
        XCTAssertTrue(numeric.contains { $0.kind == .notSafeInteger && $0.path.hasSuffix("maxTokens") })

        // validate 与 issues 必须同时保留独立字段的错误，不能只返回第一个。
        var invalid = Self.validInput()
        invalid.models[0].contextWindow = -5
        invalid.secretValue = nil
        let payload = ProviderImportPayload.make(inputs: [invalid])
        XCTAssertThrowsError(try ProviderImportValidation.validate(payload)) { error in
            guard let failure = error as? ProviderImportValidationFailure else { return XCTFail("错误类型不对：\(error)") }
            XCTAssertGreaterThanOrEqual(failure.issues.count, 2)
            XCTAssertTrue(failure.issues.contains { $0.kind == .negativeNumber && $0.path.hasSuffix("contextWindow") })
            XCTAssertTrue(failure.issues.contains { $0.kind == .missingRequiredField && $0.path.hasSuffix("secretValue") })
        }
    }

    private func checkModelLimitSourcesRoundTripOnlyCatalogOrUserAndRejectNull() {
        do {
            var input = Self.validInput()
            input.models[0].contextWindowSource = "catalog"
            input.models[0].maxTokensSource = "user"
            let payload = ProviderImportPayload.make(inputs: [input])
            XCTAssertEqual(ProviderImportValidation.issues(in: payload), [])

            let data = try ProviderImportEncoder.encode(payload)
            XCTAssertEqual(try ProviderImportEncoder.decode(data), payload)
            let raw = try JSONDecoder().decode(JSONValue.self, from: data)
            let model = raw.value(at: ["providers"])?.arrayValue?.first?
                .value(at: ["input", "models"])?.arrayValue?.first
            XCTAssertEqual(model?.value(at: ["contextWindowSource"]), .string("catalog"))
            XCTAssertEqual(model?.value(at: ["maxTokensSource"]), .string("user"))
        } catch {
            XCTFail("ModelLimitSourcesAcceptOnlyCatalogAndUser: \(error)")
        }

        let invalid = validationIssues {
            $0.models[0].contextWindowSource = "remote"
            $0.models[0].maxTokensSource = "inferred"
        }
        for field in ["contextWindowSource", "maxTokensSource"] {
            XCTAssertTrue(invalid.contains { $0.kind == .invalidEnumValue && $0.path.hasSuffix(field) }, field)
        }

        do {
            let json = """
            {"version":1,"providers":[{"sourceId":"x","input":{
              "name":"n","vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
              "authKind":"api_key","secretValue":"x",
              "models":[{
                "id":"m","contextWindow":1,"contextWindowSource":null,
                "maxTokens":1,"thinkingLevels":[]
              }]
            }}]}
            """
            let issues = ProviderImportValidation.issues(in: Self.rawJSON(json))
            XCTAssertTrue(issues.contains { $0.kind == .undecodablePayload }, "\(issues)")
        }
    }

    private func checkAC04_7_providerAndModelListsEnforceBoundsUniquenessAndEffort() {
        let inputs = (0...(ProviderVendorSchema.maxProviders)).map { index in
            var input = Self.validInput()
            input.name = "Custom-\(index)"
            input.models = [ProviderModelSpec(id: "model/\(index)", contextWindow: 1, maxTokens: 1, thinkingLevels: [])]
            return input
        }
        let issues = ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: inputs))
        XCTAssertTrue(issues.contains { $0.kind == .tooManyProviders })

        let tooMany = (0...ProviderVendorSchema.maxModels).map { index in
            ProviderModelSpec(id: "model/\(index)", contextWindow: 1, maxTokens: 1, thinkingLevels: [])
        }
        XCTAssertEqual(validationIssues { $0.models = Array(tooMany.dropLast()) }, [])
        for models in [[], tooMany] {
            let errors = validationIssues { $0.models = models }
            XCTAssertTrue(errors.contains { $0.kind == .outOfRange && $0.path.hasSuffix("models") }, "count=\(models.count)")
        }
        let duplicate = validationIssues {
            $0.models = [
                ProviderModelSpec(id: "model/dup", contextWindow: 1, maxTokens: 1, thinkingLevels: []),
                ProviderModelSpec(id: "model/dup", contextWindow: 2, maxTokens: 2, thinkingLevels: []),
            ]
        }
        XCTAssertTrue(duplicate.contains { $0.kind == .duplicateValue && $0.path.hasSuffix("models[1].id") }, "\(duplicate)")
        let blank = validationIssues { $0.models[0].id = "   " }
        XCTAssertTrue(blank.contains { $0.kind == .emptyField && $0.path.hasSuffix("models[0].id") })
        checkThinkingLevels()
        checkDefaultReferences()
        checkPayloadByteLimit()
    }

    private func checkPayloadByteLimit() {
        // 8 × 32 × 4096 字节的合法请求头加上 JSON 结构，单独触发整批 1 MiB 上限。
        let value = String(repeating: "a", count: 4_096)
        let headers = Dictionary(uniqueKeysWithValues: (0..<32).map { ("X-Fixture-\($0)", value) })
        let inputs = (0..<8).map { index in
            var input = Self.validInput(headers: headers)
            input.models[0].id = "model/\(index)"
            return input
        }
        let issues = ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: inputs))
        XCTAssertEqual(issues.map(\.kind), [.payloadTooLarge])
        assertOversize(issues)

        // 单个服务同时超出别名和载荷上限时，两类错误都要报告。
        let longAlias = String(repeating: "a", count: 2_200)
        let combined = validationIssues { input in
            input.models = (0..<ProviderVendorSchema.maxModels).map { index in
                ProviderModelSpec(id: "model/\(index)", contextWindow: 1_000, maxTokens: 1_000,
                                  thinkingLevels: [], alias: longAlias)
            }
        }
        assertOversize(combined)
        XCTAssertEqual(combined.filter { $0.kind == .tooLong && $0.path.hasSuffix(".alias") }.count,
                       ProviderVendorSchema.maxModels)
        XCTAssertEqual(ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: [Self.validInput()])), [])
    }

    private func assertOversize(_ issues: [ProviderImportIssue], file: StaticString = #filePath, line: UInt = #line) {
        guard let issue = issues.first(where: { $0.kind == .payloadTooLarge }) else {
            return XCTFail("超过 1 MiB 的载荷必须被拦下", file: file, line: line)
        }
        XCTAssertEqual(issue.path, "providers", file: file, line: line)
        XCTAssertTrue(issue.message.contains("1 MiB"), issue.message, file: file, line: line)
        XCTAssertTrue(issue.message.contains("字节"), issue.message, file: file, line: line)
    }

    private func checkThinkingLevels() {
        let cases: [([String], String, ProviderImportIssue.Kind, String)] = [
            (["off", "off"], "high", .duplicateValue, "thinkingLevels"),
            (["off", "extreme"], "high", .invalidEnumValue, "thinkingLevels[1]"),
            (["low", "medium"], "max", .defaultNotInList, "defaultThinkingLevel"),
        ]
        for (levels, defaultLevel, expected, field) in cases {
            let issues = validationIssues {
                $0.models[0].thinkingLevels = levels
                $0.models[0].defaultThinkingLevel = defaultLevel
            }
            XCTAssertTrue(issues.contains { $0.kind == expected && $0.path.hasSuffix(field) }, "\(levels) / \(defaultLevel): \(issues)")
        }
    }

    private func checkDefaultReferences() {
        var input = Self.validInput()
        input.defaultModelId = "model/ghost"
        let issues = ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: [input]))
        XCTAssertTrue(issues.contains { $0.kind == .defaultNotInList && $0.path.hasSuffix("defaultModelId") })

        input.defaultModelId = input.models[0].id
        XCTAssertEqual(ProviderImportValidation.issues(in: ProviderImportPayload.make(inputs: [input])), [])

        var payload = ProviderImportPayload.make(
            inputs: [Self.validInput()],
            defaultSelection: ProviderImportDefaultSelection(providerIndex: 0, modelId: "model/a")
        )
        payload.defaultModel?.modelId = "model/ghost"
        XCTAssertTrue(
            ProviderImportValidation.issues(in: payload)
                .contains { $0.kind == .defaultNotInList && $0.path == "defaultModel.modelId" }
        )
    }

    // MARK: - 严格模式与端点（AC-04.2 / AC-04.5）

    private func checkAC04_2_headersEnforceShapeNamesCountsAndByteLimits() {
        let valid = [
            "X-Request-Id": "request-42", "X-Locale": "zh-CN", "X-Latin-1": "café",
        ]
        var input = Self.validInput()
        input.headers = valid
        XCTAssertEqual(Self.validInput(headers: valid), input, "初始化和后续赋值必须保留相同的请求头")
        do {
            let payload = ProviderImportPayload.make(inputs: [input])
            let data = try ProviderImportEncoder.encode(payload)
            let raw = try JSONDecoder().decode(JSONValue.self, from: data)
            XCTAssertEqual(
                raw.value(at: ["providers"])?.arrayValue?.first?.value(at: ["input", "headers"]),
                .object(valid.mapValues(JSONValue.string)),
                "PI-adaptor 要求 headers 是 Record<string, string>，不能编码为 [{name,value}] 数组"
            )
            let decoded = try ProviderImportEncoder.decode(data)
            XCTAssertEqual(decoded, payload)
            XCTAssertEqual(ProviderImportValidation.issues(in: decoded), [])
        } catch {
            XCTFail("请求头编解码失败：\(error)")
        }

        func issues(_ headers: [String: String]) -> [ProviderImportIssue] {
            validationIssues { $0.headers = headers }
        }
        let mixed = issues(["Authorization": "x", "bad header": "x", "Content-Type": "application/json"])
        XCTAssertEqual(mixed.filter { $0.kind == .reservedHeaderName }.count, 2, "\(mixed)")
        XCTAssertTrue(mixed.contains { $0.kind == .invalidHeaderName })
        let duplicates = issues(["X-Test": "a", "x-test": "b"])
        XCTAssertTrue(duplicates.contains { $0.kind == .duplicateValue && $0.path.contains("headers") })
        let tooMany = issues(Dictionary(uniqueKeysWithValues: (0...ProviderVendorSchema.maxHeaders).map {
            ("X-Test-\($0)", "x")
        }))
        XCTAssertTrue(tooMany.contains { $0.kind == .outOfRange && $0.path.hasSuffix("headers") })

        let upstreamReservedNames: Set<String> = [
            "authorization", "proxy-authorization", "x-api-key", "api-key", "x-goog-api-key",
            "cookie", "set-cookie", "host", "content-type", "content-length", "connection",
            "transfer-encoding", "te", "trailer", "upgrade", "keep-alive", "chatgpt-account-id",
            "x-opencode-session",
        ]
        XCTAssertEqual(ProviderVendorSchema.reservedHeaderNames, upstreamReservedNames)
        let reserved = issues(Dictionary(uniqueKeysWithValues: upstreamReservedNames.map { ($0.uppercased(), "x") }))
        XCTAssertEqual(reserved.filter { $0.kind == .reservedHeaderName }.count, upstreamReservedNames.count, "\(reserved)")

        XCTAssertEqual(issues(["X-Tab": "\tvalue", "X-Latin-1": "café", "X-Empty": ""]), [])
        let limit = String(repeating: "a", count: ProviderVendorSchema.maxHeaderValueBytes)
        let cases: [(String, ProviderImportIssue.Kind?)] = [
            ("bad\r\nvalue", .invalidHeaderValue), ("汉字", .invalidHeaderValue),
            ("café", nil), (limit, nil), (limit + "a", .tooLong),
        ]
        for (value, expected) in cases {
            let result = issues(["X-Test": value])
            let label = "\(value.prefix(10).debugDescription) (\(value.utf8.count) bytes)"
            if let expected {
                XCTAssertTrue(result.contains { $0.kind == expected && $0.path.contains("X-Test") }, "\(label): \(result)")
            } else {
                XCTAssertEqual(result, [], label)
            }
        }

        do {
            let json = """
            {"version":1,"providers":[{"sourceId":"x","input":{
              "name":"n","vendorKey":"custom","type":"openai_compatible","protocol":"openai_compatible",
              "authKind":"api_key","secretValue":"x",
              "headers":[{"name":"X-Test","value":"x"}],
              "models":[{"id":"m","contextWindow":1,"maxTokens":1,"thinkingLevels":[]}]
            }}]}
            """
            let issues = ProviderImportValidation.issues(in: Self.rawJSON(json))
            XCTAssertTrue(issues.contains { $0.kind == .undecodablePayload }, "\(issues)")
        }
    }

    private func checkAC04_5_endpoints() {
        let cases = [("custom", "http://127.0.0.1:11434/v1", false), ("ollama", "http://192.168.1.9:11434/v1", true)]
        for (vendor, baseURL, rejected) in cases {
            let issues = validationIssues {
                $0.vendorKey = vendor
                $0.baseUrl = baseURL
            }
            XCTAssertEqual(issues.contains { $0.kind == .endpointRejected }, rejected, "\(vendor) \(baseURL): \(issues)")
        }
    }

    // MARK: - 回执解析（AC-04.6）

    private func checkAC04_6_parsesSuccessReceipt() {
        let stdout = """
        some unrelated warning line
        PI_HOST_PROVIDERS {"imported":[{"sourceId":"9f2c1a7b4e6d8053","providerId":"prv_1"}],"skipped":[{"sourceId":"aaaabbbbccccdddd","reason":"remote_missing"}],"defaultSet":true}
        """
        guard case let .success(body) = ProviderImportReceiptParser.parse(stdout: stdout, exitCode: 0) else {
            return XCTFail("应解析为成功回执")
        }
        XCTAssertEqual(body.imported, [ProviderImportImported(sourceId: "9f2c1a7b4e6d8053", providerId: "prv_1")])
        XCTAssertEqual(body.skipped, [ProviderImportSkipped(sourceId: "aaaabbbbccccdddd", reason: .remoteMissing)])
        XCTAssertTrue(body.defaultSet)
        XCTAssertEqual(body.outcome(forSourceId: "9f2c1a7b4e6d8053"), .imported(providerId: "prv_1"))
        XCTAssertEqual(body.outcome(forSourceId: "aaaabbbbccccdddd"), .skipped(reason: .remoteMissing))
        XCTAssertEqual(body.outcome(forSourceId: "ffff"), .missing)
    }

    private func checkAC04_6_parsesKnownAndUnknownFailureCodes() {
        let expected: [(String, ProviderImportFailureCode)] = [
            ("INVALID_REQUEST", .invalidRequest),
            ("PAYLOAD_TOO_LARGE", .payloadTooLarge),
            ("ADMIN_UNAVAILABLE", .adminUnavailable),
            ("ADMIN_BUSY", .adminBusy),
            ("TIMEOUT", .timeout),
            ("IMPORT_FAILED", .importFailed),
            ("CONFLICT", .conflict),
            ("SOMETHING_NEW", .unknown("SOMETHING_NEW")),
        ]
        for (raw, code) in expected {
            let receipt = ProviderImportReceiptParser.parse(stdout: "PI_HOST_FAILED {\"code\":\"\(raw)\"}", exitCode: 1)
            guard case let .failure(failure) = receipt else {
                XCTFail("应解析为失败回执：\(raw)")
                continue
            }
            XCTAssertEqual(failure.code, code, raw)
            XCTAssertEqual(failure.rawCode, raw, raw)
            XCTAssertFalse(failure.displayMessage.isEmpty, raw)
            if case .unknown = code {
                XCTAssertTrue(failure.displayMessage.contains(raw), "未知码必须原样展示")
            }
        }
    }

    private func checkAdminUnavailableGuidanceUsesPIAdaptorUnit() {
        let message = ProviderImportFailureCode.adminUnavailable.displayMessage
        XCTAssertTrue(message.contains("PI-adaptor"))
        XCTAssertTrue(message.contains("pi-adaptor.service"))
        XCTAssertFalse(message.contains("pi-host"))
    }

    private func checkAC04_6_explainsEachSkippedReasonWithoutAutoRetry() {
        let cases: [(String, ProviderImportSkipReason, String)] = [
            ("import_incomplete", .importIncomplete, "PI-adaptor 侧状态"),
            ("remote_changed", .remoteChanged, "不会覆盖"),
            ("remote_missing", .remoteMissing, "重新导入"),
        ]
        for (raw, reason, keyword) in cases {
            let stdout = "PI_HOST_PROVIDERS {\"imported\":[],\"skipped\":[{\"sourceId\":\"s\",\"reason\":\"\(raw)\"}],\"defaultSet\":false}"
            guard case let .success(body) = ProviderImportReceiptParser.parse(stdout: stdout) else {
                return XCTFail("应解析为成功回执：\(raw)")
            }
            XCTAssertEqual(body.skipped.first?.reason, reason)
            XCTAssertTrue(body.skipped.first?.reason.clientGuidance.contains(keyword) ?? false)
            XCTAssertFalse(body.skipped.first?.reason.allowsAutomaticRetry ?? true)
        }
        XCTAssertTrue(ProviderImportSkipReason.remoteMissing.canReimport)
        XCTAssertFalse(ProviderImportSkipReason.importIncomplete.canReimport)
        XCTAssertFalse(ProviderImportSkipReason.remoteChanged.canReimport)
    }

    private func checkAC04_6_preservesUnknownSkippedReason() {
        let stdout = "PI_HOST_PROVIDERS {\"imported\":[],\"skipped\":[{\"sourceId\":\"s\",\"reason\":\"brand_new\"}],\"defaultSet\":false}"
        guard case let .success(body) = ProviderImportReceiptParser.parse(stdout: stdout) else {
            return XCTFail("应解析为成功回执")
        }
        XCTAssertEqual(body.skipped.first?.reason, .unknown("brand_new"))
    }

    private func checkAC04_6_reportsUnparseableOutput() {
        guard case let .unparseable(reason) = ProviderImportReceiptParser.parse(stdout: "boom\nnothing here", exitCode: 1) else {
            return XCTFail("无标记输出不应被当作成功")
        }
        XCTAssertTrue(reason.contains("PI_HOST_PROVIDERS"))

        guard case .unparseable = ProviderImportReceiptParser.parse(stdout: "PI_HOST_PROVIDERS not-json") else {
            return XCTFail("坏 JSON 不应被当作成功")
        }
        guard case .unparseable = ProviderImportReceiptParser.parse(stdout: "PI_HOST_FAILED {\"code\":") else {
            return XCTFail("坏 JSON 不应被当作失败码")
        }
    }

    // MARK: - 回执兼容性（fix 7 / 8）

    private func checkFix7_nonZeroExitCodeWithOnlySuccessMarkerIsNotSuccess() {
        let stdout = "PI_HOST_PROVIDERS {\"imported\":[{\"sourceId\":\"s1\",\"providerId\":\"prv_1\"}],\"skipped\":[],\"defaultSet\":true}"
        guard case let .unparseable(reason) = ProviderImportReceiptParser.parse(stdout: stdout, exitCode: 1) else {
            return XCTFail("非零退出码 + 只有成功行不得判成功")
        }
        XCTAssertTrue(reason.contains("1"), "原因里要带上退出码：\(reason)")
        XCTAssertTrue(reason.contains("PI_HOST_PROVIDERS"))

        // 退出码 0 时仍是成功回执。
        guard case .success = ProviderImportReceiptParser.parse(stdout: stdout, exitCode: 0) else {
            return XCTFail("退出码 0 时应解析为成功")
        }
    }

    private func checkFix8_successReceiptToleratesMissingOptionalFields() {
        let stdout = "PI_HOST_PROVIDERS {\"imported\":[{\"sourceId\":\"s1\",\"providerId\":\"prv_1\"}]}"
        guard case let .success(body) = ProviderImportReceiptParser.parse(stdout: stdout, exitCode: 0) else {
            return XCTFail("缺 skipped / defaultSet 不应把成功回执判成 unparseable")
        }
        XCTAssertEqual(body.skipped, [])
        XCTAssertFalse(body.defaultSet)
        XCTAssertEqual(body.outcome(forSourceId: "s1"), .imported(providerId: "prv_1"))

        // 主体里没有任何已知字段时不是「零条目的成功」：PI-adaptor 若只打标记而主体不合契约，
        // 客户端必须按回执异常处理，不能让调用方以为导入成功。
        guard case let .unparseable(reason) = ProviderImportReceiptParser.parse(stdout: "PI_HOST_PROVIDERS {}", exitCode: 0) else {
            return XCTFail("空主体必须按回执异常处理，而不是零条目的成功")
        }
        XCTAssertTrue(reason.contains("已知字段"), "失败原因要能说清是主体不合契约：\(reason)")
    }

    // MARK: - 工具

    static func validInput(headers: [String: String]? = nil) -> ProviderCreateInput {
        ProviderCreateInput(
            name: "Custom",
            vendorKey: "custom",
            type: "openai_compatible",
            protocol: "openai_compatible",
            authKind: "api_key_and_base_url",
            baseUrl: "https://models.example/v1",
            models: [
                ProviderModelSpec(
                    id: "model/a",
                    contextWindow: 120_000,
                    maxTokens: 8_000,
                    thinkingLevels: ["off", "high"],
                    defaultThinkingLevel: "high"
                )
            ],
            secretValue: "{{API_KEY}}",
            temperature: 0,
            headers: headers
        )
    }

    static func jsonValue(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    static func rawJSON(_ text: String) -> JSONValue {
        (try? jsonValue(text)) ?? .null
    }
}
