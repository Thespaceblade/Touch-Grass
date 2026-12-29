//
//  SessionCleanupStore.swift
//  Touch-Grass
//
//  Remembers which games this device hosted and when each may be deleted
//  from the server. Saved to disk, so a game is still cleaned up if the
//  host closes the app right after it ends.
//

import Foundation

@MainActor
final class SessionCleanupStore {
    static let shared = SessionCleanupStore()

    /// Leaves time for Play Again and for everyone to see the results.
    static let finishedDelay: TimeInterval = 5 * 60
    /// Matches how long a lobby can be resumed (`GuestSessionStore`).
    static let abandonedDelay: TimeInterval = 24 * 60 * 60

    private let defaults: UserDefaults
    private let key = "hostedSessionCleanup.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var deleteAfter: [String: Date] {
        get { defaults.dictionary(forKey: key) as? [String: Date] ?? [:] }
        set { defaults.set(newValue, forKey: key) }
    }

    /// The game is open. Delete it only if it's then left alone for a day.
    func markOpen(_ sessionId: String, now: Date = Date()) {
        let date = now.addingTimeInterval(Self.abandonedDelay)
        // Called on every session update, so skip writes that barely move the date.
        if let current = deleteAfter[sessionId], date.timeIntervalSince(current) < 60 * 60 { return }
        deleteAfter[sessionId] = date
    }

    func markFinished(_ sessionId: String, now: Date = Date()) {
        deleteAfter[sessionId] = now.addingTimeInterval(Self.finishedDelay)
    }

    func due(now: Date = Date()) -> [String] {
        deleteAfter.filter { $0.value <= now }.map(\.key).sorted()
    }

    func remove(_ sessionId: String) {
        deleteAfter[sessionId] = nil
    }
}
