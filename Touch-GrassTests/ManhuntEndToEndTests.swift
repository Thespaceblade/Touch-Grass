//
//  ManhuntEndToEndTests.swift
//  Touch-GrassTests
//
//  Three simulators play Manhunt through the real app code, a Firebase
//  emulator and the real security rules. Scripts/e2e.sh runs one copy of this
//  test on each. Skipped in ordinary test runs.
//
//  Bluetooth can't run in a simulator, so the hunter's tag starts from the
//  moment the target's phone confirms it.
//

import CoreLocation
import FirebaseAuth
import XCTest
@testable import Touch_Grass

#if DEBUG
@MainActor
final class ManhuntEndToEndTests: XCTestCase {
    private static let roles = ["host", "guest1", "guest2"]
    private let center = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
    private var game: GameService!
    private var location: LocationService!
    private var role = ""
    private var folder = URL(fileURLWithPath: "/tmp")

    private var isHost: Bool { game.session.map { $0.hostPlayerId == game.currentPlayer?.id } ?? false }
    private var me: Player? { game.currentPlayer }
    private var players: [Player] { game.session?.players ?? [] }
    private var livingHiders: [Player] {
        players.filter { $0.role == .hider && $0.isAlive }.sorted { $0.id < $1.id }
    }

    func testThreePhonesPlayManhunt() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let e2eRole = EndToEndTesting.role else { throw XCTSkip("Run Scripts/e2e.sh") }
        role = e2eRole
        folder = URL(fileURLWithPath: try XCTUnwrap(environment["TG_E2E_DIR"]))
        continueAfterFailure = false

        location = LocationService()
        game = GameService(locationService: location)
        TestServiceRetainer.retain(location)
        TestServiceRetainer.retain(game)
        _ = try await AuthService.shared.ensureSignedIn()

        try await gather()

        // Round 1: one hider is tagged by the hunter, the other leaves the zone.
        try await start(round: 1, duration: 600)
        try await everyoneSeesEveryoneMove()
        try await hunterTagsFirstHider()
        try await lastHiderLeavesTheZone()
        try await finish(round: 1, winner: .hunters)
        try await playAgain(round: 2)

        // Round 2: nobody is caught and time runs out.
        try await start(round: 2, duration: 25)
        try await finish(round: 2, winner: .timeUp)
        try await playAgain(round: 3)

        // Round 3: the host's phone dies.
        try await start(round: 3, duration: 1800)
        if role == "host" {
            log("host phone dies")
            game.detachFromSession()
            return
        }
        try await finishWithoutTheHost()
    }

    // MARK: - Steps

    private func gather() async throws {
        let codeFile = folder.appendingPathComponent("code")
        if role == "host" {
            game.createSession(hostName: "Host", hostLocation: center)
            let session = try XCTUnwrap(game.session)
            try await wait("lobby saved") { try await self.game.firestore.fetchSession(sessionId: session.id) != nil }
            try session.joinCode.write(to: codeFile, atomically: true, encoding: .utf8)
        } else {
            try await wait("join code", timeout: 600) { FileManager.default.fileExists(atPath: codeFile.path) }
            let code = try String(contentsOf: codeFile, encoding: .utf8)
            let (joined, problem) = await game.joinGame(
                joinCode: code, playerName: role, playerLocation: center, expectedGameType: .manhunt
            )
            XCTAssertTrue(joined, problem ?? "")
        }
        try await wait("three players in the lobby", timeout: 600) { self.players.count == 3 }
        try await everyone("in-lobby")
    }

    private func start(round: Int, duration: Double) async throws {
        XCTAssertEqual(game.session?.gameNumber, round)
        if role == "host" {
            game.configureGame(
                bubble: Bubble(
                    centerLatitude: center.latitude, centerLongitude: center.longitude,
                    startRadius: 300, startTime: Date(), shrinkInterval: 180, duration: duration,
                    shrinkHistory: [], enableShrinking: true
                ),
                hunterCount: 1
            )
            game.beginGame()
        }
        try await wait("round \(round) active") { self.game.gameState == .active }
        XCTAssertEqual(game.session?.players.count, 3)
        XCTAssertEqual(players.filter { $0.role == .hunter }.count, 1)
        XCTAssertTrue(players.allSatisfy(\.isAlive))

        // The lobby screen calls this on every phone when its countdown ends.
        try await everyone("round-\(round)-countdown")
        game.startGameTimer()
        try await wait("round \(round) clock running") {
            (self.game.session?.bubble?.startTime ?? .distantFuture) <= Date()
        }
        try await everyone("round-\(round)-started")
        log("round \(round): I am \(me?.role.rawValue ?? "?")")
    }

    private func everyoneSeesEveryoneMove() async throws {
        let index = Self.roles.firstIndex(of: role) ?? 0
        // Within tagging distance of each other, but clearly moved.
        move(to: CLLocationCoordinate2D(latitude: center.latitude + 0.0005, longitude: center.longitude + Double(index) * 0.00002))
        try await wait("everyone's new position", timeout: 60) {
            self.players.allSatisfy { $0.latitude > self.center.latitude + 0.0004 }
        }
        try await everyone("moved")
    }

    private func hunterTagsFirstHider() async throws {
        let target = try XCTUnwrap(livingHiders.first)
        try await everyone("target-chosen")
        if me?.role == .hunter {
            game.testing_confirmTag(playerId: target.id)
        }
        try await wait("tag on every phone") { self.players.first { $0.id == target.id }?.isAlive == false }
        XCTAssertEqual(game.session?.firstTaggedPlayerId, target.id)
        XCTAssertEqual(livingHiders.count, 1)
        XCTAssertEqual(game.gameState, .active, "One hider is still in")
        try await everyone("tagged")
    }

    private func lastHiderLeavesTheZone() async throws {
        if me?.role == .hider, me?.isAlive == true {
            move(to: CLLocationCoordinate2D(latitude: center.latitude + 0.009, longitude: center.longitude))
        }
        try await wait("hider out of the zone is eliminated", timeout: 60) { self.livingHiders.isEmpty }
    }

    private func finish(round: Int, winner: GameStats.GameWinner) async throws {
        try await endWhenOver(label: "round \(round)")
        XCTAssertEqual(game.gameStats?.winner, winner)
        XCTAssertEqual(players.count, 3)
        try await everyone("round-\(round)-ended")
    }

    /// What `GameViewModel` does: the hosting phone ends the match once it's decided.
    private func endWhenOver(label: String) async throws {
        try await wait("\(label) over", timeout: 90) {
            if self.isHost, self.game.shouldEndGame, self.game.gameState == .active { self.game.endGame() }
            return self.game.gameState == .ended
        }
    }

    private func playAgain(round: Int) async throws {
        if role == "host" { game.playAgain() }
        try await wait("lobby for round \(round)") {
            self.game.gameState == .lobby && self.game.session?.gameNumber == round
        }
        XCTAssertEqual(players.count, 3)
        XCTAssertTrue(players.allSatisfy(\.isAlive))
        try await everyone("round-\(round)-lobby")
    }

    private func finishWithoutTheHost() async throws {
        let oldHost = try XCTUnwrap(game.session?.hostPlayerId)
        try await wait("a new host", timeout: 200) { self.game.session?.hostPlayerId != oldHost }
        XCTAssertNotNil(players.first { $0.id == self.game.session?.hostPlayerId })

        if me?.role == .hider { game.honorReportTagged() }
        if isHost, players.first(where: { $0.id == oldHost })?.role == .hider {
            game.hostEliminatePlayer(playerId: oldHost)
        }
        try await endWhenOver(label: "round 3")
        XCTAssertEqual(game.gameStats?.winner, .hunters)
    }

    // MARK: - Helpers

    private func move(to coordinate: CLLocationCoordinate2D) {
        location.coordinate = coordinate
        game.updatePlayerLocation(coordinate)
    }

    private func log(_ message: String) {
        Swift.print("E2E [\(role)] \(message)")
    }

    private func wait(
        _ what: String, timeout: TimeInterval = 45, _ condition: @MainActor () async throws -> Bool
    ) async throws {
        let start = Date()
        while try await !condition() {
            guard Date().timeIntervalSince(start) < timeout else {
                let roster = players.map { "\($0.displayName):\($0.role.rawValue):\($0.isAlive)" }.joined(separator: " ")
                log("FAILED waiting for \(what). state=\(game.gameState) error=\(game.networkError ?? "none") begin=\(game.beginGameError ?? "none") \(roster)")
                XCTFail("[\(role)] timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        log("ok: \(what) (\(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
    }

    /// Wait until all three phones reach the same point.
    private func everyone(_ step: String) async throws {
        try Data().write(to: folder.appendingPathComponent("\(step).\(role)"))
        try await wait("everyone at \(step)", timeout: 120) {
            Self.roles.allSatisfy {
                FileManager.default.fileExists(atPath: self.folder.appendingPathComponent("\(step).\($0)").path)
            }
        }
    }
}
#endif
