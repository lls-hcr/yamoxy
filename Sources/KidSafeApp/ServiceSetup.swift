import SwiftUI
import AppKit
import ServiceManagement
import KidSafeCore

/// Étapes du passage au service système, affichées dans la fenêtre « Protéger tous les comptes ».
enum SetupStep: Int, CaseIterable {
    /// macOS attend l'autorisation du parent dans Réglages Système.
    case approval
    /// Le service reprend les réglages de ce compte.
    case settings
    /// Le service télécharge et applique les listes ; l'ancien filtre continue pendant ce temps.
    case lists
    /// Le proxy du Mac passe sur le filtre du service, l'ancien filtre devient un relais.
    case handover
    case done

    var title: String { L("setup.step.\(self)") }
}

/// Un compte de personne sur ce Mac, tel que la fenêtre le présente.
struct MacAccount: Equatable, Identifiable {
    var name: String
    var fullName: String
    var isAdmin: Bool
    var isCurrent: Bool
    var id: String { name }

    /// Comptes de personnes de ce Mac, le compte courant en premier. Lit le répertoire : jamais sur le fil principal.
    nonisolated static func all() -> [MacAccount] {
        let me = NSUserName()
        return ([me] + AppModel.listOtherAccounts()).map { name in
            let uid = getpwnam(name).map(\.pointee.pw_uid)
            return MacAccount(name: name, fullName: AppModel.fullName(of: name),
                              isAdmin: uid.map { YamoxyService.isAdmin(uid: $0) } ?? false, isCurrent: name == me)
        }
    }
}

/// Comptes de ce Mac et ce que chacun a de Yamoxy : dans la fenêtre d'installation et dans les Réglages.
struct AccountsList: View {
    @EnvironmentObject var model: AppModel
    /// Dans les Réglages, avec le service : une case « Filtré » par compte.
    var editable = false
    /// Dans la fenêtre d'installation, avant que le service existe : le choix est gardé par l'app.
    var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.macAccounts.isEmpty { ProgressView().controlSize(.small) }
            ForEach(model.macAccounts) { account in
                HStack(spacing: 8) {
                    Image(systemName: account.isAdmin ? "person.badge.key" : "person").frame(width: 18)
                    Text(account.isCurrent ? L("setup.account.me", account.fullName) : account.fullName)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(L(account.isAdmin ? "setup.account.admin" : "setup.account.standard")).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize().layoutPriority(1)
                    if choosing {
                        Toggle(L("setup.account.filtered"),
                               isOn: Binding(get: { !model.setupUnfiltered.contains(account.name) },
                                             set: { model.setSetupFiltered(account.name, $0) })).accessibilityIdentifier("setup.account.filtered")
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("setup.account.filtered." + account.name)
                    } else if editable {
                        Toggle(L("setup.account.filtered"),
                               isOn: Binding(get: { !model.unfilteredAccounts.contains(account.name) },
                                             set: { model.setAccountFiltered(account.name, $0) })).accessibilityIdentifier("setup.account.filtered")
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("setup.account.filtered." + account.name)
                            .help(L("setup.account.filtered.help"))
                    }
                }
            }
        }
    }
}

/// Fenêtre « Protéger tous les comptes de ce Mac » : ce que fait le service en une phrase, les comptes
/// concernés, puis une seule ligne de progression pendant l'installation.
struct ServiceSetupView: View {
    @EnvironmentObject var model: AppModel
    var close: () -> Void = {}

    /// Étapes comptées dans la progression (la dernière, `done`, est l'arrivée).
    private var total: Int { SetupStep.allCases.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L(model.singleAccount ? "setup.title.single" : "setup.title")).font(.title3.weight(.semibold))
                    Text(L(model.singleAccount ? "setup.intro.single" : "setup.intro")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            GroupBox(L(model.singleAccount ? "setup.accounts.single" : "setup.accounts")) {
                // Plusieurs comptes : le parent choisit lesquels filtrer, avant l'installation comme après.
                AccountsList(editable: model.setupStep == .done && !model.singleAccount,
                             choosing: model.setupStep != .done && !model.singleAccount)
                    .disabled(model.setupStep != nil && model.setupStep != .done)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            status
            HStack {
                if model.setupStep == .approval {
                    Button(L("service.openSettings")) { SMAppService.openSystemSettingsLoginItems() }.accessibilityIdentifier("service.openSettings")
                }
                Spacer()
                switch model.setupStep {
                case nil:
                    Button(L("setup.later")) { close() }.accessibilityIdentifier("setup.later").keyboardShortcut(.cancelAction)
                    Button(L("service.offer.install")) { model.startServiceInstall() }.accessibilityIdentifier("service.offer.install")
                        .keyboardShortcut(.defaultAction).disabled(!model.canOfferService)
                case .done?:
                    // Des comptes d'enfants : la suite logique est de les régler, c'est le bouton principal.
                    if model.scopedAccounts.isEmpty {
                        Button(L("setup.close")) { close() }.accessibilityIdentifier("setup.close").keyboardShortcut(.defaultAction)
                    } else {
                        Button(L("setup.close")) { close() }.accessibilityIdentifier("setup.close").keyboardShortcut(.cancelAction)
                        Button(L("setup.accounts.settings")) { close(); model.openAccountSettings() }.accessibilityIdentifier("setup.accounts.settings")
                            .keyboardShortcut(.defaultAction)
                    }
                default:
                    if model.setupError != nil {
                        Button(L("setup.retry")) { model.retryServiceSetup() }.accessibilityIdentifier("setup.retry").keyboardShortcut(.defaultAction)
                    } else if model.setupStep == .approval {
                        // L'attente peut durer : la fenêtre se ferme sans l'interrompre.
                        Button(L("setup.later")) { close() }.accessibilityIdentifier("setup.later").keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// Une seule ligne d'état : la note avant d'installer, l'étape en cours, l'erreur ou la réussite.
    @ViewBuilder private var status: some View {
        if let error = model.setupError {
            Problem(text: error)
        } else {
            switch model.setupStep {
            case nil:
                VStack(alignment: .leading, spacing: 6) {
                    if !model.singleAccount {
                        Text(L("setup.choose.help")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(L("setup.note")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            case .done?:
                VStack(alignment: .leading, spacing: 6) {
                    Label(L(model.singleAccount ? "setup.step.done.single" : model.unfilteredAccounts.isEmpty ? "setup.step.done" : "setup.step.done.some"),
                          systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if !model.scopedAccounts.isEmpty {
                        Text(L("setup.done.next")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            case let step?:
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(step.rawValue) + 0.5, total: Double(total))
                    Text(L("setup.progress", step.rawValue + 1, total, step.title)).font(.callout)
                    if step == .approval {
                        Text(L("setup.step.approval.detail", LoginItemsPane.name)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// Dans le menu d'un compte administrateur en 0.9 : l'offre du service, bien visible sous l'état.
struct ServiceOfferCard: View {
    @EnvironmentObject var model: AppModel
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shield.lefthalf.filled").font(.title3).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(model.singleAccount ? "setup.title.single" : "setup.card.title")).font(.callout.weight(.semibold))
                    Text(model.serviceInstallNote ?? L(model.singleAccount ? "setup.card.text.single" : "setup.card.text")).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                if model.serviceInstallBusy { ProgressView().controlSize(.small) }
                else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
