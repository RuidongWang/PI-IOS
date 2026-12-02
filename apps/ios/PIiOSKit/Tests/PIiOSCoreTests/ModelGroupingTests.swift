import XCTest

@testable import PIiOSCore

/// 契约 §4.8（4.8.1 ~ 4.8.5）；spec AC-05.4 / AC-05.5 / AC-05.6。
final class ModelGroupingTests: XCTestCase {
    // MARK: - 4.8.1 分组规则（AC-05.4）

    func testAC05_4_groupsByProviderAndOrdersGroupsAndModels() throws {
        let groups = groupModelsByProvider(Fixture.providers)
        XCTAssertEqual(
            groups.map(\.providerId),
            ["prv_alpha_111111", "prv_dupname_444444", "prv_beta_222222", nil] as [String?],
            "空组应省略，含默认模型的组置顶，未确认组最后"
        )
        XCTAssertEqual(
            groups.map(\.name),
            ["Alpha · 111111", "Alpha · 444444", "Beta", unconfirmedProviderGroupName],
            "其余按名称升序，同名组以各自 provider ID 末六位区分"
        )
        XCTAssertTrue(try XCTUnwrap(groups.first).isDefaultGroup)
        XCTAssertFalse(try XCTUnwrap(groups.dropFirst().first).isDefaultGroup)
        XCTAssertTrue(try XCTUnwrap(groups.last).isUnconfirmed)
        let alpha = groups.first { $0.providerId == "prv_alpha_111111" }
        XCTAssertEqual(alpha?.models.map(\.modelId), ["gpt-4o", "gpt-4o-mini"], "组内顺序 == 导入时 models[] 声明顺序")
        let beta = groups.first { $0.providerId == "prv_beta_222222" }
        XCTAssertEqual(beta?.models.map(\.modelId), ["gpt-4o", "claude-3-5"], "不按字母或能力重排")
    }

    func testAC05_4_emptyInputProducesNoGroups() {
        XCTAssertEqual(groupModelsByProvider([]), [])
        XCTAssertEqual(groupModelsByProvider([ProviderRecord(providerId: "p", name: "P", models: [])]), [])
    }

    // MARK: - 4.8.3 去重（AC-05.5）

    func testAC05_5_deduplicatesWithinProviderAndPreservesOtherProviders() throws {
        let result = groupModelsByProviderDetailed(Fixture.providers)
        let alpha = result.groups.first { $0.providerId == "prv_alpha_111111" }
        XCTAssertEqual(alpha?.models.count, 2)
        XCTAssertEqual(alpha?.models.first?.modelId, "gpt-4o")
        XCTAssertTrue(alpha?.models.first === Fixture.firstAlphaModel, "保留首次出现的那条（原对象）")

        XCTAssertEqual(result.diagnostics.count, 1)
        let diagnostic = result.diagnostics.first
        XCTAssertEqual(diagnostic?.kind, .duplicateModel)
        XCTAssertEqual(diagnostic?.kind.rawValue, "duplicate-model")
        XCTAssertEqual(diagnostic?.providerId, "prv_alpha_111111")
        XCTAssertEqual(diagnostic?.modelId, "gpt-4o")

        let occurrences = result.groups.flatMap(\.models).filter { $0.modelId == "gpt-4o" }
        XCTAssertEqual(occurrences.count, 2, "跨组不去重：同一 modelId 在两个 provider 下都保留")
        XCTAssertEqual(Set(occurrences.compactMap(\.providerId)), Set(["prv_alpha_111111", "prv_beta_222222"]))
        XCTAssertFalse(try XCTUnwrap(occurrences.first) === XCTUnwrap(occurrences.dropFirst().first))
    }

    func testWireModelIDsKeepDistinctUnicodeSpellingsAndOriginalObjects() {
        let decomposed = ModelRecord(providerId: "p", modelId: "e\u{0301}")
        let composed = ModelRecord(providerId: "p", modelId: "\u{00e9}")
        let result = groupModelsByProviderDetailed([
            ProviderRecord(providerId: "p", name: "Office", models: [decomposed]),
            ProviderRecord(providerId: "p", name: "Office", models: [composed, decomposed]),
        ])
        XCTAssertEqual(result.groups.first?.models, [decomposed, composed])
        XCTAssertEqual(result.groups.first?.models.map { Array($0.modelId.utf8) }, [[101, 204, 129], [195, 169]])
        XCTAssertEqual(result.diagnostics.count, 1)
        XCTAssertEqual(result.diagnostics.first.map { Array($0.modelId.utf8) }, [101, 204, 129])
    }

    // MARK: - 4.8.5 四条不变量（AC-05.6）

    func testAC05_6_flattenKeepsEveryOriginalModelExceptTheDuplicate() {
        let groups = groupModelsByProvider(Fixture.providers)
        let expected = [Fixture.firstAlphaModel, Fixture.defaultAlphaModel, Fixture.betaModelSameId,
                        Fixture.betaModel, Fixture.unconfirmedModel, Fixture.dupNameModel]
        let flattened = flatten(groups)
        XCTAssertEqual(flattened.count, expected.count)
        XCTAssertEqual(Set(flattened.map(ObjectIdentifier.init)), Set(expected.map(ObjectIdentifier.init)))
        XCTAssertEqual(Set(groups.flatMap(\.models).map(ObjectIdentifier.init)), Set(expected.map(ObjectIdentifier.init)))
    }

    func testAC05_6_groupingIsStableAndRegroupingIsIdempotent() {
        let groups = groupModelsByProvider(Fixture.providers)
        XCTAssertEqual(groupModelsByProvider(Fixture.providers), groups)
        let regrouped = groupModelsByProvider(
            groups.map { ProviderRecord(providerId: $0.providerId, name: $0.name, models: $0.models) }
        )
        XCTAssertEqual(regrouped, groups)
    }

    // MARK: - 审查返工（fix 1 / 2 / 11 / 12）

    func testFix1_unconfirmedBucketsDoNotDedupeAcrossRecords() {
        let first = ModelRecord(providerId: nil, modelId: "gpt-4o", alias: "first")
        let second = ModelRecord(providerId: nil, modelId: "gpt-4o", alias: "second")
        let confirmed = ModelRecord(providerId: "prv_a_111111", modelId: "gpt-4o")
        let providers = [
            ProviderRecord(providerId: "prv_a_111111", name: "A", models: [confirmed]),
            ProviderRecord(providerId: nil, name: "残留甲", models: [first]),
            ProviderRecord(providerId: nil, name: "残留乙", models: [second]),
        ]

        let result = groupModelsByProviderDetailed(providers)
        let unconfirmed = result.groups.filter(\.isUnconfirmed)

        XCTAssertEqual(unconfirmed.count, 2, "未确认记录必须各自成桶：\(Fixture.signature(result.groups))")
        XCTAssertEqual(unconfirmed.map { $0.models.map(\.modelId) }, [["gpt-4o"], ["gpt-4o"]])
        XCTAssertTrue(unconfirmed.allSatisfy { $0.name.hasPrefix(unconfirmedProviderGroupName) })
        XCTAssertEqual(
            Set(unconfirmed.map(\.name)).count,
            2,
            "多条残留的组标题必须可区分，否则面板上是两个同名组：\(unconfirmed.map(\.name))"
        )
        XCTAssertEqual(result.diagnostics, [], "跨「未确认」记录不得判 duplicate-model")
        XCTAssertTrue(unconfirmed[0].models.first === first)
        XCTAssertTrue(unconfirmed[1].models.first === second)
        // 未确认桶仍固定排在最后。
        XCTAssertEqual(result.groups.map(\.isUnconfirmed), [false, true, true])
    }

    func testFix2_disambiguationIsIdempotentWhenLiteralNameCollidesWithSuffix() {
        let providers = [
            ProviderRecord(
                providerId: "prv_x_aaa111",
                name: "X",
                models: [ModelRecord(providerId: "prv_x_aaa111", modelId: "m1")]
            ),
            ProviderRecord(
                providerId: "prv_y_bbb222",
                name: "X",
                models: [ModelRecord(providerId: "prv_y_bbb222", modelId: "m2")]
            ),
            // 名称字面量正好是「X · aaa111」：只做一轮消歧会产出两个同名标题。
            ProviderRecord(
                providerId: "prv_z_ccc333",
                name: "X · aaa111",
                models: [ModelRecord(providerId: "prv_z_ccc333", modelId: "m3")]
            ),
        ]

        let groups = groupModelsByProvider(providers)
        let regrouped = groupModelsByProvider(
            groups.map { ProviderRecord(providerId: $0.providerId, name: $0.name, models: $0.models) }
        )

        XCTAssertEqual(Fixture.signature(regrouped), Fixture.signature(groups), "同名消歧必须对最终标题集合取不动点")
        XCTAssertEqual(Set(groups.map(\.name)).count, 3, "三个 provider 的标题应互不相同：\(groups.map(\.name))")
    }

    func testEqualProviderIDSuffixesStillGiveUniqueStableTitles() {
        let ids = ["11111111-1111-4111-8111-111111123456", "22222222-2222-4222-8222-222222123456", "literal"]
        let providers = zip(ids, ["Office", "Office", "Office · 123456"]).map { id, name in
            ProviderRecord(providerId: id, name: name, models: [ModelRecord(providerId: id, modelId: "m")])
        }
        let groups = groupModelsByProvider(providers)
        XCTAssertEqual(Set(groups.map(\.name)).count, ids.count)
        XCTAssertEqual(groups.first(where: { $0.providerId == "literal" })?.name, "Office · 123456")
        XCTAssertEqual(groupModelsByProvider(groups.map {
            ProviderRecord(providerId: $0.providerId, name: $0.name, models: $0.models)
        }), groups)
    }

    func testFix11_unconfirmedRecordNameDoesNotInflateProviderNameCounts() {
        let providers = [
            ProviderRecord(
                providerId: "prv_real_555555",
                name: "Shared",
                models: [ModelRecord(providerId: "prv_real_555555", modelId: "m1")]
            ),
            // 未确认记录的名称撞上正常 provider 的名称：不该让正常 provider 被加后缀。
            ProviderRecord(providerId: nil, name: "Shared", models: [ModelRecord(providerId: nil, modelId: "m2")]),
        ]

        let groups = groupModelsByProvider(providers)
        let confirmed = groups.first { $0.providerId == "prv_real_555555" }

        XCTAssertEqual(confirmed?.name, "Shared", "同名计数只统计会渲染成 provider 名的组")
        XCTAssertTrue(groups.contains { $0.isUnconfirmed && $0.name == unconfirmedProviderGroupName })
    }

    func testFix12_emptyProviderNameFallsBackToStableTitle() {
        let single = groupModelsByProvider([
            ProviderRecord(
                providerId: "prv_nan_666666",
                name: "",
                models: [ModelRecord(providerId: "prv_nan_666666", modelId: "m1")]
            )
        ])
        XCTAssertEqual(single.map(\.name), [unnamedProviderGroupName], "空名称不能渲染成空标题")

        let pair = groupModelsByProvider([
            ProviderRecord(
                providerId: "prv_nan_666666",
                name: "",
                models: [ModelRecord(providerId: "prv_nan_666666", modelId: "m1")]
            ),
            ProviderRecord(
                providerId: "prv_nan_777777",
                name: "   ",
                models: [ModelRecord(providerId: "prv_nan_777777", modelId: "m2")]
            ),
        ])
        XCTAssertEqual(
            Set(pair.map(\.name)).count, 2,
            "回退标题也要按 providerId 消歧：\(pair.map(\.name))"
        )
        XCTAssertTrue(pair.allSatisfy { $0.name.hasPrefix(unnamedProviderGroupName) })
    }

    // MARK: - fixture

    private enum Fixture {
        static let firstAlphaModel = ModelRecord(
            providerId: "prv_alpha_111111",
            modelId: "gpt-4o",
            alias: "GPT-4o",
            contextWindow: 128_000,
            maxTokens: 4_096,
            thinkingLevels: ["off", "low"]
        )
        static let defaultAlphaModel = ModelRecord(
            providerId: "prv_alpha_111111",
            modelId: "gpt-4o-mini",
            contextWindow: 128_000,
            maxTokens: 16_384,
            thinkingLevels: ["off", "medium"],
            isDefault: true
        )
        /// 同 provider 内重复 modelId（应被去重并上报诊断）。
        static let duplicateAlphaModel = ModelRecord(
            providerId: "prv_alpha_111111",
            modelId: "gpt-4o",
            contextWindow: 64_000,
            maxTokens: 2_048
        )
        /// 跨 provider 同名 modelId（必须保留）。
        static let betaModelSameId = ModelRecord(
            providerId: "prv_beta_222222",
            modelId: "gpt-4o",
            contextWindow: 32_000,
            maxTokens: 1_024
        )
        static let betaModel = ModelRecord(
            providerId: "prv_beta_222222",
            modelId: "claude-3-5",
            contextWindow: 200_000,
            maxTokens: 8_192
        )
        /// 无 providerId 的残留记录（归「未确认」组）。
        static let unconfirmedModel = ModelRecord(providerId: nil, modelId: "ghost-model")

        static let providers: [ProviderRecord] = [
            ProviderRecord(providerId: "prv_beta_222222", name: "Beta", models: [betaModelSameId, betaModel]),
            ProviderRecord(providerId: nil, name: "Residue", models: [unconfirmedModel]),
            ProviderRecord(
                providerId: "prv_alpha_111111",
                name: "Alpha",
                models: [firstAlphaModel, duplicateAlphaModel, defaultAlphaModel]
            ),
            ProviderRecord(providerId: "prv_empty_333333", name: "Empty", models: []),
            ProviderRecord(providerId: "prv_dupname_444444", name: "Alpha", models: [dupNameModel]),
        ]

        static let dupNameModel = ModelRecord(providerId: "prv_dupname_444444", modelId: "dup-name-model")

        static func signature(_ groups: [ProviderModelGroup]) -> [String] {
            groups.map { group in
                let id = group.providerId ?? "nil"
                return "\(id)|\(group.name)|\(group.isDefaultGroup)|\(group.models.map(\.modelId).joined(separator: ","))"
            }
        }
    }
}
