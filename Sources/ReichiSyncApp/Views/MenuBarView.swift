import SwiftUI
import ReichiSyncCore

/// Fenster unter dem Menüleistensymbol: Zustand, offene Entscheidungen, zuletzt
/// übertragene Dateien und die wichtigsten Aktionen.
struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: 14) {
                if model.needsSetup {
                    StatusHero(status: model.status, kicker: "Willkommen", size: 21)
                    Button("Einrichtung starten") { open(.overview) }
                        .buttonStyle(BrandButtonStyle(kind: .primary))
                } else {
                    StatusHero(status: model.status, size: 21)
                    attention
                    recent
                }
            }
            .padding(16)
            if !model.needsSetup {
                Divider().overlay(Theme.line)
                footer
            }
        }
        .frame(width: 340)
        .background(Theme.background)
        .tint(Theme.accent)
        .onAppear { model.openSettingsHandler = { openSettings() } }
    }

    // MARK: Kopf

    private var header: some View {
        HStack(spacing: 8) {
            BrandWordmark(markSize: 22, fontSize: 15)
            Spacer()
            if model.isCloudreveAccount && !model.needsSetup {
                HStack(spacing: 5) {
                    StatusDot(color: model.liveUpdatesActive ? Theme.ok : Theme.inkTertiary, size: 6)
                    Text(model.liveUpdatesActive ? "LIVE" : "INTERVALL")
                        .font(Theme.mono(9.5, weight: .medium))
                        .tracking(1)
                        .foregroundStyle(Theme.inkTertiary)
                }
                .help(model.liveUpdatesActive
                      ? "Der Server meldet Änderungen sofort."
                      : "Der Server wird regelmäßig nach Änderungen gefragt.")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.liveUpdatesActive ? "Live verbunden" : "Regelmäßige Abfrage")
            }
            Menu {
                Button("Fenster öffnen") { open(model.selectedSection) }
                if model.isCloudreveAccount {
                    Button("reichi.cloud im Browser öffnen") { model.openWebsite() }
                }
                Divider()
                Button("Einstellungen …") { model.showSettings() }
                Divider()
                Button("reichi Sync beenden") { model.quit() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Weitere Aktionen")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Entscheidungen

    @ViewBuilder
    private var attention: some View {
        if model.status.pauseReason == .authenticationRequired || (model.isCloudreveAccount && !model.cloudreveSignedIn) {
            AttentionCard(symbol: "person.crop.circle.badge.exclamationmark", title: "Deine Anmeldung ist abgelaufen",
                          message: "Melde dich neu an, damit der Abgleich weiterläuft.") {
                Button("Neu anmelden") { model.showSettings() }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
            }
        }
        if model.status.pendingDeletions > 0 {
            AttentionCard(symbol: "trash", title: "\(model.status.pendingDeletions) Löschungen warten auf dich",
                          message: "Es wird nichts gelöscht, bis du zustimmst.") {
                Button("Ansehen") { open(.overview) }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
            }
        }
        if model.status.openConflicts > 0 {
            AttentionCard(symbol: "arrow.triangle.branch",
                          title: model.status.openConflicts == 1 ? "1 Datei wurde an zwei Orten geändert" : "\(model.status.openConflicts) Dateien wurden an zwei Orten geändert",
                          message: "Beide Versionen sind gesichert.") {
                Button("Entscheiden") { open(.conflicts) }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
            }
        }
        if failedCount > 0 {
            AttentionCard(symbol: "exclamationmark.triangle",
                          title: failedCount == 1 ? "1 Übertragung ist fehlgeschlagen" : "\(failedCount) Übertragungen sind fehlgeschlagen",
                          message: nil, tint: Theme.danger) {
                Button("Erneut versuchen") { model.retryFailed() }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                Button("Details") { open(.activity) }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
            }
        }
    }

    private var failedCount: Int {
        model.transfers.filter { $0.state == .failed }.count
    }

    // MARK: Zuletzt

    private var recentTransfers: [TransferRecord] {
        let active = model.status.activeTransfers
        let activeIDs = Set(active.map(\.id))
        let finished = model.transfers.filter { $0.state == .succeeded && !activeIDs.contains($0.id) }
        return Array((active + finished).prefix(5))
    }

    @ViewBuilder
    private var recent: some View {
        if !recentTransfers.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Kicker(model.status.activeTransfers.isEmpty ? "Zuletzt" : "Gerade")
                VStack(spacing: 0) {
                    ForEach(recentTransfers) { transfer in
                        Button {
                            model.reveal(path: transfer.path)
                        } label: {
                            RecentRow(transfer: transfer)
                        }
                        .buttonStyle(RowButtonStyle())
                        .help("Im Finder zeigen")
                    }
                }
            }
        }
    }

    // MARK: Fuß

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                model.openLocalFolder()
            } label: {
                Label("Ordner öffnen", systemImage: "folder")
            }
            .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))

            if model.isCloudreveAccount {
                Button {
                    if let path = model.chooseItemToShare() { model.requestShare(forRelativePath: path) }
                } label: {
                    Label("Teilen", systemImage: "link")
                }
                .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                .disabled(!model.cloudreveSignedIn)
            }

            Spacer()

            Button {
                model.togglePause()
            } label: {
                Image(systemName: model.status.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 14, height: 16)
            }
            .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
            .disabled(model.status.pauseReason == .localRootMissing)
            .help(model.status.isPaused ? "Abgleich fortsetzen" : "Abgleich pausieren")
            .accessibilityLabel(model.status.isPaused ? "Abgleich fortsetzen" : "Abgleich pausieren")

            Button {
                model.syncNow()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .frame(width: 14, height: 16)
            }
            .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
            .disabled(model.status.isRunning || model.status.pauseReason == .user)
            .help("Jetzt abgleichen")
            .accessibilityLabel("Jetzt abgleichen")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func open(_ section: AppModel.Section) {
        model.selectedSection = section
        openWindow(id: "main")
        model.showMainWindow()
    }
}

/// Zeile einer zuletzt übertragenen Datei.
private struct RecentRow: View {
    @ObservedObject private var clock = RelativeClock.shared
    let transfer: TransferRecord

    var body: some View {
        let _ = clock.now
        HStack(spacing: 10) {
            Image(systemName: transfer.direction.symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(transfer.state == .running ? Theme.accent : Theme.inkTertiary)
                .frame(width: 16)
                .accessibilityLabel(transfer.direction.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(RelativePath.name(of: transfer.path))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if transfer.state == .running, transfer.bytesTotal > 0 {
                    BrandProgressBar(fraction: Double(transfer.bytesDone) / Double(transfer.bytesTotal))
                }
            }
            Spacer(minLength: 8)
            Text(trailing)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.inkTertiary)
                .lineLimit(1)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    private var trailing: String {
        switch transfer.state {
        case .running, .queued:
            return transfer.bytesTotal > 0 ? Formatters.bytes.string(fromByteCount: transfer.bytesTotal) : "läuft"
        default:
            return Formatters.short(transfer.finishedAt ?? transfer.startedAt)
        }
    }
}

/// Zeilen, die beim Überfahren hervorgehoben werden.
struct RowButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovering || configuration.isPressed ? Theme.raised : Color.clear,
                        in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .onHover { hovering = $0 }
    }
}
