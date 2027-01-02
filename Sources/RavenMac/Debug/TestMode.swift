#if DEBUG
import Foundation
import RavenKit
import Synchronization

/// Login from the environment. Keeps test runs away from the Keychain and from system dialogs.
nonisolated enum TestMode {
    static let isOn = ["RAVEN_TEST_SERVER", "RAVEN_TEST_JSON", "RAVEN_SELFTEST", "RAVEN_UI", "RAVEN_FULLSCREEN"].contains { environment[$0] != nil }
    static let credentials = credentials(for: environment["RAVEN_TEST_USER"] ?? "alice")
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static func credentials(for user: String) -> Credentials? {
        struct Server: Decodable {
            struct Login: Decodable { var key, secret: String }
            var url: URL
            var socketURL: URL?
            var alice, bob: Login
        }
        let data = environment["RAVEN_TEST_JSON"].map { Data($0.utf8) }
            ?? environment["RAVEN_TEST_SERVER"].flatMap { try? Data(contentsOf: URL(filePath: $0)) }
        guard let data, let server = try? JSONDecoder().decode(Server.self, from: data) else { return nil }
        let login = user == "bob" ? server.bob : server.alice
        return Credentials(siteURL: server.url, apiKey: login.key, apiSecret: login.secret, socketURL: server.socketURL)
    }
}

/// A run that hangs says where it was, and ends. Its own queue, so a blocked main thread cannot stop it.
nonisolated enum Watchdog {
    private static let place = Mutex("the start")

    static func note(_ what: String) { place.withLock { $0 = what } }

    static func start() {
        let seconds = Double(ProcessInfo.processInfo.environment["RAVEN_LIMIT"] ?? "") ?? 60
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            print("TIMEOUT after \(Int(seconds)) s, in \(place.withLock { $0 })")
            fflush(stdout)
            _exit(124)
        }
    }
}

/// What a debug build does before the app starts. The one way into the development code.
enum DebugRun {
    static func start() {
        // A bare binary started by mistake must not open a window on someone's screen and use their saved login.
        if !TestMode.isOn, Bundle.main.bundleURL.pathExtension != "app" {
            print("This debug binary does not start as the app by itself. Use scripts/ui.sh, scripts/check.sh or scripts/build-app.sh debug.")
            exit(1)
        }
        if TestMode.isOn { (isTestRun, testLogin) = (true, TestMode.credentials) }
        // A test run does not ask Apple for maps.
        if TestMode.isOn { AppleMap.answerForChecks = { _, _ in nil } }
        // And never touches the microphone.
        if TestMode.isOn { VoiceRecorder.microphoneForChecks = { FakeMicrophone() } }
        if ProcessInfo.processInfo.environment["RAVEN_SELFTEST"] != nil { SelfTest.runAndExit() }
        if ProcessInfo.processInfo.environment["RAVEN_UI"] != nil { Scenes.runAndExit() }
    }
}
#endif
