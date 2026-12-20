import SwiftUI
import ReichiSyncCore

// MARK: - Zustandstexte

extension SyncStatus {
    /// Kurze Überschrift im Markenton (ohne Schlusspunkt – den setzt `BrandHeadline`).
    var brandHeadline: String {
        switch health {
        case .synced: return "Alles synchron"
        case .syncing: return "Wird abgeglichen"
        case .offline: return "Server nicht erreichbar"
        case .paused:
            switch pauseReason {
            case .localRootMissing: return "Ordner nicht gefunden"
            case .diskFull: return "Speicher voll"
            case .authenticationRequired: return "Bitte neu anmelden"
            default: return "Pausiert"
            }
        case .conflicts: return openConflicts == 1 ? "1 Konflikt offen" : "\(openConflicts) Konflikte offen"
        case .attention: return pendingDeletions > 0 ? "Löschen bestätigen" : "Bitte kurz prüfen"
        case .setupRequired: return "Noch nicht eingerichtet"
        }
    }

    /// Ein Satz, der den Zustand erklärt und sagt, was als Nächstes passiert.
    @MainActor
    var brandDetail: String? {
        switch health {
        case .synced:
            return "Letzter Abgleich \(Formatters.relative(lastSuccessfulSync))."
        case .syncing:
            if totalCount > 0 {
                var text = "\(completedCount) von \(totalCount) erledigt"
                if bytesTotal > 0 {
                    text += " · \(Formatters.bytes.string(fromByteCount: bytesDone)) von \(Formatters.bytes.string(fromByteCount: bytesTotal))"
                }
                return text
            }
            return currentStep
        case .offline:
            if let retry = nextRetry {
                return "Deine Dateien bleiben auf dem Mac verfügbar. Nächster Versuch \(Formatters.relative(retry))."
            }
            return "Deine Dateien bleiben auf dem Mac verfügbar. Der Abgleich läuft von selbst weiter."
        case .paused:
            return lastIssue?.message ?? "Änderungen werden gesammelt und nach dem Fortsetzen übertragen."
        case .conflicts:
            return "Beide Versionen sind gesichert. Entscheide, welche bleiben soll."
        case .attention:
            if pendingDeletions > 0 {
                return "\(pendingDeletions) Einträge würden gelöscht. Es passiert nichts, bis du zustimmst."
            }
            if pendingCount > 0 && lastIssue == nil {
                return "\(pendingCount) Übertragungen stehen noch aus."
            }
            return lastIssue?.message
        case .setupRequired:
            return "Melde dich an, um deine Dateien auf diesen Mac zu holen."
        }
    }
}

// MARK: - Zustandskopf

/// Kicker, Überschrift, Erklärung und Fortschritt.
struct StatusHero: View {
    @ObservedObject private var clock = RelativeClock.shared
    let status: SyncStatus
    var kicker = "Status"
    var size: CGFloat = 28

    var body: some View {
        let _ = clock.now
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Kicker(kicker)
                StatusDot(color: status.health.tint, size: 7)
            }
            BrandHeadline(status.brandHeadline, size: size)
            if let detail = status.brandDetail {
                Text(detail)
                    .font(.system(size: size > 22 ? 14 : 12.5))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if status.health == .syncing {
                if let fraction = status.progressFraction {
                    BrandProgressBar(fraction: fraction)
                        .padding(.top, 4)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                        .padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(status.accessibilityDescription)
    }
}

/// Eine Zeile „Bezeichnung – Wert“.
struct InfoRow: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased())
                .font(Theme.mono(10, weight: .medium))
                .tracking(1)
                .foregroundStyle(Theme.inkTertiary)
                .frame(width: 130, alignment: .leading)
            Text(value)
                .font(monospaced ? Theme.mono(12) : .system(size: 13))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}

/// Kennzahl für die Statusseite.
struct MetricTile: View {
    let title: String
    let value: String
    var tint: Color = Theme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(Theme.mono(10, weight: .medium))
                .tracking(1)
                .foregroundStyle(Theme.inkTertiary)
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .card(padding: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
}

/// Hinweis, der eine Entscheidung oder Handlung braucht.
struct AttentionCard<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String?
    var tint: Color = Theme.warning
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    actions()
                }
                .padding(.top, 2)
            }
        }
        .card(padding: 12, accent: tint)
    }
}

/// Technische Details und Protokoll (Einstellungen › Erweitert).
struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = model.status.lastIssue, let detail = issue.detail {
                InfoRow(label: "Letzter Fehler", value: detail, monospaced: true)
            }
            if let caps = model.status.capabilities {
                InfoRow(label: "Server", value: caps.serverSoftware ?? (model.isCloudreveAccount ? "Cloudreve" : "unbekannt"))
                InfoRow(label: "Papierkorb", value: caps.likelyHasServerTrash ? "vorhanden – Gelöschtes lässt sich wiederherstellen" : "unbekannt")
            }
            if model.isCloudreveAccount {
                InfoRow(label: "Änderungen", value: model.liveUpdatesActive ? "sofort (Live-Verbindung)" : "regelmäßige Abfrage")
            }
            InfoRow(label: "Datenbank", value: AppPaths.database.path, monospaced: true)
            InfoRow(label: "Protokoll", value: AppPaths.logFile.path, monospaced: true)
            InfoRow(label: "Sicherungen", value: AppPaths.recovery.path, monospaced: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.logEntries.suffix(200).reversed()) { entry in
                        Text("\(entry.date.formatted(date: .omitted, time: .standard)) [\(entry.level.rawValue)] \(entry.category): \(entry.message)")
                            .font(Theme.mono(10.5))
                            .foregroundStyle(entry.level >= .warning ? Theme.warning : Theme.inkSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
            .frame(height: 170)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            HStack {
                Button("Protokoll im Finder zeigen") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.logFile])
                }
                Button("Sicherungen öffnen") {
                    try? FileManager.default.createDirectory(at: AppPaths.recovery, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(AppPaths.recovery)
                }
            }
            .controlSize(.small)
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

extension TransferDirection {
    var symbol: String {
        switch self {
        case .upload: return "arrow.up"
        case .download: return "arrow.down"
        case .remoteDelete: return "trash"
        case .localDelete: return "trash"
        case .remoteMove, .localMove: return "arrow.turn.down.right"
        case .mkdirLocal, .mkdirRemote: return "folder.badge.plus"
        }
    }

    var title: String {
        switch self {
        case .upload: return "Hochladen"
        case .download: return "Herunterladen"
        case .remoteDelete: return "Auf dem Server löschen"
        case .localDelete: return "Lokal entfernen"
        case .remoteMove: return "Auf dem Server umbenennen"
        case .localMove: return "Lokal umbenennen"
        case .mkdirLocal: return "Ordner lokal anlegen"
        case .mkdirRemote: return "Ordner auf dem Server anlegen"
        }
    }
}

extension TransferState {
    var title: String {
        switch self {
        case .queued: return "Wartet"
        case .running: return "Läuft"
        case .succeeded: return "Erledigt"
        case .failed: return "Fehlgeschlagen"
        case .skipped: return "Zurückgestellt"
        case .cancelled: return "Abgebrochen"
        }
    }

    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .running: return "arrow.triangle.2.circlepath"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .skipped: return "arrow.uturn.forward.circle"
        case .cancelled: return "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .queued, .running: return Theme.accent
        case .succeeded: return Theme.ok
        case .failed: return Theme.danger
        case .skipped, .cancelled: return Theme.inkTertiary
        }
    }
}

extension SuggestedAction {
    var title: String? {
        switch self {
        case .retry: return "Erneut versuchen"
        case .checkCredentials: return "Anmeldung prüfen"
        case .checkServer: return "Verbindung prüfen"
        case .freeDiskSpace: return "Speicherplatz freigeben"
        case .resolveConflict: return "Konflikt lösen"
        case .renameFile: return "Im Finder zeigen"
        case .none: return nil
        }
    }
}

extension ConflictReason {
    var title: String {
        switch self {
        case .bothModified: return "Auf beiden Seiten geändert"
        case .deletedLocallyModifiedRemotely: return "Lokal gelöscht, auf dem Server geändert"
        case .modifiedLocallyDeletedRemotely: return "Lokal geändert, auf dem Server gelöscht"
        case .kindMismatch: return "Datei und Ordner mit gleichem Namen"
        case .initialMergeDiffers: return "Beim ersten Abgleich unterschiedlich"
        }
    }

    var explanation: String {
        switch self {
        case .bothModified:
            return "Die Datei wurde seit dem letzten gemeinsamen Stand sowohl auf diesem Mac als auch auf dem Server geändert. Die Serverversion liegt unter dem ursprünglichen Namen, deine lokale Version wurde als Konfliktkopie gesichert. Beide Versionen sind auf beiden Seiten vorhanden."
        case .deletedLocallyModifiedRemotely:
            return "Du hast die Datei lokal gelöscht, während sie auf dem Server geändert wurde. Die geänderte Serverversion wurde wiederhergestellt, damit nichts verloren geht."
        case .modifiedLocallyDeletedRemotely:
            return "Die Datei wurde auf dem Server gelöscht, während du sie lokal geändert hast. Deine Version wurde erhalten und wieder hochgeladen."
        case .kindMismatch:
            return "An derselben Stelle liegt auf einer Seite eine Datei und auf der anderen ein Ordner. Die lokale Version wurde als Konfliktkopie gesichert, die Serverversion übernommen."
        case .initialMergeDiffers:
            return "Beim ersten Abgleich gab es lokal und auf dem Server eine gleichnamige Datei mit unterschiedlichem Inhalt. Die Serverversion liegt unter dem ursprünglichen Namen, die lokale Version als Konfliktkopie."
        }
    }
}
