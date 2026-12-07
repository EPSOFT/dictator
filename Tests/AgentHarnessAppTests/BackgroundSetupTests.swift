import XCTest
import HarnessCore
@testable import AgentHarnessApp

final class BackgroundSetupTests: XCTestCase {
    func testABlockedOrFailedBackgroundSetupTriesAgainLaterButNotForever() {
        let now = Date()
        XCTAssertFalse(HarnessController.backgroundRetryDue(blocked: false, failed: false, since: nil, retries: 0, now: now), "nothing to retry")
        XCTAssertFalse(HarnessController.backgroundRetryDue(blocked: true, failed: false, since: now.addingTimeInterval(-60), retries: 0, now: now), "a blocked network waits 5 minutes")
        XCTAssertTrue(HarnessController.backgroundRetryDue(blocked: true, failed: false, since: now.addingTimeInterval(-301), retries: 0, now: now))
        XCTAssertFalse(HarnessController.backgroundRetryDue(blocked: false, failed: true, since: now.addingTimeInterval(-301), retries: 0, now: now), "a failed setup waits 10 minutes")
        XCTAssertTrue(HarnessController.backgroundRetryDue(blocked: false, failed: true, since: now.addingTimeInterval(-601), retries: 2, now: now))
        XCTAssertFalse(HarnessController.backgroundRetryDue(blocked: false, failed: true, since: now.addingTimeInterval(-6000), retries: HarnessController.backgroundRetryLimit, now: now), "a failure that keeps coming back waits for the user")
    }

    func testNothingStartsTheAgentWhileItsDiskIsBeingMoved() {
        XCTAssertTrue(HarnessController.mayStart(hasModelKey: true, isProvisioned: true, isRunning: false, movingStorage: false, phase: .stopped))
        XCTAssertFalse(HarnessController.mayStart(hasModelKey: true, isProvisioned: true, isRunning: false, movingStorage: true, phase: .stopped), "a boot retry or a restart landing after the move's stop would boot from the disk being copied")
        XCTAssertFalse(HarnessController.mayStart(hasModelKey: true, isProvisioned: true, isRunning: true, movingStorage: false, phase: .ready))
        XCTAssertTrue(HarnessController.restartsWhenAsked(phase: .ready, movingStorage: false))
        XCTAssertFalse(HarnessController.restartsWhenAsked(phase: .ready, movingStorage: true), "a restart asked for while the move stops the agent would start it right after the stop; the move starts it again itself")
        XCTAssertFalse(HarnessController.restartsWhenAsked(phase: .installingPlugin, movingStorage: false))
    }

    func testTryAgainAfterAFailedStartStartsTheAgentInsteadOfRebuildingIt() {
        XCTAssertTrue(HarnessController.retryStartsTheAgent(isProvisioned: true, imageVersion: GuestScripts.imageVersion, failedAtStart: true), "a VM that set up fine is started, not built again from scratch")
        XCTAssertFalse(HarnessController.retryStartsTheAgent(isProvisioned: false, imageVersion: 0, failedAtStart: true))
        XCTAssertFalse(HarnessController.retryStartsTheAgent(isProvisioned: true, imageVersion: GuestScripts.imageVersion - 1, failedAtStart: true), "an outdated image is set up again")
        XCTAssertFalse(HarnessController.retryStartsTheAgent(isProvisioned: true, imageVersion: GuestScripts.imageVersion, failedAtStart: false), "a rebuild that failed left raw Debian in place of the agent's disk, while the old snapshot still says set up: it is built again")
    }

    func testOnlyTheUpdateItselfStartsTheAgentWhileItMakesItsRestorePoint() {
        XCTAssertTrue(HarnessController.holdsVM(movingStorage: false, updateStep: .restorePoint, startingForUpdate: false), "an idle restart or a boot retry would boot the disk being copied into the restore point")
        XCTAssertFalse(HarnessController.holdsVM(movingStorage: false, updateStep: .restorePoint, startingForUpdate: true), "the update starts the agent again itself")
        XCTAssertFalse(HarnessController.holdsVM(movingStorage: false, updateStep: .updating, startingForUpdate: false))
        XCTAssertFalse(HarnessController.holdsVM(movingStorage: false, updateStep: nil, startingForUpdate: false))
        XCTAssertTrue(HarnessController.holdsVM(movingStorage: true, updateStep: nil, startingForUpdate: false))
    }

    func testAStoppedAgentWithAnIntegrityBlockGetsAPlainStart() {
        XCTAssertEqual(HarnessController.blockedAgentActions(blocked: true, running: false, updating: false), [], "a stopped VM, such as one just rebuilt, is started normally: the guardian on its disk still keeps a blocked gateway off, and Start Anyway needs the VM running")
        XCTAssertEqual(HarnessController.blockedAgentActions(blocked: true, running: true, updating: true), [])
        XCTAssertEqual(HarnessController.blockedAgentActions(blocked: false, running: true, updating: false), [])
    }

    func testABlockedAgentIsOfferedStartAnywayAndRebuildButNeverRepair() {
        XCTAssertEqual(HarnessController.blockedAgentActions(blocked: true, running: true, updating: false), [.startAnyway, .rebuild], "recovery goes through a disk the host builds from a clean image, not through the guest the integrity check blocked")
        XCTAssertTrue(HarnessController.offersRestart(blocked: false, phase: .failed, provisioned: true, hasModelKey: true))
        XCTAssertFalse(HarnessController.offersRestart(blocked: true, phase: .failed, provisioned: true, hasModelKey: true), "a blocked VM recovers through Rebuild VM, never by repairing the guest the integrity check blocked")
        XCTAssertFalse(HarnessController.offersRestart(blocked: false, phase: .ready, provisioned: true, hasModelKey: true))
    }
}
