//
//  EndToEndTesting.swift
//  Touch-Grass
//
//  Points a debug build at local Firebase emulators, so several simulators can
//  play a real game together. Off unless TG_E2E_ROLE is set. Never in release.
//

#if DEBUG
import FirebaseAuth
import FirebaseFirestore
import Foundation

enum EndToEndTesting {
    /// "host", "guest1" or "guest2".
    static let role = ProcessInfo.processInfo.environment["TG_E2E_ROLE"]

    static var isActive: Bool { role != nil }

    /// Call right after `FirebaseApp.configure()`, before anything uses Firebase.
    static func useEmulatorsIfNeeded() {
        guard isActive else { return }
        Auth.auth().useEmulator(withHost: "127.0.0.1", port: 9099)
        let settings = FirestoreSettings()
        settings.host = "127.0.0.1:8080"
        settings.isSSLEnabled = false
        settings.cacheSettings = MemoryCacheSettings()
        Firestore.firestore().settings = settings
    }
}
#endif
