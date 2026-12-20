import SwiftUI
import ReichiSyncCore

struct MainWindow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if !model.isReady {
                VStack(spacing: 16) {
                    BrandMark(size: 56)
                    ProgressView()
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let storeError = model.storeError {
                EmptyState(title: "Datenbank nicht verfügbar", message: storeError)
            } else if model.needsSetup {
                SetupAssistantView()
            } else {
                HStack(spacing: 0) {
                    Sidebar()
                    Rectangle()
                        .fill(Theme.line)
                        .frame(width: 1)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Theme.background)
        .tint(Theme.accent)
        .onAppear { model.openSettingsHandler = { openSettings() } }
        .alert("Hinweis", isPresented: Binding(get: { model.presentedError != nil }, set: { if !$0 { model.presentedError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.presentedError ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selectedSection {
        case .overview: OverviewView()
        case .activity: ActivityView()
        case .conflicts: ConflictsView()
        case .shares: SharesView()
        }
    }
}

// MARK: - Seitenleiste

private struct Sidebar: View {
    @EnvironmentObject private var model: AppModel

    /// Freigaben gibt es nur bei Cloudreve-Verbindungen.
    private var sections: [AppModel.Section] {
        AppModel.Section.allCases.filter { $0 != .shares || model.isCloudreveAccount }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandWordmark()
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 22)

            VStack(spacing: 2) {
                ForEach(sections) { section in
                    Button {
                        model.selectedSection = section
                    } label: {
                        SidebarRow(section: section, selected: model.selectedSection == section, badge: badge(for: section))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selectedSection == section ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            VStack(alignment: .leading, spacing: 10) {
                if model.isCloudreveAccount {
                    HStack(spacing: 6) {
                        StatusDot(color: model.liveUpdatesActive ? Theme.ok : Theme.inkTertiary, size: 6)
                        Text(model.liveUpdatesActive ? "LIVE VERBUNDEN" : "ABFRAGE IM INTERVALL")
                            .font(Theme.mono(9.5, weight: .medium))
                            .tracking(1)
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let account = model.account {
                    Text(account.cloudreveEmail ?? account.username)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button {
                    model.showSettings()
                } label: {
                    Label("Einstellungen", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
                .padding(.leading, -10)
            }
            .padding(16)
        }
        .frame(width: 210)
        .background(Theme.panel)
    }

    private func badge(for section: AppModel.Section) -> Int? {
        switch section {
        case .overview:
            return model.status.pendingDeletions > 0 ? model.status.pendingDeletions : nil
        case .conflicts:
            return model.status.openConflicts > 0 ? model.status.openConflicts : nil
        case .activity:
            let failed = model.transfers.filter { $0.state == .failed }.count
            return failed > 0 ? failed : nil
        case .shares:
            return nil
        }
    }
}

private struct SidebarRow: View {
    let section: AppModel.Section
    let selected: Bool
    let badge: Int?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(selected ? Theme.accent : Color.clear)
                .frame(width: 2, height: 16)
            Image(systemName: section.symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(selected ? Theme.accent : Theme.inkTertiary)
            Text(section.title)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.ink : Theme.inkSecondary)
            Spacer()
            if let badge {
                Text("\(badge)")
                    .font(Theme.mono(10, weight: .bold))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.warning, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .accessibilityLabel("\(badge) offen")
            }
        }
        .padding(.vertical, 7)
        .padding(.trailing, 10)
        .background(selected || hovering ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Einheitlicher Seitenrahmen: Kicker, Überschrift, Inhalt.
struct Page<Trailing: View, Content: View>: View {
    let kicker: String
    let title: String
    var scrolls = true
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Kicker(kicker)
                    BrandHeadline(title)
                }
                Spacer()
                trailing()
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
            .padding(.bottom, 18)
            if scrolls {
                ScrollView {
                    content()
                        .padding(.horizontal, 28)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

// MARK: - Status

struct OverviewView: View {
    @ObservedObject private var clock = RelativeClock.shared
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let _ = clock.now
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                StatusHero(status: model.status, kicker: "Deine Dateien. Mein Server.", size: 34)

                HStack(spacing: 10) {
                    Button {
                        model.syncNow()
                    } label: {
                        Label("Jetzt abgleichen", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(BrandButtonStyle(kind: .primary))
                    .disabled(model.status.isRunning || model.status.pauseReason == .user)
                    Button {
                        model.openLocalFolder()
                    } label: {
                        Label("Ordner öffnen", systemImage: "folder")
                    }
                    .buttonStyle(BrandButtonStyle())
                    Button {
                        model.togglePause()
                    } label: {
                        Label(model.status.isPaused ? "Fortsetzen" : "Pausieren", systemImage: model.status.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(BrandButtonStyle())
                    .disabled(model.status.pauseReason == .localRootMissing)
                }

                if model.status.pauseReason == .authenticationRequired || (model.isCloudreveAccount && !model.cloudreveSignedIn) {
                    AttentionCard(symbol: "person.crop.circle.badge.exclamationmark", title: "Deine Anmeldung ist abgelaufen",
                                  message: "Melde dich neu an, damit der Abgleich weiterläuft. Deine Dateien auf dem Mac bleiben, wie sie sind.") {
                        Button("Neu anmelden") { model.showSettings() }
                            .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                    }
                } else if let issue = model.status.lastIssue,
                          model.status.health == .attention || model.status.health == .paused || model.status.health == .offline {
                    IssueCard(issue: issue)
                }

                if model.status.pendingDeletions > 0 {
                    DeletionConfirmationCard()
                }

                HStack(spacing: 10) {
                    MetricTile(title: "Ausstehend", value: "\(model.status.pendingCount)",
                               tint: model.status.pendingCount == 0 ? Theme.ink : Theme.accent)
                    MetricTile(title: "Konflikte", value: "\(model.status.openConflicts)",
                               tint: model.status.openConflicts == 0 ? Theme.ink : Theme.warning)
                    MetricTile(title: "Letzter Abgleich", value: Formatters.short(model.status.lastSuccessfulSync))
                }

                if !model.status.activeTransfers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Kicker("Gerade")
                        VStack(spacing: 0) {
                            ForEach(model.status.activeTransfers) { transfer in
                                TransferRow(transfer: transfer, compact: true)
                            }
                        }
                        .card(padding: 4)
                    }
                }

                if let account = model.account {
                    VStack(alignment: .leading, spacing: 8) {
                        Kicker("Verbindung")
                        VStack(alignment: .leading, spacing: 8) {
                            if account.isCloudreve {
                                InfoRow(label: "Konto", value: account.cloudreveEmail ?? account.username)
                                InfoRow(label: "Server", value: account.cloudreveSiteURL?.host ?? "–")
                                InfoRow(label: "Ordner dort", value: remoteFolderTitle(account))
                            } else {
                                InfoRow(label: "Konto", value: account.username)
                                InfoRow(label: "Server", value: account.serverURL.absoluteString, monospaced: true)
                            }
                            InfoRow(label: "Ordner hier", value: account.localRootPath, monospaced: true)
                        }
                        .card()
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func remoteFolderTitle(_ account: AccountConfiguration) -> String {
        let path = CloudreveURI.folderPath(from: account.davAccountURI ?? "cloudreve://my/")
        return path == "/" || path.isEmpty ? "Alle Dateien" : path
    }
}

struct IssueCard: View {
    @EnvironmentObject private var model: AppModel
    let issue: SyncIssue

    var body: some View {
        AttentionCard(symbol: "exclamationmark.circle", title: issue.message, message: detailLine) {
            if let title = issue.action.title, issue.action != .retry {
                Button(title) { perform(issue.action) }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
            }
            Button("Erneut versuchen") { model.syncNow() }
                .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                .disabled(model.status.isRunning)
        }
    }

    private var detailLine: String {
        var parts = [Formatters.dateTime(issue.date)]
        if let detail = issue.detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }

    private func perform(_ action: SuggestedAction) {
        switch action {
        case .checkCredentials, .checkServer: model.showSettings()
        case .resolveConflict: model.selectedSection = .conflicts
        case .freeDiskSpace: model.openLocalFolder()
        case .retry: model.syncNow()
        case .renameFile: model.selectedSection = .activity
        case .none: break
        }
    }
}

/// Vorschau und Bestätigung zurückgehaltener Löschungen.
struct DeletionConfirmationCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(model.pendingDeletions.count) Löschungen warten auf dich")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(explanation)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DisclosureGroup("Betroffene Einträge", isExpanded: $showPreview) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(model.pendingDeletions) { deletion in
                            HStack(spacing: 8) {
                                Image(systemName: deletion.kind == .directory ? "folder" : "doc")
                                    .foregroundStyle(Theme.inkTertiary)
                                    .frame(width: 16)
                                Text(deletion.path)
                                    .font(Theme.mono(11.5))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(deletion.side == .local ? "AUF DEM MAC" : "AUF DEM SERVER")
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.inkTertiary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxHeight: 200)
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.inkSecondary)
            HStack(spacing: 8) {
                Button("Alles behalten") { model.discardDeletions() }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                    .keyboardShortcut(.defaultAction)
                Button("Löschen") { model.confirmDeletions() }
                    .buttonStyle(BrandButtonStyle(kind: .danger, compact: true))
            }
        }
        .card(padding: 12, accent: Theme.warning)
    }

    private var explanation: String {
        if model.isCloudreveAccount {
            return "Ungewöhnlich viele Einträge würden entfernt. Es passiert nichts, bis du zustimmst. Gelöschtes landet im Papierkorb – auf dem Mac und in reichi.cloud."
        }
        return "Ungewöhnlich viele Einträge würden entfernt. Es passiert nichts, bis du zustimmst. Auf dem Mac landet Gelöschtes im Papierkorb; auf dem Server hängt eine Wiederherstellung vom Server ab."
    }
}

// MARK: - Aktivität

struct ActivityView: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Alle", running = "Aktiv", failed = "Fehler", skipped = "Zurückgestellt"
        var id: String { rawValue }
    }

    private var filtered: [TransferRecord] {
        switch filter {
        case .all: return model.transfers
        case .running: return model.transfers.filter { $0.state == .running || $0.state == .queued }
        case .failed: return model.transfers.filter { $0.state == .failed }
        case .skipped: return model.transfers.filter { $0.state == .skipped }
        }
    }

    private var hasFailures: Bool {
        model.transfers.contains { $0.state == .failed }
    }

    var body: some View {
        Page(kicker: "Aktivität", title: "Was passiert ist", scrolls: false) {
            if hasFailures {
                Button("Fehlgeschlagene wiederholen") { model.retryFailed() }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                    .disabled(model.status.isRunning)
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ForEach(Filter.allCases) { item in
                        Button(item.rawValue) { filter = item }
                            .buttonStyle(ChipButtonStyle(selected: filter == item))
                            .accessibilityAddTraits(filter == item ? [.isSelected] : [])
                    }
                    Spacer()
                    if !model.queue.isEmpty {
                        Text("\(model.queue.count) IN DER WARTESCHLANGE · \(Formatters.bytes.string(fromByteCount: model.queue.reduce(0) { $0 + $1.size }))")
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
                Rectangle().fill(Theme.line).frame(height: 1)
                if filtered.isEmpty {
                    EmptyState(title: "Noch nichts", message: filter == .all
                               ? "Sobald Dateien übertragen werden, erscheinen sie hier."
                               : "In dieser Auswahl gibt es keine Einträge.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered) { transfer in
                                TransferRow(transfer: transfer)
                                    .contextMenu {
                                        Button("Im Finder zeigen") { model.reveal(path: transfer.path) }
                                        if model.isCloudreveAccount {
                                            Button("Link teilen …") { model.requestShare(forRelativePath: transfer.path) }
                                        }
                                    }
                                Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 56)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }
        .task { await model.refreshLists() }
    }
}

/// Auswahl-Chip für Filter.
struct ChipButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.mono(10.5, weight: .medium))
            .textCase(.uppercase)
            .tracking(0.8)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Theme.onAccent : Theme.inkSecondary)
            .background(selected ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(selected ? Color.clear : Theme.line, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct TransferRow: View {
    @ObservedObject private var clock = RelativeClock.shared
    @EnvironmentObject private var model: AppModel
    let transfer: TransferRecord
    var compact = false

    var body: some View {
        let _ = clock.now
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: transfer.direction.symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(transfer.state.tint)
                .frame(width: 26, height: 26)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .accessibilityLabel(transfer.direction.title)
            VStack(alignment: .leading, spacing: 3) {
                Text(RelativePath.name(of: transfer.path))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if transfer.state == .running, transfer.bytesTotal > 0 {
                    BrandProgressBar(fraction: Double(transfer.bytesDone) / Double(transfer.bytesTotal))
                        .frame(maxWidth: 260)
                        .padding(.top, 2)
                }
                if !compact, let message = transfer.errorMessage {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(transfer.state == .failed ? Theme.danger : Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = transfer.errorDetail {
                        Text(detail)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.inkTertiary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                    if let action = transfer.suggestedAction, let title = action.title {
                        Button(title) { perform(action) }
                            .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                            .padding(.top, 2)
                    }
                }
            }
            Spacer(minLength: 8)
            Text(trailing)
                .font(Theme.mono(10))
                .foregroundStyle(transfer.state == .failed ? Theme.danger : Theme.inkTertiary)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
    }

    private var subtitle: String {
        var parts: [String] = []
        let folder = RelativePath.parent(of: transfer.path) ?? ""
        if !folder.isEmpty { parts.append(folder) }
        parts.append(transfer.direction.title)
        if transfer.bytesTotal > 0 {
            parts.append(Formatters.bytes.string(fromByteCount: transfer.bytesTotal))
        }
        return parts.joined(separator: " · ")
    }

    private var trailing: String {
        switch transfer.state {
        case .succeeded: return Formatters.short(transfer.finishedAt ?? transfer.startedAt)
        default: return transfer.state.title.uppercased()
        }
    }

    private func perform(_ action: SuggestedAction) {
        switch action {
        case .retry: model.syncNow()
        case .checkCredentials, .checkServer: model.showSettings()
        case .freeDiskSpace: model.openLocalFolder()
        case .resolveConflict: model.selectedSection = .conflicts
        case .renameFile: model.reveal(path: transfer.path)
        case .none: break
        }
    }
}

// MARK: - Konflikte

struct ConflictsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Page(kicker: "Konflikte", title: model.conflicts.isEmpty ? "Nichts zu entscheiden" : "Du entscheidest", scrolls: !model.conflicts.isEmpty) {
            EmptyView()
        } content: {
            if model.conflicts.isEmpty {
                EmptyState(title: "Keine Konflikte",
                           message: "Wird eine Datei an zwei Orten gleichzeitig geändert, landet sie hier. Beide Versionen bleiben erhalten, bis du entscheidest.")
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(model.conflicts) { conflict in
                        ConflictRow(conflict: conflict)
                    }
                }
            }
        }
        .task { await model.refreshLists() }
    }
}

struct ConflictRow: View {
    @EnvironmentObject private var model: AppModel
    let conflict: ConflictRecord
    @State private var confirmUseLocal = false
    @State private var confirmUseRemote = false
    @State private var confirmDeletion = false

    private var isDeletionConflict: Bool {
        conflict.reason == .modifiedLocallyDeletedRemotely || conflict.reason == .deletedLocallyModifiedRemotely
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(conflict.path)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(conflict.reason.title) · \(Formatters.dateTime(conflict.detectedAt))".uppercased())
                    .font(Theme.mono(10))
                    .tracking(0.6)
                    .foregroundStyle(Theme.warning)
            }
            Text(conflict.reason.explanation)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                versionBox(title: "Auf diesem Mac", size: conflict.localSize, modified: conflict.localModified,
                           path: conflict.conflictCopyPath, note: conflict.conflictCopyPath.map { "Gesichert als „\(RelativePath.name(of: $0))“" })
                versionBox(title: "Auf dem Server", size: conflict.remoteSize, modified: conflict.remoteModified,
                           path: conflict.path, note: "Liegt unter dem ursprünglichen Namen")
            }

            HStack(spacing: 8) {
                if isDeletionConflict {
                    Button("Datei behalten") { model.resolve(conflict, with: .keepBoth) }
                        .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                    Button("Trotzdem löschen") { confirmDeletion = true }
                        .buttonStyle(BrandButtonStyle(kind: .danger, compact: true))
                        .confirmationDialog("Datei wirklich löschen?", isPresented: $confirmDeletion) {
                            Button("Löschen", role: .destructive) { model.resolve(conflict, with: .applyDeletion) }
                            Button("Abbrechen", role: .cancel) {}
                        } message: {
                            Text("Die erhaltene Datei wandert auf dem Mac in den Papierkorb. Beim nächsten Abgleich wird sie auch auf dem Server entfernt.")
                        }
                } else {
                    Button("Beide behalten") { model.resolve(conflict, with: .keepBoth) }
                        .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                        .help("Beide Dateien bleiben bestehen; der Konflikt ist damit erledigt.")
                    Button("Meine Version") { confirmUseLocal = true }
                        .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                        .help("Deine Version vom Mac ersetzt die Datei unter dem ursprünglichen Namen.")
                        .disabled(conflict.conflictCopyPath == nil || conflict.reason == .kindMismatch)
                        .confirmationDialog("Deine Version verwenden?", isPresented: $confirmUseLocal) {
                            Button("Meine Version verwenden") { model.resolve(conflict, with: .useLocal) }
                            Button("Abbrechen", role: .cancel) {}
                        } message: {
                            Text("Die Serverversion wandert auf dem Mac in den Papierkorb und wird auf dem Server durch deine Version ersetzt.")
                        }
                    Button("Serverversion") { confirmUseRemote = true }
                        .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                        .help("Die Konfliktkopie wandert in den Papierkorb; die Serverversion bleibt.")
                        .disabled(conflict.conflictCopyPath == nil || (conflict.reason == .kindMismatch && conflict.kind == .directory))
                        .confirmationDialog("Serverversion verwenden?", isPresented: $confirmUseRemote) {
                            Button("Serverversion verwenden") { model.resolve(conflict, with: .useRemote) }
                            Button("Abbrechen", role: .cancel) {}
                        } message: {
                            Text("Deine Konfliktkopie wandert auf dem Mac in den Papierkorb und wird beim nächsten Abgleich vom Server entfernt.")
                        }
                }
                Spacer()
                Button("Im Finder zeigen") { model.reveal(path: conflict.path) }
                    .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
            }
        }
        .card(padding: 16, accent: Theme.warning)
    }

    private func versionBox(title: String, size: Int64?, modified: Double?, path: String?, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(Theme.mono(10, weight: .medium))
                .tracking(1)
                .foregroundStyle(Theme.inkTertiary)
            Text(Formatters.dateTime(modified))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink)
            if let size {
                Text(Formatters.bytes.string(fromByteCount: size))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSecondary)
            }
            if let note {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let path {
                Button("Zeigen") { model.reveal(path: path) }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                    .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
