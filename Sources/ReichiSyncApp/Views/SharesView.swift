import AppKit
import SwiftUI
import ReichiSyncCore

/// Freigabelinks (Cloudreve): Übersicht der eigenen Freigaben, Erstellen neuer Links,
/// Kopieren und Löschen.
struct SharesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showCreateSheet = false
    @State private var createPath: String?
    @State private var copiedID: String?
    @State private var shareToDelete: CloudreveShare?

    private var canManage: Bool { model.isCloudreveAccount && model.cloudreveSignedIn }

    var body: some View {
        Page(kicker: "Freigaben", title: "Hochladen. Teilen. Erledigt", scrolls: false) {
            if canManage {
                HStack(spacing: 8) {
                    if model.sharesLoading { ProgressView().controlSize(.small) }
                    Button {
                        Task { await model.refreshShares() }
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 14, height: 16)
                    }
                    .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
                    .disabled(model.sharesLoading)
                    .help("Aktualisieren")
                    .accessibilityLabel("Aktualisieren")
                    Button {
                        createPath = nil
                        showCreateSheet = true
                    } label: {
                        Label("Neuer Link", systemImage: "plus")
                    }
                    .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
                    .help("Link für eine Datei oder einen Ordner erstellen")
                }
            }
        } content: {
            VStack(spacing: 0) {
                Rectangle().fill(Theme.line).frame(height: 1)
                if !model.isCloudreveAccount {
                    EmptyState(title: "Nicht verfügbar", message: "Links zum Teilen gibt es nur mit einer reichi.cloud-Verbindung.")
                } else if !model.cloudreveSignedIn {
                    EmptyState(title: "Bitte neu anmelden", message: "Deine Anmeldung ist abgelaufen. Melde dich neu an, um Links zu verwalten.") {
                        Button("Neu anmelden") { model.showSettings() }
                            .buttonStyle(BrandButtonStyle(kind: .primary))
                    }
                } else {
                    list
                }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateShareSheet(initialPath: createPath)
        }
        .onChange(of: model.shareRequestPath) { _, path in
            guard let path else { return }
            createPath = path
            showCreateSheet = true
            model.shareRequestPath = nil
        }
        .onAppear {
            if let path = model.shareRequestPath {
                createPath = path
                showCreateSheet = true
                model.shareRequestPath = nil
            } else if model.shares.isEmpty {
                Task { await model.refreshShares() }
            }
        }
        .confirmationDialog("Link löschen?", isPresented: Binding(get: { shareToDelete != nil }, set: { if !$0 { shareToDelete = nil } }), presenting: shareToDelete) { share in
            Button("Link löschen", role: .destructive) { Task { await model.deleteShare(share) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { share in
            Text("Der Link zu „\(share.name)“ funktioniert danach nicht mehr. Die Datei selbst bleibt erhalten.")
        }
    }

    @ViewBuilder
    private var list: some View {
        if model.shares.isEmpty {
            EmptyState(title: "Noch keine Links", message: "Erstelle einen Link, um eine Datei oder einen Ordner aus deinem Ordner mit anderen zu teilen.") {
                Button("Neuer Link …") { createPath = nil; showCreateSheet = true }
                    .buttonStyle(BrandButtonStyle(kind: .primary))
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.shares) { share in
                        ShareRow(share: share, copied: copiedID == share.id) {
                            model.copyToPasteboard(share.urlWithPassword.absoluteString)
                            copiedID = share.id
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                if copiedID == share.id { copiedID = nil }
                            }
                        } onDelete: {
                            shareToDelete = share
                        }
                        .contextMenu {
                            Button("Link kopieren") { model.copyToPasteboard(share.urlWithPassword.absoluteString) }
                            Button("Im Browser öffnen") { NSWorkspace.shared.open(share.urlWithPassword) }
                            if let path = relativePath(of: share) {
                                Button("Im Finder zeigen") { model.reveal(path: path) }
                            }
                            Divider()
                            Button("Link löschen …", role: .destructive) { shareToDelete = share }
                        }
                        Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 56)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    /// Relativer Pfad eines freigegebenen Eintrags innerhalb des Sync-Ordners (falls er darin liegt).
    private func relativePath(of share: CloudreveShare) -> String? {
        guard let source = share.sourceURI, let root = model.account?.davAccountURI else { return nil }
        let rootPath = CloudreveURI.folderPath(from: root).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let sourcePath = CloudreveURI.folderPath(from: source).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if rootPath.isEmpty { return sourcePath }
        guard sourcePath == rootPath || sourcePath.hasPrefix(rootPath + "/") else { return nil }
        return String(sourcePath.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

struct ShareRow: View {
    let share: CloudreveShare
    let copied: Bool
    let onCopy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: share.isFolder ? "folder" : "doc")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(share.expired ? Theme.inkTertiary : Theme.accent)
                .frame(width: 26, height: 26)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(share.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if share.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.inkTertiary)
                            .help("Mit Passwort geschützt" + (share.password.map { ": \($0)" } ?? ""))
                            .accessibilityLabel("Mit Passwort geschützt")
                    }
                    if share.expired {
                        Text("ABGELAUFEN")
                            .font(Theme.mono(9.5, weight: .bold))
                            .foregroundStyle(Theme.danger)
                    }
                }
                Text(share.url.absoluteString)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(meta)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                onCopy()
            } label: {
                Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
            .help("Link in die Zwischenablage kopieren")
            Button {
                onDelete()
            } label: {
                Image(systemName: "trash").frame(width: 14, height: 16)
            }
            .buttonStyle(BrandButtonStyle(kind: .quiet, compact: true))
            .help("Link löschen")
            .accessibilityLabel("Link löschen")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
    }

    private var meta: String {
        var parts = ["\(share.visited) Aufrufe", "\(share.downloaded) Downloads"]
        if let remain = share.remainDownloads, remain >= 0 {
            parts.append("noch \(remain) Download\(remain == 1 ? "" : "s")")
        }
        if let expires = share.expires {
            parts.append("gültig bis \(Formatters.dateTime(expires))")
        }
        if let created = share.createdAt {
            parts.append("erstellt \(Formatters.relative(created))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Formular zum Erstellen eines Freigabelinks.
struct CreateShareSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let initialPath: String?

    private enum Expiry: Int, CaseIterable, Identifiable {
        case never = 0, hour = 3600, day = 86400, week = 604_800, month = 2_592_000
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .never: return "Nie"
            case .hour: return "1 Stunde"
            case .day: return "1 Tag"
            case .week: return "7 Tage"
            case .month: return "30 Tage"
            }
        }
    }

    @State private var path: String = ""
    @State private var passwordProtected = false
    @State private var password = ""
    @State private var expiry: Expiry = .never
    @State private var limitDownloads = false
    @State private var downloadLimit = 10
    @State private var shareView = true
    @State private var creating = false
    @State private var createdURL: URL?
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Kicker("Teilen")
            BrandHeadline(createdURL == nil ? "Link erstellen" : "Link bereit", size: 22)
            if let createdURL {
                result(createdURL)
            } else {
                form
            }
            HStack {
                if createdURL == nil {
                    Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(creating ? "Erstelle …" : "Link erstellen") { create() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(BrandButtonStyle(kind: .primary))
                        .disabled(creating || path.isEmpty && !allowRootShare || (passwordProtected && password.isEmpty))
                } else {
                    Spacer()
                    Button("Fertig") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Theme.background)
        .tint(Theme.accent)
        .onAppear { path = initialPath ?? "" }
    }

    /// Der Sync-Ordner selbst darf geteilt werden, wenn er nicht die Wurzel aller Dateien ist.
    private var allowRootShare: Bool {
        guard let root = model.account?.davAccountURI else { return false }
        return CloudreveURI.rootURI(folderPath: "") != root
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Datei oder Ordner").font(.subheadline.weight(.medium))
                HStack {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(Theme.accent)
                    Text(path.isEmpty ? (allowRootShare ? "Gesamter synchronisierter Ordner" : "Noch nichts ausgewählt") : path)
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Auswählen …") {
                        if let chosen = model.chooseItemToShare() { path = chosen }
                    }
                }
                .padding(10)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                Text("Es wird der Stand auf dem Server geteilt. Lokale Änderungen erscheinen nach dem nächsten Abgleich auch im Link.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Toggle("Mit Passwort schützen", isOn: $passwordProtected)
            if passwordProtected {
                HStack {
                    TextField("Passwort (Buchstaben und Ziffern, max. 32)", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .onChange(of: password) { _, new in
                            let filtered = String(new.filter {
                                $0.isASCII && ($0.isLetter || $0.isNumber)
                            }.prefix(32))
                            if filtered != new { password = filtered }
                        }
                    Button("Zufällig") { password = Self.randomPassword() }
                }
            }
            Picker("Läuft ab nach", selection: $expiry) {
                ForEach(Expiry.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Downloads begrenzen", isOn: $limitDownloads)
            if limitDownloads {
                Stepper("Maximal \(downloadLimit) Download\(downloadLimit == 1 ? "" : "s")", value: $downloadLimit, in: 1...1000)
            }
            Toggle("Vorschau im Browser erlauben", isOn: $shareView)
            if let error {
                Label(error, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func result(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(path.isEmpty ? "Ordner freigegeben" : "„\(RelativePath.name(of: path))“ freigegeben", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.ok)
                .font(.headline)
            HStack {
                Text(url.absoluteString)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer()
                Button(copied ? "Kopiert" : "Kopieren") {
                    model.copyToPasteboard(url.absoluteString)
                    copied = true
                }
                .buttonStyle(BrandButtonStyle(kind: .primary, compact: true))
            }
            .padding(10)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            if passwordProtected {
                Text("Das Passwort „\(password)“ ist Teil des Links. Ohne den Passwort-Teil muss es beim Öffnen eingegeben werden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Im Browser öffnen") { NSWorkspace.shared.open(url) }
        }
    }

    private func create() {
        creating = true
        error = nil
        let options = CloudreveAPIClient.ShareOptions(
            isPrivate: passwordProtected,
            password: passwordProtected ? password : nil,
            expiresIn: expiry == .never ? nil : TimeInterval(expiry.rawValue),
            downloadLimit: limitDownloads ? downloadLimit : nil,
            shareView: shareView
        )
        let target = path
        Task { @MainActor in
            defer { creating = false }
            do {
                createdURL = try await model.createShare(relativePath: target, options: options)
            } catch let err as CloudreveError {
                error = err.userDescription
            } catch let err as WebDAVError {
                error = err.userDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private static func randomPassword() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789")
        return String((0..<10).map { _ in alphabet.randomElement()! })
    }
}
