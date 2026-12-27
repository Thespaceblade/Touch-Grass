//
//  HostHandover.swift
//  Touch-Grass
//
//  Decides when an active match needs a new host and who takes over. Only
//  the host can write the match clock and the end of the game, so without a
//  handover a dead host phone leaves everyone else in a game that never ends.
//

import Foundation

enum HostHandover {
    /// How long the host can go quiet before another player takes over.
    /// Heartbeats arrive every 15 seconds. `memberHostHandover` in
    /// `firestore.rules` uses a slightly lower limit to allow for clock drift.
    static let hostStaleAfter: TimeInterval = 120

    /// A player must have checked in this recently to become host.
    static let successorFreshWithin: TimeInterval = 45

    /// Minimum gap between takeover attempts from one device.
    static let retryInterval: TimeInterval = 10

    /// The player who should take over, or `nil` when no handover is needed
    /// or nobody is connected. Every device picks the same player from the
    /// same roster: the first connected one, preferring those still in play.
    static func successor(in session: GameSession, now: Date = Date()) -> Player? {
        // CTF has no presence heartbeat, so a quiet host there may be fine.
        guard session.gameState == .active,
              session.gameType == .manhunt || session.gameType == .zombieTag,
              let host = session.players.first(where: { $0.id == session.hostPlayerId }),
              now.timeIntervalSince(host.lastUpdated) > hostStaleAfter else {
            return nil
        }

        let connected = session.players.filter {
            $0.id != host.id && now.timeIntervalSince($0.lastUpdated) <= successorFreshWithin
        }
        return connected.first(where: \.isAlive) ?? connected.first
    }
}

extension GameSession {
    /// Moves the host seat to `player`, keeping all three host fields in step.
    mutating func assignHost(to player: Player) {
        hostPlayerId = player.id
        hostAuthUid = player.authUserId
        hostId = player.authUserId
    }
}
