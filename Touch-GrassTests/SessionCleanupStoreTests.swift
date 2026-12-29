import XCTest
@testable import Touch_Grass

@MainActor
final class SessionCleanupStoreTests: XCTestCase {
    private let suite = "SessionCleanupStoreTests"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() throws -> SessionCleanupStore {
        SessionCleanupStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testFinishedGameIsDueAfterFiveMinutesEvenAfterRelaunch() throws {
        try makeStore().markFinished("a", now: now)

        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.due(now: now.addingTimeInterval(299)), [])
        XCTAssertEqual(relaunched.due(now: now.addingTimeInterval(300)), ["a"])
    }

    func testAbandonedLobbyIsDueAfterADay() throws {
        let store = try makeStore()
        store.markOpen("a", now: now)
        XCTAssertEqual(store.due(now: now.addingTimeInterval(23 * 3600)), [])
        XCTAssertEqual(store.due(now: now.addingTimeInterval(24 * 3600)), ["a"])
    }

    func testPlayAgainCancelsTheFiveMinuteDeadline() throws {
        let store = try makeStore()
        store.markFinished("a", now: now)
        store.markOpen("a", now: now.addingTimeInterval(60))
        XCTAssertEqual(store.due(now: now.addingTimeInterval(3600)), [])
    }

    func testRemovedGameIsNoLongerDue() throws {
        let store = try makeStore()
        store.markFinished("a", now: now)
        store.markFinished("b", now: now)
        store.remove("a")
        XCTAssertEqual(store.due(now: now.addingTimeInterval(3600)), ["b"])
    }
}
