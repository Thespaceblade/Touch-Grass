//
//  ZombieTagRules.swift
//  Touch-Grass
//
//  Zombie Tag rules shared by the on-screen update and the server
//  transaction, so both reach the same result.
//

import Foundation

enum ZombieTagRules {
    enum Event {
        /// A zombie's tag was confirmed over Bluetooth.
        case infection
        /// A human left the zone. Each phone only reports its own player.
        case leftZone
    }

    enum RuleError: LocalizedError {
        case notActive
        case playerMissing
        case notAllowed

        var errorDescription: String? {
            switch self {
            case .notActive: return "Zombie Tag game is not active."
            case .playerMissing: return "Player not in roster."
            case .notAllowed: return "Player can't make this change."
            }
        }
    }

    /// Applies `event` to `session`. Returns `false` when there is nothing to
    /// do because the target was already infected or out.
    static func apply(
        _ event: Event,
        callerId: String,
        targetId: String,
        to session: inout GameSession
    ) throws -> Bool {
        guard session.gameType == .zombieTag, session.gameState == .active else {
            throw RuleError.notActive
        }
        guard let caller = session.players.first(where: { $0.id == callerId }),
              let index = session.players.firstIndex(where: { $0.id == targetId }) else {
            throw RuleError.playerMissing
        }

        switch event {
        case .infection:
            guard caller.role == .zombie, caller.isAlive, callerId != targetId else {
                throw RuleError.notAllowed
            }
        case .leftZone:
            guard callerId == targetId else { throw RuleError.notAllowed }
        }

        guard session.players[index].role == .human, session.players[index].isAlive else {
            return false
        }

        switch event {
        case .infection:
            session.players[index].role = .zombie
            if session.firstTaggedPlayerId == nil {
                session.firstTaggedPlayerId = targetId
            }
        case .leftZone:
            session.players[index].isAlive = false
        }
        return true
    }

    /// Sets everyone's starting role. Zombies the host picked in the lobby are
    /// kept; otherwise `hunterCount` zombies are chosen at random. At least one
    /// human is always left when there are two or more players.
    static func assignStartingRoles(in session: inout GameSession) {
        guard !session.players.isEmpty else { return }

        let picked = session.players.filter { $0.role == .zombie }.map(\.id)
        let zombies: Set<String>
        if !picked.isEmpty, picked.count < session.players.count {
            zombies = Set(picked)
        } else {
            let count = min(max(1, session.hunterCount), max(1, session.players.count - 1))
            zombies = Set(session.players.map(\.id).shuffled().prefix(count))
        }

        for index in session.players.indices {
            session.players[index].role = zombies.contains(session.players[index].id) ? .zombie : .human
            session.players[index].isAlive = true
        }
    }
}
