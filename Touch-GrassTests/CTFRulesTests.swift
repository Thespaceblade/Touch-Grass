//
//  CTFRulesTests.swift
//  Touch-GrassTests
//
//  Capture The Flag from lobby to rematch.
//

import CoreLocation
import XCTest
@testable import Touch_Grass

#if DEBUG
@MainActor
final class CTFRulesTests: XCTestCase {
    private var locationService: LocationService!
    private var gameService: GameService!

    /// Team A starts here and Team B starts about 220 m north.
    private let homeA = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
    private let homeB = CLLocationCoordinate2D(latitude: 37.7769, longitude: -122.4194)

    override func setUp() {
        super.setUp()
        locationService = LocationService()
        gameService = GameService(locationService: locationService)
        TestServiceRetainer.retain(locationService)
        TestServiceRetainer.retain(gameService)
    }

    override func tearDown() {
        gameService.clearSession()
        gameService = nil
        locationService = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private var hostId = ""

    /// Host leads Team A with flag "a-flag". "b-lead" leads Team B with flag "b-flag".
    private func makeLobby() {
        gameService.createSession(hostName: "Host", hostLocation: homeA, gameType: .captureTheFlag)
        gameService.testing_stopSessionListener()
        guard var session = gameService.session else { return XCTFail("Session not created") }
        hostId = session.hostPlayerId
        session.players[0].isTeamLeader = true
        session.players += [
            Player(id: "a-flag", displayName: "A Flag", latitude: homeA.latitude, longitude: homeA.longitude, role: .teamA, isFlag: true),
            Player(id: "b-lead", displayName: "B Lead", latitude: homeB.latitude, longitude: homeB.longitude, role: .teamB, isTeamLeader: true),
            Player(id: "b-flag", displayName: "B Flag", latitude: homeB.latitude, longitude: homeB.longitude, role: .teamB, isFlag: true)
        ]
        gameService.session = session
        gameService.configureGame(
            bubble: Bubble(
                centerLatitude: homeA.latitude,
                centerLongitude: homeA.longitude,
                startRadius: 500,
                startTime: Date(),
                shrinkInterval: 180,
                duration: Bubble.infiniteSentinel,
                shrinkHistory: [],
                enableShrinking: false,
                usesNewZoneSystem: false
            ),
            hunterCount: 0
        )
        play(as: hostId)
    }

    private func startMatch() {
        makeLobby()
        gameService.beginGame()
        play(as: "a-flag")
        XCTAssertNil(gameService.placeFlag())
        play(as: "b-flag")
        XCTAssertNil(gameService.placeFlag())
        play(as: hostId)
        XCTAssertNil(gameService.placeSafeZone(center: homeA, radius: 15))
        play(as: "b-lead")
        XCTAssertNil(gameService.placeSafeZone(center: homeB, radius: 15))
        XCTAssertNil(gameService.startCTFMatch())
        XCTAssertEqual(gameService.gameState, .active)
    }

    private func play(as id: String) {
        gameService.currentPlayer = player(id)
    }

    private func player(_ id: String) -> Player? {
        gameService.session?.players.first { $0.id == id }
    }

    private func move(_ id: String, to coordinate: CLLocationCoordinate2D) {
        guard let index = gameService.session?.players.firstIndex(where: { $0.id == id }) else {
            return XCTFail("No player \(id)")
        }
        gameService.session?.players[index].latitude = coordinate.latitude
        gameService.session?.players[index].longitude = coordinate.longitude
    }

    private func carrier(of flagId: String) -> String? {
        gameService.session?.flagCarriers[flagId]
    }

    // MARK: - Lobby

    func testBeginKeepsTheHostsTeams() {
        makeLobby()
        let before = gameService.session?.players.map(\.role)
        gameService.beginGame()

        XCTAssertEqual(gameService.gameState, .flagPlacement)
        XCTAssertEqual(gameService.session?.players.map(\.role), before)
    }

    func testJoinersFillTheSmallerTeam() {
        var players = [Player(displayName: "Host", role: .teamA)]
        for number in 1...5 {
            players.append(Player(displayName: "\(number)", role: CTFRules.roleForNextPlayer(in: players)))
        }
        XCTAssertEqual(players.filter { $0.team == .teamA }.count, 3)
        XCTAssertEqual(players.filter { $0.team == .teamB }.count, 3)
    }

    func testSwitchingTeamsDropsFlagAndLeader() {
        makeLobby()
        gameService.setTeam(playerId: "a-flag", team: .teamB)

        XCTAssertEqual(player("a-flag")?.team, .teamB)
        XCTAssertEqual(player("a-flag")?.isFlag, false)
        XCTAssertEqual(gameService.session?.players.filter { $0.team == .teamB && $0.isFlag }.count, 1)
    }

    func testNeedsAFlagOnEachTeam() {
        makeLobby()
        gameService.setFlag(playerId: "b-flag", isFlag: false)
        gameService.beginGame()

        XCTAssertEqual(gameService.gameState, .lobby)
        XCTAssertNotNil(gameService.beginGameError)
    }

    // MARK: - Setup

    func testFlagsCannotStartTogether() {
        makeLobby()
        gameService.beginGame()
        play(as: "a-flag")
        XCTAssertNil(gameService.placeFlag())
        move("b-flag", to: homeA)
        play(as: "b-flag")

        XCTAssertNotNil(gameService.placeFlag())
        XCTAssertEqual(gameService.session?.teamBFlagPlaced, false)
    }

    func testCannotStartUntilEverythingIsPlaced() {
        makeLobby()
        gameService.beginGame()

        XCTAssertNotNil(gameService.startCTFMatch())
        XCTAssertEqual(gameService.gameState, .flagPlacement)
    }

    func testTeammateCoversForAMissingLeader() {
        makeLobby()
        guard var session = gameService.session,
              let leader = session.players.firstIndex(where: { $0.id == "b-lead" }),
              let flag = session.players.first(where: { $0.id == "b-flag" }) else { return XCTFail("No lobby") }

        XCTAssertFalse(CTFRules.canPlaceSafeZone(flag, in: session))
        session.players[leader].lastUpdated = Date(timeIntervalSinceNow: -60)
        XCTAssertTrue(CTFRules.canPlaceSafeZone(flag, in: session))
    }

    // MARK: - Playing

    func testGuestCapturesAFlagInsideItsSafeZone() {
        startMatch()
        move("b-lead", to: homeA)
        play(as: "b-lead")
        gameService.capturePlayerFlag(flagPlayerId: "a-flag")

        XCTAssertEqual(carrier(of: "a-flag"), "b-lead")
    }

    func testCannotCaptureFromFarAway() {
        startMatch()
        play(as: "b-lead")
        gameService.capturePlayerFlag(flagPlayerId: "a-flag")

        XCTAssertNil(carrier(of: "a-flag"))
    }

    func testUndoCapture() {
        startMatch()
        move("b-lead", to: homeA)
        play(as: "b-lead")
        gameService.capturePlayerFlag(flagPlayerId: "a-flag")
        gameService.returnPlayerFlag(flagPlayerId: "a-flag")

        XCTAssertNil(carrier(of: "a-flag"))
    }

    func testTakeBackThenReturnAtTheSafeZone() {
        startMatch()
        let midfield = CLLocationCoordinate2D(latitude: 37.7759, longitude: -122.4194)
        gameService.session?.flagCarriers["a-flag"] = "b-lead"
        move("a-flag", to: midfield)
        move(hostId, to: midfield)
        play(as: hostId)

        gameService.takePossessionOfFlag(flagPlayerId: "a-flag")
        XCTAssertEqual(carrier(of: "a-flag"), hostId)

        gameService.returnPlayerFlag(flagPlayerId: "a-flag")
        XCTAssertEqual(carrier(of: "a-flag"), hostId, "Must reach the safe zone first")

        move(hostId, to: homeA)
        play(as: hostId)
        gameService.returnPlayerFlag(flagPlayerId: "a-flag")
        XCTAssertNil(carrier(of: "a-flag"))
    }

    func testFlagPhoneCanReportItsOwnCapture() {
        startMatch()
        play(as: "a-flag")
        gameService.reportFlagCaptured()

        XCTAssertEqual(carrier(of: "a-flag"), "b-lead")
    }

    func testAQuietPhoneDoesNotFreeACapturedFlag() {
        startMatch()
        gameService.session?.flagCarriers["a-flag"] = "b-lead"
        if let index = gameService.session?.players.firstIndex(where: { $0.id == "a-flag" }) {
            gameService.session?.players[index].lastUpdated = Date(timeIntervalSinceNow: -60)
        }
        play(as: hostId)
        gameService.testing_checkForDisconnectedPlayers()

        XCTAssertEqual(carrier(of: "a-flag"), "b-lead")
    }

    // MARK: - Winning

    func testNobodyWinsAtKickoff() throws {
        startMatch()
        XCTAssertNil(CTFRules.winner(in: try XCTUnwrap(gameService.session)))
    }

    func testBothFlagsInASafeZoneWins() {
        startMatch()
        move("a-flag", to: homeB)
        play(as: hostId)
        gameService.checkGameOver()
        XCTAssertTrue(gameService.shouldEndGame)

        gameService.endGame()
        XCTAssertEqual(gameService.gameState, .ended)
        XCTAssertEqual(gameService.session?.winningTeam, .teamB)
        XCTAssertEqual(gameService.gameStats?.winner, .teamB)
    }

    func testEndingEarlyHasNoWinner() {
        startMatch()
        play(as: hostId)
        gameService.endGame()

        XCTAssertNil(gameService.session?.winningTeam)
        XCTAssertNil(gameService.gameStats?.winner)
    }

    func testWinningTeamReachesOtherPhones() throws {
        startMatch()
        gameService.session?.winningTeam = .teamA
        let data = try JSONEncoder().encode(try XCTUnwrap(gameService.session))
        XCTAssertEqual(try JSONDecoder().decode(GameSession.self, from: data).winningTeam, .teamA)
    }

    func testPlayAgainKeepsTeamsAndClearsTheField() {
        startMatch()
        gameService.session?.flagCarriers["a-flag"] = "b-lead"
        play(as: hostId)
        let roles = gameService.session?.players.map(\.role)
        gameService.endGame()
        gameService.playAgain()

        XCTAssertEqual(gameService.gameState, .lobby)
        XCTAssertEqual(gameService.session?.players.map(\.role), roles)
        XCTAssertEqual(gameService.session?.players.filter(\.isFlag).count, 2)
        XCTAssertNil(gameService.session?.teamASafeZone)
        XCTAssertEqual(gameService.session?.flagCarriers, [:])
    }
}
#endif
