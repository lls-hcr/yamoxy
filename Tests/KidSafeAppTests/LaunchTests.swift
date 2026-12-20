import AppKit
import Foundation
import Testing
@testable import KidSafeApp

/// Sur macOS 14, SwiftUI crée le délégué de l'app (et donc `AppModel`) avant que `NSApplication` existe :
/// `NSApp` vaut encore nil pendant `AppModel.init()`. Un processus de test est dans le même cas, ce qui
/// permet de le vérifier sur n'importe quelle version de macOS. Les 0.10.0 à 0.11.0 plantaient ici.
@Suite struct LaunchTests {
    @MainActor @Test func theModelStartsBeforeTheApplicationExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yamoxy-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Tout reste dans un dossier temporaire : ni le Yamoxy installé, ni ses réglages, ni le proxy du Mac.
        setenv("KIDSAFE_SUPPORT_DIR", dir.appendingPathComponent("support").path, 1)
        setenv("KIDSAFE_PRIVOXY_CONF", dir.appendingPathComponent("privoxy").path, 1)
        setenv("KIDSAFE_DEFAULTS_SUITE", "app.kidsafe.launch-tests", 1)
        setenv("KIDSAFE_ROLE", "legacy", 1)
        #expect(NSApp == nil, "le test ne vaut que si NSApplication n'existe pas encore")
        let model = AppModel()        // son init fait le premier passage de la minuterie (tick)
        model.relaunchIfReplaced()
        #expect(NSApp == nil)
    }
}
