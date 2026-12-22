import AppKit
import KidSafeCore
import SwiftUI

// Compte standard sur un Mac où le service système est installé : menu minimal et « Mode parent ».

// MARK: - Mode parent

extension AppModel {
    /// Saisie du mot de passe parent dans le compte de l'enfant.
    func enterParentMode() {
        guard child.reply?.hasPassword == true else { notice(L("child.noPassword")); return }
        while true {
            guard let pw = askSecret(title: L("child.parent.title"), message: L("child.parent.message"), ok: L("app.lock.unlock")) else { return }
            guard let r = child.send(.unlock(password: pw)) else { return }
            switch r.error {
            case nil:
                return
            case .throttled:
                let wait = max(1, Int((r.retryAfter ?? Date()).timeIntervalSinceNow.rounded(.up)))
                child.message = nil
                notice(L("child.throttled", wait))
                return
            default:
                child.message = nil
                NSSound.beep()
            }
        }
    }

    func leaveParentMode() { child.send(.lock) }

    /// Modifie les réglages du Mac depuis le mode parent (le service refuse si le mode a expiré).
    private func childMutate(_ change: (inout Catalog) -> Void) {
        guard var catalog = child.reply?.catalog else { child.message = L("child.expired"); child.refresh(); return }
        change(&catalog)
        child.send(.setCatalog(catalog))
    }

    func childPause(for seconds: TimeInterval) {
        childMutate { $0.filteringEnabled = false; $0.pausedUntil = Date().addingTimeInterval(seconds) }
    }

    func childResume() {
        childMutate { $0.filteringEnabled = true; $0.pausedUntil = nil }
    }

    func childAllowSite() {
        guard let input = askText(title: L("child.allow.title"), message: L("child.allow.message"), initial: "") else { return }
        var allowed: String?
        childMutate { allowed = $0.allow(userInput: input) }
        if let allowed {
            if child.message == nil { notice(L("child.allow.done", allowed)) }
        } else {
            notice(L("child.allow.bad"))
        }
    }
}

// MARK: - Menu minimal

struct ChildMenu: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var child: ServiceLink
    @StateObject private var panel = WindowRef()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChildHeader()
            if let message = child.message {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                if child.parentMode {
                    Label(L("child.parent.active"), systemImage: "lock.open")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6).padding(.bottom, 4)
                    if child.reply?.status?.filteringEnabled == false {
                        MenuRow(title: L("child.parent.resume"), symbol: "play.circle") { model.childResume() }.accessibilityIdentifier("child.parent.resume")
                    } else {
                        ChildPauseMenu().accessibilityIdentifier("app.pause.menu")
                    }
                    MenuRow(title: L("child.allow.menu"), symbol: "checkmark.shield") { panel.close(); model.childAllowSite() }.accessibilityIdentifier("child.allow.menu")
                    MenuRow(title: L("app.lock.lockNow"), symbol: "lock.fill") { model.leaveParentMode() }.accessibilityIdentifier("app.lock.lockNow")
                } else {
                    // Filtré par le Yamoxy d'un autre compte : le service n'y changerait rien, pas de mode parent.
                    MenuRow(title: L("child.parent.menu"), symbol: "lock") { panel.close(); model.enterParentMode() }.accessibilityIdentifier("child.parent.menu")
                        .disabled(!child.reachable || child.filteredByAccount)
                }
                MenuRow(title: L("guide.menu"), symbol: "book") { panel.close(); model.openGuide() }.accessibilityIdentifier("guide.menu")
                Text(model.versionLabel)
                    .font(.caption2).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(WindowReader(ref: panel))
        .onAppear { child.refresh() }
    }
}

struct ChildHeader: View {
    @EnvironmentObject var child: ServiceLink

    var body: some View {
        let state = child.protection
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(nsImage: GeckoShape.symbol(size: 28))
                    .renderingMode(.template)
                    .foregroundStyle(state.isProtected ? Color.green : state == .accountUnfiltered ? Color.secondary : Color.orange)
                VStack(alignment: .leading) {
                    Text(state.isProtected ? L("app.status.protected")
                         : state == .accountUnfiltered ? L("account.unfiltered.title") : L("app.status.notProtected")).font(.headline)
                    Text(child.filteredByAccount ? L("owner.managedBy", child.legacyName ?? "") : L("child.managed"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            switch state {
            case .protected:
                let social = child.blockedServices
                Label(social.isEmpty ? L("app.menu.noSocial") : L("app.menu.social", social.map(\.name).joined(separator: ", ")),
                      systemImage: "person.2")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            case .updating:
                Label(L("service.updating"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .protectedByAccount:
                Text(L("child.legacy")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .paused(let until):
                // Compte à rebours, rafraîchi chaque seconde.
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(L("app.menu.pausedUntil", formatDate(until, date: .omitted, time: .shortened),
                            remainingLabel(until.timeIntervalSince(ctx.date))), systemImage: "timer")
                        .font(.callout).foregroundStyle(.orange).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .off:
                Label(L("app.menu.paused"), systemImage: "pause.circle").font(.callout).foregroundStyle(.orange)
            case .accountUnfiltered:
                Label(L("account.unfiltered.child"), systemImage: "eye.slash")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .problem(.unreachable), .problem(.standby):
                Problem(text: L("child.problem.unreachable"))
            case .problem(.privoxyDown):
                Problem(text: L("child.problem.privoxy"))
            case .problem(.proxyNotSet):
                Problem(text: L("child.problem.proxy"))
            case .problem(.proxyNotApplied):
                Problem(text: L("child.problem.proxyIgnored"))
            }
        }
    }
}

struct ChildPauseMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            ForEach(Catalog.pauseChoices, id: \.self) { s in
                Button(L("app.pause.\(Int(s))")) { model.childPause(for: s) }
            }
        } label: {
            MenuLabel(title: L("app.pause.menu"), symbol: "timer")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 6)
    }
}
