import Foundation
import Observation
import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

@MainActor
final class InteractionSmoothnessTests: XCTestCase {
    func testComposerAvailabilityTracksTurnControlsAndNavigation() async {
        checkKeystrokesDoNotRepublishTheConversation()
        checkComposerOperationDoesNotBlockInterruptAndSwitchInvalidatesTarget()
        checkOpeningFeedbackIsSynchronousAndBlocksOldSessionWrites()
        await checkFailedOpenRetainsDestinationAndStopsSpinner()
        checkCancelOnlyCancelsTheMatchingOpeningTarget()
        await checkSendAvailabilityTracksBindingFreshnessAndSessionChanges()
    }

    private func checkKeystrokesDoNotRepublishTheConversation() {
        let session = SessionController()
        let observed = ObservationCounter()
        withObservationTracking {
            _ = session.view
            _ = session.timeline
        } onChange: {
            observed.increment()
        }
        session.draftText = "继续"
        session.draftText += "提交"
        XCTAssertEqual(session.trimmedDraft, "继续提交")
        XCTAssertEqual(observed.count, 0)
    }

    private func checkComposerOperationDoesNotBlockInterruptAndSwitchInvalidatesTarget() {
        let session = availableSession()
        session.runningTurnId = "running"
        let token = session.beginBusy()
        XCTAssertTrue(session.isBusy)
        XCTAssertTrue(session.canInterrupt)
        session.prepareToOpen(sessionId: "another")
        XCTAssertFalse(session.canInterrupt)
        session.endBusy(token)
    }

    private func checkOpeningFeedbackIsSynchronousAndBlocksOldSessionWrites() {
        let session = availableSession()
        session.draftText = "Keep this draft"
        XCTAssertTrue(session.canSend)

        session.prepareToOpen(sessionId: "S2")
        XCTAssertEqual(session.openingSessionID, "S2")
        XCTAssertTrue(session.isAttaching)
        XCTAssertFalse(session.sendAdmission.isAllowed)
        XCTAssertFalse(session.canInterrupt)
        XCTAssertFalse(session.hasRecentModelAvailability())
        XCTAssertEqual(session.draftText, "Keep this draft")
    }

    private func checkFailedOpenRetainsDestinationAndStopsSpinner() async {
        let session = SessionController()
        await session.attach(sessionId: "S2")
        XCTAssertEqual(session.openingSessionID, "S2")
        XCTAssertFalse(session.isAttaching)
        XCTAssertNotNil(session.lastError)
        session.detach()
        XCTAssertNil(session.openingSessionID)
        XCTAssertFalse(session.isAttaching)
    }

    private func checkCancelOnlyCancelsTheMatchingOpeningTarget() {
        let session = SessionController()
        session.prepareToOpen(sessionId: "S1")
        session.prepareToOpen(sessionId: "S2")
        session.cancelPendingAttach(for: "S1")
        XCTAssertEqual(session.openingSessionID, "S2")
        XCTAssertTrue(session.isAttaching)
        session.cancelPendingAttach(for: "S2")
        XCTAssertNil(session.openingSessionID)
        XCTAssertFalse(session.isAttaching)
    }

    private func checkSendAvailabilityTracksBindingFreshnessAndSessionChanges() async {
        await checkSwitchingCancelsFrozenSendAndPreservesDraft()
        checkReselectingCurrentBindingKeepsSendEnabled()

        let session = availableSession()
        XCTAssertTrue(session.hasRecentModelAvailability())
        XCTAssertFalse(session.hasRecentModelAvailability(now: Date().addingTimeInterval(31)))
        XCTAssertFalse(session.hasRecentModelAvailability(now: Date().addingTimeInterval(-1)))

        session.markModelAvailabilityChecking()
        XCTAssertFalse(session.hasRecentModelAvailability())
        session.applyModelAvailability(availableStatus())
        session.markModelUnavailable("removed")
        XCTAssertFalse(session.hasRecentModelAvailability())

        session.applyModelAvailability(availableStatus())
        session.setOnline(false)
        XCTAssertFalse(session.hasRecentModelAvailability())
        session.bind(client: nil, online: false)
        XCTAssertFalse(session.hasRecentModelAvailability())

        do {
            let session = SessionController()
            session.selectedModelId = "e\u{0301}"
            session.modelAvailability = .available
            session.modelAvailabilityCheck = (Date(), session.selectedBindingKey, session.bindGeneration, session.sessionSelectionGeneration)
            XCTAssertTrue(session.hasRecentModelAvailability())
            session.selectedModelId = "\u{00e9}"
            XCTAssertFalse(session.hasRecentModelAvailability())
        }
    }

    private func checkReselectingCurrentBindingKeepsSendEnabled() {
        let session = availableSession()
        session.draftText = "Keep this instruction"

        session.applyConfiguredBinding(providerId: "provider", modelId: "model", thinkingLevel: nil)
        XCTAssertTrue(session.canSend)
        XCTAssertTrue(session.hasRecentModelAvailability())

        session.applyConfiguredBinding(providerId: "provider", modelId: "other", thinkingLevel: nil)
        XCTAssertEqual(session.modelAvailability, .checking)
        XCTAssertFalse(session.canSend)
        XCTAssertEqual(session.draftText, "Keep this instruction")
    }

    private func checkSwitchingCancelsFrozenSendAndPreservesDraft() async {
        let session = SessionController()
        var snapshot = RACPSessionView.empty
        snapshot.sessionId = "S1"
        session.configureUITestSnapshots(["S1": snapshot])
        await session.attach(sessionId: "S1")
        session.draftText = "Keep this instruction"
        let intent = session.makeSendIntent()
        XCTAssertNotNil(intent)
        session.prepareToOpen(sessionId: "S2")
        await session.send(expected: intent)
        XCTAssertEqual(session.draftText, "Keep this instruction")
        XCTAssertTrue(session.notice?.contains("本次发送已取消") == true)
    }

    private func availableSession() -> SessionController {
        let session = SessionController()
        session.bind(client: nil, online: true)
        session.applyModelAvailability(availableStatus())
        return session
    }

    private func availableStatus() -> ProviderBindingStatus {
        ProviderBindingStatus(
            sessionId: "S1", pinnedProviderId: "provider", pinnedModelId: "model",
            pinnedThinkingLevel: nil, effectiveProviderId: "provider", effectiveModelId: "model",
            available: true, unavailableReason: nil, unknownInputs: [], observedAt: "fixture"
        )
    }
}

private final class ObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
