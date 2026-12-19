import Foundation
import ServiceManagement
import KidSafeCore

/// Inscription du service système de Yamoxy auprès de macOS (`SMAppService.daemon`).
/// Le service est déclaré dans `Contents/Library/LaunchDaemons` de l'app ; macOS demande une seule
/// approbation (Réglages Système → Général → Ouverture), avec le mot de passe administrateur.
enum ServiceControl {
    static var daemon: SMAppService { SMAppService.daemon(plistName: YamoxyService.plistName) }

    static func describe(_ s: SMAppService.Status) -> String {
        switch s {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    /// `register`, `unregister`, `status` ou `settings` (ouvre Réglages Système → Ouverture).
    static func run(_ cmd: String) -> String {
        let d = daemon
        var lines = ["before: \(describe(d.status))"]
        do {
            switch cmd {
            case "register": try d.register()
            case "unregister": try d.unregister()
            case "settings": SMAppService.openSystemSettingsLoginItems()
            default: break
            }
        } catch {
            lines.append("error: \(error.localizedDescription) (\((error as NSError).code))")
        }
        lines.append("after: \(describe(d.status))")
        if let st = YamoxyService.readStatus() {
            lines.append("service: pid \(st.pid), port \(st.port), privoxy \(st.privoxyListening ? "up" : "down"), restarts \(st.privoxyRestarts)")
        }
        return lines.joined(separator: "\n")
    }
}
