//
//  ZombieTagRulesTests.swift
//  Touch-GrassTests
//
//  Zombie Tag from lobby to end screen.
//

import CoreLocation
import XCTest
@testable import Touch_Grass

#if DEBUG
@MainActor
final class ZombieTagRulesTests: XCTestCase {
    private var locationService: LocationService!
    private var gameService: GameService!
    private let location = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)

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

    /// Lobby with a host and `guests` joiners. Returns every player id, host first.
    private func makeLobby(guests: Int = 3, zombieCount: Int = 1) -> [String] {
        gameService.createSession(hostName: "Host", hostLocation: location, gameType: .zombieTag)
        gameService.testing_stopSessionListener()
        guard var session = gameService.session else {
            XCTFail("Session not created")
            return []
        }
        for number in 0..<guests {
            // Joiners get the `.hider` placeholder role until the game starts.
            session.players.append(Player(
                id: "guest-\(number)",
                displayName: "Guest \(number)",
                latitude: location.latitude,
                longitude: location.longitude,
                role: .hider
            ))
        }
        gameService.session = session
        gameService.configureGame(
            bubble: Bubble(
                centerLatitude: location.latitude,
                centerLongitude: location.longitude,
                startRadius: 300,
                startTime: Date(),
                shrinkInterval: 180,
                duration: 900,
                shrinkHistory: [],
                enableShrinking: false,
                usesNewZoneSystem: false
            ),
            hunterCount: zombieCount
        )
        return session.players.map(\.id)
    }

    /// Active match where only `zombies` start infected.
    private func startMatch(zombies: Set<String>) {
        gameService.beginGame()
        gameService.startGameTimer()
        guard var session = gameService.session else {
            XCTFail("No session")
            return
        }
        for index in session.players.indices {
            session.players[index].role = zombies.contains(session.players[index].id) ? .zombie : .human
        }
        gameService.session = session
        play(as: gameService.currentPlayer?.id ?? "")
    }

    private func play(as id: String) {
        gameService.currentPlayer = player(id)
    }

    private func player(_ id: String) -> Player? {
        gameService.session?.players.first { $0.id == id }
    }

    private var zombieIds: Set<String> {
        Set((gameService.session?.players ?? []).filter { $0.role == .zombie }.map(\.id))
    }

    // MARK: - Starting

    func testStartsWithTheConfiguredNumberOfZombies() {
        _ = makeLobby(guests: 4, zombieCount: 2)
        gameService.beginGame()

        XCTAssertEqual(gameService.gameState, .active)
        XCTAssertEqual(zombieIds.count, 2)
        XCTAssertEqual(gameService.session?.players.filter { $0.role == .human }.count, 3)
    }

    func testHostPicksAreKept() {
        let ids = makeLobby()
        gameService.setHunter(playerId: ids[2])
        XCTAssertEqual(player(ids[2])?.role, .zombie)

        gameService.beginGame()

        XCTAssertEqual(zombieIds, [ids[2]])
    }

    func testPickingAZombieTwiceUndoesIt() {
        let ids = makeLobby()
        gameService.setHunter(playerId: ids[2])
        gameService.setHunter(playerId: ids[2])
        XCTAssertEqual(player(ids[2])?.role, .human)
    }

    func testAlwaysLeavesAHuman() {
        let ids = makeLobby(guests: 2, zombieCount: 3)
        ids.forEach { gameService.setHunter(playerId: $0) }
        gameService.beginGame()

        XCTAssertEqual(gameService.gameState, .active)

        XCTAssertEqual(gameService.session?.players.filter { $0.role == .human }.count, 1)
    }

    // MARK: - Playing

    func testNonHostZombieInfectsHuman() {
        let ids = makeLobby()
        startMatch(zombies: [ids[1]])
        play(as: ids[1])

        gameService.testing_confirmTag(playerId: ids[2])

        XCTAssertEqual(zombieIds, [ids[1], ids[2]])
        XCTAssertEqual(player(ids[2])?.isAlive, true)
    }

    func testServerRulesForInfection() throws {
        let ids = makeLobby()
        startMatch(zombies: [ids[1]])
        var session = try XCTUnwrap(gameService.session)

        XCTAssertThrowsError(try ZombieTagRules.apply(.infection, callerId: ids[2], targetId: ids[3], to: &session))
        XCTAssertTrue(try ZombieTagRules.apply(.infection, callerId: ids[1], targetId: ids[2], to: &session))
        XCTAssertFalse(try ZombieTagRules.apply(.infection, callerId: ids[1], targetId: ids[2], to: &session))
        XCTAssertEqual(session.firstTaggedPlayerId, ids[2])

        // Someone who was just infected can infect others.
        XCTAssertTrue(try ZombieTagRules.apply(.infection, callerId: ids[2], targetId: ids[3], to: &session))
        XCTAssertEqual(session.firstTaggedPlayerId, ids[2])
    }

    func testServerRulesForLeavingTheZone() throws {
        let ids = makeLobby()
        startMatch(zombies: [ids[1]])
        var session = try XCTUnwrap(gameService.session)

        XCTAssertThrowsError(try ZombieTagRules.apply(.leftZone, callerId: ids[1], targetId: ids[2], to: &session))
        XCTAssertTrue(try ZombieTagRules.apply(.leftZone, callerId: ids[2], targetId: ids[2], to: &session))
        XCTAssertEqual(session.players.first { $0.id == ids[2] }?.isAlive, false)
        XCTAssertFalse(try ZombieTagRules.apply(.leftZone, callerId: ids[1], targetId: ids[1], to: &session))
    }

    // MARK: - Ending

    func testZombiesWinWhenEveryoneIsInfected() {
        let ids = makeLobby()
        startMatch(zombies: Set(ids))
        gameService.endGame()
        XCTAssertEqual(gameService.gameStats?.winner, .hunters)
    }

    func testHumansWinWhenTimeRunsOut() {
        let ids = makeLobby()
        startMatch(zombies: [ids[1]])
        gameService.session?.bubble?.startTime = Date().addingTimeInterval(-1000)
        gameService.endGame()
        XCTAssertEqual(gameService.gameStats?.winner, .timeUp)
    }
}
#endif
