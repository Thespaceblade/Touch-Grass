//
//  CTFRules.swift
//  Touch-Grass
//
//  Capture The Flag rules shared by the on-screen update and the server
//  transaction, so both reach the same result.
//
//  A flag is a real player whose phone reports where it is. `flagCarriers`
//  records who holds a flag. The match is decided by where the flags are.
//

import CoreLocation
import Foundation

enum CTFRules {
    /// Flags must start this far apart. Closer than two safe zones and both
    /// flags could sit in one zone at kickoff, ending the match instantly.
    static let minimumFlagSeparation: CLLocationDistance = 40

    /// A leader quiet for this long can be covered by a teammate. Heartbeats
    /// arrive every 15 seconds.
    static let leaderStaleAfter: TimeInterval = 45

    enum Event {
        /// The caller, a flag player, starts here.
        case placeFlag(CLLocationCoordinate2D)
        /// The caller sets their own team's safe zone.
        case placeSafeZone(GameSession.SafeZone)
        /// Setup is finished. The first phone to report it starts the match.
        case start(Date)
        /// The caller takes the other team's flag.
        case capture(flagId: String)
        /// The caller takes their own flag back from the other team.
        case recover(flagId: String)
        /// The caller lets go of a flag: a return, or undoing a capture.
        case release(flagId: String)
        /// The caller is a flag and says the other team has them, for when
        /// GPS keeps the capture button from showing.
        case reportCaptured
    }

    enum RuleError: LocalizedError, Equatable {
        case wrongState
        case playerMissing
        case notAllowed
        case flagsTooClose
        case notReady

        var errorDescription: String? {
            switch self {
            case .wrongState: return "The game has moved on."
            case .playerMissing: return "That player isn't in this game."
            case .notAllowed: return "You can't do that right now."
            case .flagsTooClose:
                return "Too close to the other flag. Move at least \(Int(CTFRules.minimumFlagSeparation)) m away from it."
            case .notReady: return "Both flags and safe zones need to be placed first."
            }
        }
    }

    // MARK: - Events

    /// Applies `event` to `session`. Returns `false` when there is nothing to
    /// do because it already happened.
    static func apply(_ event: Event, callerId: String, to session: inout GameSession) throws -> Bool {
        guard session.gameType == .captureTheFlag else { throw RuleError.wrongState }
        guard let callerIndex = session.players.firstIndex(where: { $0.id == callerId }),
              let team = session.players[callerIndex].team else {
            throw RuleError.playerMissing
        }
        let caller = session.players[callerIndex]

        switch event {
        case .placeFlag(let coordinate):
            guard session.gameState == .flagPlacement else { throw RuleError.wrongState }
            guard caller.isFlag else { throw RuleError.notAllowed }
            guard !session.isFlagPlaced(for: team) else { return false }
            if session.isFlagPlaced(for: team.opposite),
               let otherFlag = Player.flagPlayer(for: team.opposite, in: session.players),
               distance(coordinate, otherFlag.coordinate) < minimumFlagSeparation {
                throw RuleError.flagsTooClose
            }
            session.players[callerIndex].latitude = coordinate.latitude
            session.players[callerIndex].longitude = coordinate.longitude
            session.players[callerIndex].lastUpdated = Date()
            if team == .teamA {
                session.teamAFlagPlaced = true
            } else {
                session.teamBFlagPlaced = true
            }

        case .placeSafeZone(let zone):
            guard session.gameState == .flagPlacement else { throw RuleError.wrongState }
            guard session.safeZone(for: team) == nil else { return false }
            guard session.isFlagPlaced(for: team), canPlaceSafeZone(caller, in: session) else {
                throw RuleError.notAllowed
            }
            if team == .teamA {
                session.teamASafeZone = zone
            } else {
                session.teamBSafeZone = zone
            }

        case .start(let date):
            if session.gameState == .active { return false }
            guard session.gameState == .flagPlacement else { throw RuleError.wrongState }
            guard isReadyToStart(session) else { throw RuleError.notReady }
            session.gameState = .active
            session.bubble?.startTime = date

        case .capture(let flagId):
            let flag = try activeFlag(flagId, in: session)
            guard flag.team != team else { throw RuleError.notAllowed }
            guard canCapture(flag, for: team, in: session) else { return false }
            session.flagCarriers[flagId] = callerId

        case .recover(let flagId):
            let flag = try activeFlag(flagId, in: session)
            guard flag.team == team, flagId != callerId else { throw RuleError.notAllowed }
            guard isHeldByEnemy(flag, in: session) else { return false }
            session.flagCarriers[flagId] = callerId

        case .release(let flagId):
            _ = try activeFlag(flagId, in: session)
            guard let carrierId = session.flagCarriers[flagId] else { return false }
            guard carrierId == callerId || flagId == callerId else { throw RuleError.notAllowed }
            session.flagCarriers.removeValue(forKey: flagId)

        case .reportCaptured:
            let flag = try activeFlag(callerId, in: session)
            guard !isHeldByEnemy(flag, in: session) else { return false }
            guard let enemy = session.players.first(where: { $0.team == team.opposite && !$0.isFlag })
                    ?? session.players.first(where: { $0.team == team.opposite }) else {
                throw RuleError.playerMissing
            }
            session.flagCarriers[callerId] = enemy.id
        }
        return true
    }

    private static func activeFlag(_ id: String, in session: GameSession) throws -> Player {
        guard session.gameState == .active else { throw RuleError.wrongState }
        guard let flag = session.players.first(where: { $0.id == id && $0.isFlag }) else {
            throw RuleError.playerMissing
        }
        return flag
    }

    // MARK: - Questions

    /// A flag can be captured unless the capturing team already has it. That
    /// includes inside its own safe zone, since every flag starts in one.
    static func canCapture(_ flag: Player, for team: Flag.Team, in session: GameSession) -> Bool {
        flag.team != team && !isHeldByEnemy(flag, in: session)
    }

    static func isHeldByEnemy(_ flag: Player, in session: GameSession) -> Bool {
        guard let carrierId = session.flagCarriers[flag.id],
              let carrier = session.players.first(where: { $0.id == carrierId }) else { return false }
        return carrier.team != flag.team
    }

    /// Leaders place safe zones. If a team has no connected leader, any
    /// teammate can, so one dead phone doesn't block the start.
    static func canPlaceSafeZone(_ player: Player, in session: GameSession, now: Date = Date()) -> Bool {
        guard let team = player.team else { return false }
        if player.isTeamLeader { return true }
        return !session.players.contains {
            $0.team == team && $0.isTeamLeader && now.timeIntervalSince($0.lastUpdated) <= leaderStaleAfter
        }
    }

    static func isReadyToStart(_ session: GameSession) -> Bool {
        session.teamAFlagPlaced && session.teamBFlagPlaced
            && session.teamASafeZone != nil && session.teamBSafeZone != nil
    }

    /// The team with both flags in its safe zone. If the zones overlap and
    /// both qualify, the zone placed first wins.
    static func winner(in session: GameSession) -> Flag.Team? {
        guard session.gameState == .active,
              let flagA = Player.flagPlayer(for: .teamA, in: session.players),
              let flagB = Player.flagPlayer(for: .teamB, in: session.players) else { return nil }

        func holdsBoth(_ team: Flag.Team) -> Bool {
            guard let zone = session.safeZone(for: team) else { return false }
            return zone.contains(flagA.coordinate) && zone.contains(flagB.coordinate)
        }

        switch (holdsBoth(.teamA), holdsBoth(.teamB)) {
        case (true, false): return .teamA
        case (false, true): return .teamB
        case (false, false): return nil
        case (true, true):
            guard let zoneA = session.teamASafeZone, let zoneB = session.teamBSafeZone else { return nil }
            return zoneA.confirmedAt <= zoneB.confirmedAt ? .teamA : .teamB
        }
    }

    // MARK: - Teams

    /// The role for the next player to join: whichever team is smaller.
    static func roleForNextPlayer(in players: [Player]) -> PlayerRole {
        let teamA = players.filter { $0.team == .teamA }.count
        let teamB = players.filter { $0.team == .teamB }.count
        return teamA <= teamB ? .teamA : .teamB
    }

    /// Puts anyone without a team on the smaller one and keeps the host's picks.
    static func fillTeams(in session: inout GameSession) {
        for index in session.players.indices {
            session.players[index].isAlive = true
            if session.players[index].team == nil {
                session.players[index].role = roleForNextPlayer(in: session.players)
            }
        }
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}

extension GameSession {
    func safeZone(for team: Flag.Team) -> SafeZone? {
        team == .teamA ? teamASafeZone : teamBSafeZone
    }

    func isFlagPlaced(for team: Flag.Team) -> Bool {
        team == .teamA ? teamAFlagPlaced : teamBFlagPlaced
    }
}

extension GameSession.SafeZone {
    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        CTFRules.distance(center, coordinate) <= radius
    }
}
