//
//  ManhuntEndToEndTests.swift
//  Touch-GrassTests
//
//  Three players, each with their own sign-in and server connection, play
//  Manhunt through the real app code, a Firebase emulator and the real
//  security rules. Run with Scripts/e2e.sh. Skipped in ordinary test runs.
//
//  Bluetooth can't run in a simulator, so the hunter's tag starts from the
//  moment the target's phone confirms it.
//

import CoreLocation
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import XCTest
@testable import Touch_Grass

#if DEBUG
@MainActor
final class ManhuntEndToEndTests: XCTestCase {
    @MainActor
    private final class Phone {
        let name: String
        let uid: String
        let location = LocationService()
        let game: GameService
        private let db: Firestore

        /// A separate Firebase app per player, so each has its own account and connection.
        init(name: String) async throws {
            self.name = name
            let options = try XCTUnwrap(FirebaseApp.app()?.options)
            FirebaseApp.configure(name: name, options: options)
            let app = try XCTUnwrap(FirebaseApp.app(name: name))

            let auth = Auth.auth(app: app)
            auth.useEmulator(withHost: "127.0.0.1", port: 9099)
            uid = try await auth.signInAnonymously().user.uid

            let db = Firestore.firestore(app: app)
            let settings = FirestoreSettings()
            settings.host = "127.0.0.1:8080"
            settings.isSSLEnabled = false
            settings.cacheSettings = MemoryCacheSettings()
            db.settings = settings
            self.db = db

            game = GameService(
                locationService: location,
                firestoreService: FirestoreService(db: db),
                deviceId: "device-\(name)"
            )
            TestServiceRetainer.retain(location)
            TestServiceRetainer.retain(game)
        }

        var me: Player? { game.currentPlayer }
        var players: [Player] { game.session?.players ?? [] }
        var isHost: Bool { game.session != nil && game.session?.hostPlayerId == me?.id }
        var livingHiders: [Player] {
            players.filter { $0.role == .hider && $0.isAlive }.sorted { $0.id < $1.id }
        }

        /// Any answer from the server counts, including a refusal.
        func reachesServer() async -> Bool {
            do {
                _ = try await db.collection("joinCodes").document("WARMUP").getDocument(source: .server)
                return true
            } catch {
                return (error as NSError).code == FirestoreErrorCode.permissionDenied.rawValue
            }
        }

        func move(to coordinate: CLLocationCoordinate2D) {
            location.coordinate = coordinate
            game.updatePlayerLocation(coordinate)
        }
    }

    private let center = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
    private var phones: [Phone] = []
    private var host: Phone { phones[0] }

    func testThreePhonesPlayManhunt() async throws {
        guard ProcessInfo.processInfo.environment["TG_E2E"] != nil else {
            throw XCTSkip("Run Scripts/e2e.sh")
        }
        continueAfterFailure = false
        Firestore.enableLogging(true)
        for name in ["host", "guest1", "guest2"] {
            phones.append(try await Phone(name: name))
        }
        XCTAssertEqual(Set(phones.map(\.uid)).count, 3, "Three separate accounts")

        // A cold CI simulator can take a while to open its first connection.
        for phone in phones {
            try await wait("\(phone.name) connected", timeout: 240) { await phone.reachesServer() }
        }

        try await gather()

        // Round 1: one hider is tagged by the hunter, the other leaves the zone.
        try await start(round: 1, duration: 600)
        try await everyoneSeesEveryoneMove()
        try await hunterTagsFirstHider()
        try await lastHiderLeavesTheZone()
        try await finish("round 1", winner: .hunters)
        try await playAgain(round: 2)

        // Round 2: nobody is caught and time runs out.
        try await start(round: 2, duration: 25)
        try await finish("round 2", winner: .timeUp)
        try await playAgain(round: 3)

        // Round 3: the host's phone dies.
        try await start(round: 3, duration: 1800)
        try await finishWithoutTheHost()
        try await finishedGameIsDeleted()

        try await peopleComeAndGoInTheLobby()
    }

    // MARK: - Steps

    private func gather() async throws {
        host.game.createSession(hostName: "host", hostLocation: center, playerId: host.uid)
        let session = try XCTUnwrap(host.game.session)
        try await wait("lobby saved") {
            // Guests look the lobby up by code, exactly as the join screen does.
            try await self.phones[1].game.firestore.findSessionByCode(session.joinCode) != nil
        }
        for guest in phones.dropFirst() {
            let (joined, problem) = await guest.game.joinGame(
                joinCode: session.joinCode, playerName: guest.name, playerLocation: center,
                expectedGameType: .manhunt, playerId: guest.uid
            )
            XCTAssertTrue(joined, problem ?? "")
        }
        try await onEveryPhone("three players in the lobby") { $0.players.count == 3 }
    }

    private func start(round: Int, duration: Double) async throws {
        host.game.configureGame(
            bubble: Bubble(
                centerLatitude: center.latitude, centerLongitude: center.longitude,
                startRadius: 300, startTime: Date(), shrinkInterval: 180, duration: duration,
                shrinkHistory: [], enableShrinking: true
            ),
            hunterCount: 1
        )
        host.game.beginGame()
        try await onEveryPhone("round \(round) active") { $0.game.gameState == .active }

        for phone in phones {
            XCTAssertEqual(phone.game.session?.gameNumber, round)
            XCTAssertEqual(phone.players.filter { $0.role == .hunter }.count, 1)
            XCTAssertEqual(phone.players.map(\.role), host.players.map(\.role), "Same roles on every phone")
            XCTAssertTrue(phone.players.allSatisfy(\.isAlive))
            XCTAssertEqual(phone.me?.role, phone.players.first { $0.id == phone.me?.id }?.role)
        }

        // The lobby screen calls this on every phone when its countdown ends.
        phones.forEach { $0.game.startGameTimer() }
        try await onEveryPhone("round \(round) clock running") {
            ($0.game.session?.bubble?.startTime ?? .distantFuture) <= Date()
        }
        log("round \(round): " + phones.map { "\($0.name) is \($0.me?.role.rawValue ?? "?")" }.joined(separator: ", "))
    }

    private func everyoneSeesEveryoneMove() async throws {
        // Within tagging distance of each other, but clearly moved.
        for (index, phone) in phones.enumerated() {
            phone.move(to: CLLocationCoordinate2D(
                latitude: center.latitude + 0.0005, longitude: center.longitude + Double(index) * 0.00002
            ))
        }
        try await onEveryPhone("everyone's new position") {
            $0.players.allSatisfy { $0.latitude > self.center.latitude + 0.0004 }
        }
    }

    private func hunterTagsFirstHider() async throws {
        let hunter = try XCTUnwrap(phones.first { $0.me?.role == .hunter })
        let target = try XCTUnwrap(hunter.livingHiders.first)
        hunter.game.testing_confirmTag(playerId: target.id)

        try await onEveryPhone("the tag") { phone in
            phone.players.first { $0.id == target.id }?.isAlive == false
                && phone.game.session?.firstTaggedPlayerId == target.id
        }
        for phone in phones {
            XCTAssertEqual(phone.livingHiders.count, 1)
            XCTAssertEqual(phone.game.gameState, .active, "One hider is still in")
        }
    }

    private func lastHiderLeavesTheZone() async throws {
        let runner = try XCTUnwrap(phones.first { $0.me?.role == .hider && $0.me?.isAlive == true })
        // One GPS fix, then nothing: a hider who steps outside and stands still.
        runner.move(to: CLLocationCoordinate2D(latitude: center.latitude + 0.009, longitude: center.longitude))
        let runnerId = runner.me?.id
        try await onEveryPhone("where the hider went") { phone in
            phone.players.contains { $0.id == runnerId && $0.latitude > self.center.latitude + 0.008 }
        }
        try await onEveryPhone("a hider out for leaving the zone") { $0.livingHiders.isEmpty }
    }

    private func finish(_ label: String, winner: GameStats.GameWinner) async throws {
        try await wait("\(label) over on every phone", timeout: 90) {
            for phone in self.phones where phone.isHost && phone.game.shouldEndGame && phone.game.gameState == .active {
                // What GameViewModel does on the hosting phone once the match is decided.
                phone.game.endGame()
            }
            return self.phones.allSatisfy { $0.game.gameState == .ended }
        }
        for phone in phones {
            XCTAssertEqual(phone.game.gameStats?.winner, winner, "\(label) on \(phone.name)")
            XCTAssertEqual(phone.players.count, 3)
        }
    }

    private func playAgain(round: Int) async throws {
        host.game.playAgain()
        try await onEveryPhone("lobby for round \(round)") {
            $0.game.gameState == .lobby && $0.game.session?.gameNumber == round
        }
        for phone in phones {
            XCTAssertEqual(phone.players.count, 3)
            XCTAssertTrue(phone.players.allSatisfy(\.isAlive))
        }
    }

    private func finishWithoutTheHost() async throws {
        let oldHostId = try XCTUnwrap(host.me?.id)
        log("host phone dies")
        host.game.detachFromSession()
        phones.removeFirst()

        try await wait("the same new host on both phones", timeout: 200) {
            Set(self.phones.map { $0.game.session?.hostPlayerId }).count == 1 && self.phones.contains(where: \.isHost)
        }
        for phone in phones where phone.me?.role == .hider {
            phone.game.honorReportTagged()
        }
        if let newHost = phones.first(where: \.isHost),
           newHost.livingHiders.contains(where: { $0.id == oldHostId }) {
            newHost.game.hostEliminatePlayer(playerId: oldHostId)
        }
        try await finish("round 3", winner: .hunters)
    }

    /// The new host reopens the app later, and the finished game leaves the server.
    private func finishedGameIsDeleted() async throws {
        let newHost = try XCTUnwrap(phones.first(where: \.isHost))
        let joinCode = try XCTUnwrap(newHost.game.session?.joinCode)
        let early = try await newHost.game.firestore.findSessionByCodeAnyState(joinCode)
        XCTAssertNotNil(early, "Still there for Play Again")

        await newHost.game.cleanUpHostedSessions(now: Date().addingTimeInterval(SessionCleanupStore.finishedDelay + 60))
        try await wait("the finished game deleted") {
            try await newHost.game.firestore.findSessionByCodeAnyState(joinCode) == nil
        }
    }

    /// The two remaining phones start over: a wrong code, a guest who leaves
    /// and comes back, and a host who closes the lobby.
    private func peopleComeAndGoInTheLobby() async throws {
        phones.forEach { $0.game.abandonSessionLocally(reason: "test") }
        let newHost = phones[0], guest = phones[1]

        newHost.game.createSession(hostName: newHost.name, hostLocation: center, playerId: newHost.uid)
        let joinCode = try XCTUnwrap(newHost.game.session?.joinCode)
        try await wait("second lobby saved") {
            try await guest.game.firestore.findSessionByCode(joinCode) != nil
        }

        // Join codes run from 100000 to 999999, so this one never exists.
        let (joinedWrongCode, problem) = await join(guest, code: "000000")
        XCTAssertFalse(joinedWrongCode)
        XCTAssertNotNil(problem, "The player is told why")

        for attempt in 1...2 {
            let (joined, problem) = await join(guest, code: joinCode)
            XCTAssertTrue(joined, problem ?? "")
            try await onEveryPhone("join \(attempt)") { $0.players.count == 2 }
            if attempt == 1 {
                let left = await guest.game.leaveSession()
                XCTAssertTrue(left)
                XCTAssertNil(guest.game.session)
                try await wait("the guest gone from the lobby") { newHost.players.count == 1 }
            }
        }

        let closed = await newHost.game.leaveSession()
        XCTAssertTrue(closed)
        try await wait("the guest told the host left") {
            guest.game.session?.gameState == .ended && guest.game.session?.endReason == .hostLeft
        }
    }

    private func join(_ phone: Phone, code: String) async -> (Bool, String?) {
        await phone.game.joinGame(
            joinCode: code, playerName: phone.name, playerLocation: center,
            expectedGameType: .manhunt, playerId: phone.uid
        )
    }

    // MARK: - Helpers

    private func log(_ message: String) {
        Swift.print("E2E \(message)")
    }

    private func onEveryPhone(_ what: String, timeout: TimeInterval = 60, _ condition: @MainActor (Phone) -> Bool) async throws {
        try await wait("\(what) on every phone", timeout: timeout) { self.phones.allSatisfy(condition) }
    }

    private func wait(
        _ what: String, timeout: TimeInterval = 60, _ condition: @MainActor () async throws -> Bool
    ) async throws {
        let start = Date()
        while true {
            do {
                if try await condition() { break }
            } catch {
                log("  retrying \(what): \(error.localizedDescription)")
            }
            guard Date().timeIntervalSince(start) < timeout else {
                for phone in phones {
                    let roster = phone.players.map { "\($0.displayName):\($0.role.rawValue):\($0.isAlive ? "in" : "out")" }.joined(separator: " ")
                    log("  \(phone.name): \(phone.game.gameState) error=\(phone.game.networkError ?? "none") begin=\(phone.game.beginGameError ?? "none") [\(roster)]")
                }
                XCTFail("Timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        log("ok: \(what) (\(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
    }
}
#endif
