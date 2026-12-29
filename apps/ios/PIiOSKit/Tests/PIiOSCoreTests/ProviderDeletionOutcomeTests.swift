import Foundation
import XCTest
@testable import PIiOSCore

final class ProviderDeletionOutcomeTests: XCTestCase {
    private let providerID = "6f1c2a3e-4b5d-4c7e-8f90-a1b2c3d4e5f6"
    private let targetProviderID = "0a1b2c3d-4e5f-4a6b-8c9d-0e1f2a3b4c5d"

    private func summary(
        effect: ProviderRemoveEffect,
        defaultMoved: ProviderDefaultMove? = nil,
        remainingEligible: Int = 1
    ) -> ProviderRemoveSummary {
        ProviderRemoveSummary(
            providerId: providerID,
            effect: effect,
            secretCleared: true,
            defaultMoved: defaultMoved,
            remaining: remainingEligible,
            remainingEligible: remainingEligible
        )
    }

    // MARK: - 回执 → 统一结果

    func testProviderRemovalAndReceiptsControlTransferAndCleanup() {
        checkDeletionReceiptsClearLocalStateOnlyForCompletedOutcomes()
        checkCompletionMessagesDistinguishLegacyCleanupAbsenceAndDefaultMove()
        checkFailureMessagesExplainBlockedDeletionAndIncompleteRecovery()
        ProviderRemoveChecks().checkCanonicalRemovalAndReceiptRequireConsistentDeletionAndTransfer()
    }

    private func checkDeletionReceiptsClearLocalStateOnlyForCompletedOutcomes() {
        let moved = ProviderDefaultMove.moved(providerId: targetProviderID, modelId: "model/a")
        let deleted = summary(effect: .deleted, defaultMoved: moved)
        let cases: [(ProviderRemoveReceipt, ProviderDeletionOutcome, Bool)] = [
            (.success(deleted), .success(summary: deleted), true),
            (.failure(.notFound), .alreadyAbsent, true),
            (.failure(.removeFailed), .failure(.removeFailed), false),
            (.unparseable(reason: "no marker"), .unparseable(reason: "no marker"), false),
            (.defaultTransferOrderUnknown(removedProviderId: providerID, secretCleared: true),
             .defaultTransferOrderUnknown(removedProviderId: providerID, secretCleared: true), true),
        ]
        for (receipt, expected, completed) in cases {
            let outcome = ProviderDeletionOutcome(receipt: receipt)
            XCTAssertEqual(outcome, expected, "\(receipt)")
            assertCleanup(outcome, completed: completed)
            if case .success(let parsed) = outcome { XCTAssertEqual(parsed?.defaultMoved, moved) }
            if case .defaultTransferOrderUnknown = expected { XCTAssertTrue(outcome.needsAttention) }
            if expected == .alreadyAbsent { XCTAssertFalse(outcome.needsAttention) }
        }
        for reason in [ProviderDeletionBlockReason.offline, .hostChanged] {
            assertCleanup(.blocked(reason), completed: false)
        }
    }

    private func assertCleanup(_ outcome: ProviderDeletionOutcome, completed: Bool) {
        XCTAssertEqual(outcome.isCompleted, completed, "\(outcome)")
        XCTAssertEqual(outcome.removesLocalRecord, completed, "\(outcome)")
        XCTAssertEqual(outcome.clearsLocalKey, completed, "\(outcome)")
        XCTAssertEqual(outcome.keepsRecoveryContext, !completed, "\(outcome)")
    }

    // MARK: - 用户语言

    private func checkCompletionMessagesDistinguishLegacyCleanupAbsenceAndDefaultMove() {
        let outcome = ProviderDeletionOutcome(receipt: .success(
            summary(
                effect: .deleted,
                defaultMoved: .moved(providerId: targetProviderID, modelId: "model/a")
            )
        ))
        let stages = ProviderDeletionStages(
            v2Removed: true,
            localRecordRemoved: true,
            localKeyCleared: true
        )
        let presentation = ProviderDeletionPresenter.present(
            outcome: outcome,
            stages: stages,
            providerName: "DeepSeek"
        )
        XCTAssertEqual(presentation.tone, .success)
        XCTAssertEqual(presentation.headline, "已删除模型服务「DeepSeek」")
        XCTAssertTrue(presentation.message.contains("服务器已删除记录与密钥"))
        XCTAssertTrue(presentation.message.contains("默认模型已转给"))
        XCTAssertTrue(presentation.message.contains("本机记录已清理"))
        XCTAssertTrue(presentation.message.contains("本机密钥已清除"))

        let legacy = ProviderDeletionPresenter.present(outcome: .success(summary: nil), stages: stages, providerName: "DeepSeek")
        XCTAssertEqual(legacy.tone, .success)
        XCTAssertTrue(legacy.message.contains("已从 PI-adaptor 删除"))
        XCTAssertFalse(legacy.message.contains("旧版服务"))

        do {
            let presentation = ProviderDeletionPresenter.present(
                outcome: .alreadyAbsent,
                stages: ProviderDeletionStages(v2AlreadyAbsent: true, localRecordRemoved: true, localKeyCleared: true),
                providerName: "DeepSeek"
            )
            XCTAssertEqual(presentation.tone, .success)
            XCTAssertTrue(presentation.message.contains("服务器上已不存在该记录"))
            XCTAssertTrue(presentation.message.contains("原本已没有这条记录"))
        }

        for (secretCleared, message) in [(true, "默认模型因创建时间不可比未转移"), (false, "密钥未清除")] {
            let presentation = ProviderDeletionPresenter.present(
                outcome: .defaultTransferOrderUnknown(removedProviderId: providerID, secretCleared: secretCleared),
                stages: ProviderDeletionStages(v2Removed: true),
                providerName: "DeepSeek"
            )
            XCTAssertEqual(presentation.tone, .needsAttention, message)
            XCTAssertEqual(presentation.headline, "已删除模型服务「DeepSeek」", message)
            XCTAssertTrue(presentation.message.contains(message), "\(presentation.message)")
        }

        XCTAssertEqual(
            ProviderDeletionPresenter.summaryText(
                summary(effect: .absent)
            ),
            "服务器上已不存在该记录；本机残留记录已清理，本次没有再次执行删除。"
        )
        let noRemaining = ProviderDeletionPresenter.summaryText(
            summary(effect: .deleted, defaultMoved: .notMoved(reason: "no_remaining"), remainingEligible: 0)
        )
        XCTAssertTrue(noRemaining.contains("已无剩余模型服务"))
        XCTAssertTrue(noRemaining.contains("当前已无可用模型服务"))
    }

    private func checkFailureMessagesExplainBlockedDeletionAndIncompleteRecovery() {
        let cases: [(ProviderDeletionOutcome, String)] = [
            (.failure(.removeFailed), ProviderRemoveFailureCode.removeFailed.displayMessage),
            (.unparseable(reason: "PI_HOST_REMOVED 的 JSON 无法解析"), "服务器回执无法解析"),
        ]
        for (outcome, reason) in cases {
            let presentation = ProviderDeletionPresenter.present(outcome: outcome, stages: .init(), providerName: "DeepSeek")
            XCTAssertEqual(presentation.tone, .failure, reason)
            XCTAssertNil(presentation.headline, reason)
            XCTAssertTrue(presentation.message.contains(reason), presentation.message)
            XCTAssertTrue(presentation.message.contains("本机记录与密钥未改动"), reason)
        }

        let offline = ProviderDeletionPresenter.present(
            outcome: .blocked(.offline),
            stages: ProviderDeletionStages(),
            providerName: "DeepSeek"
        )
        XCTAssertEqual(offline.tone, .failure)
        XCTAssertTrue(offline.message.contains("服务器离线"))

        let switched = ProviderDeletionPresenter.present(
            outcome: .blocked(.hostChanged),
            stages: ProviderDeletionStages(),
            providerName: "DeepSeek"
        )
        XCTAssertEqual(switched.tone, .failure)
        XCTAssertTrue(switched.message.contains("已切换"))
        XCTAssertNotEqual(offline.message, switched.message)

        let presentation = ProviderDeletionPresenter.present(
            outcome: .success(summary: summary(effect: .deleted)),
            stages: ProviderDeletionStages(
                v2Removed: true,
                localRecordRemoved: true,
                localKeyCleared: false
            ),
            providerName: "DeepSeek"
        )
        XCTAssertTrue(presentation.message.contains("本机密钥未能清除"))
    }
}
