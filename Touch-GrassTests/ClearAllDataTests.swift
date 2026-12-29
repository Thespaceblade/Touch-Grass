import XCTest
@testable import Touch_Grass

@MainActor
final class ClearAllDataTests: XCTestCase {
    func testClearAllDataRemovesNameAndEveryStatistic() {
        let profile = ProfileService.shared
        profile.saveProfile(name: "Robin")
        profile.debugRecordSyntheticGameOutcome(gameType: .manhunt, won: true)
        XCTAssertGreaterThan(profile.gamesManhunt, 0)

        let cleared = SettingsManager.shared.clearAllData()

        XCTAssertTrue(cleared.contains("Profile Name"))
        XCTAssertTrue(cleared.contains("Game Statistics"))
        XCTAssertEqual(profile.displayName, "")
        XCTAssertNil(UserDefaults.standard.string(forKey: "userProfileName"))
        XCTAssertEqual(profile.totalGamesPlayed, 0)
        XCTAssertEqual(profile.gamesManhunt, 0)
        XCTAssertEqual(profile.winsManhunt, 0)
    }
}
