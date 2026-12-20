import SwiftUI
import ReichiSyncCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    @State private var name = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var newPassword = ""
    @State private var folderURL: URL?
    @State private var pollInterval: Double = 60
    @State private var exclusions = ""
    @State private var allowInsecureHTTP = false
    @State private var notificationsEnabled = true
    @State private var deletionThreshold = 25
    @State private var maxConcurrent = 3
    @State private var loaded = false
    @State private var saving = false
    @State private var confirmRemove = false
    @State private var testResult: String?
    @State private var testing = false
    @State private var chunkedUploads = true
    @State private var chunkThresholdMB: Int = 8
    @State private var showReauth = false

    private enum Pane: Hashable {
        case account, sync, advanced
    }

    @State private var tab: Pane = .account

    var body: some View {
        Group {
            if model.needsSetup {
                EmptyState(title: "Noch nicht eingerichtet", message: "Melde dich zuerst im Hauptfenster an.") {
                    Button("Hauptfenster öffnen") { model.showMainWindow() }
                        .buttonStyle(BrandButtonStyle(kind: .primary))
                }
            } else {
                VStack(spacing: 0) {
                    TabView(selection: $tab) {
                        accountTab
                            .tabItem { Label("Konto", systemImage: "person.crop.circle") }
                            .tag(Pane.account)
                        syncTab
                            .tabItem { Label("Abgleich", systemImage: "arrow.triangle.2.circlepath") }
                            .tag(Pane.sync)
                        advancedTab
                            .tabItem { Label("Erweitert", systemImage: "wrench.and.screwdriver") }
                            .tag(Pane.advanced)
                    }
                    Divider()
                    HStack {
                        if isDirty {
                            Text("Ungespeicherte Änderungen")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Verwerfen") { load(force: true) }
                            .disabled(saving || !isDirty)
                        Button(saving ? "Speichere …" : "Speichern") { save() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(saving || !isDirty)
                    }
                    .padding(12)
                }
            }
        }
        .tint(Theme.accent)
        .onAppear {
            load()
            if model.isCloudreveAccount && !model.cloudreveSignedIn { tab = .account }
        }
        .onChange(of: model.account) { _, _ in load(force: true) }
        .sheet(isPresented: $showReauth) { CloudreveReauthSheet() }
        .alert("Hinweis", isPresented: Binding(get: { model.presentedError != nil }, set: { if !$0 { model.presentedError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.presentedError ?? "")
        }
    }

    // MARK: Konto

    private var accountTab: some View {
        Form {
            if let account = model.account, account.isCloudreve {
                Section("reichi.cloud") {
                    LabeledContent("Konto", value: account.cloudreveEmail ?? "–")
                    LabeledContent("Server", value: account.cloudreveSiteURL?.host ?? "–")
                    LabeledContent("Ordner dort", value: remoteFolderTitle(account))
                    HStack {
                        if model.cloudreveSignedIn {
                            Label("Angemeldet", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Theme.ok)
                        } else {
                            Label("Anmeldung abgelaufen – der Abgleich wartet", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.warning)
                        }
                        Spacer()
                        Button(model.cloudreveSignedIn ? "Neu anmelden …" : "Anmelden …") { showReauth = true }
                    }
                    Text("Dein Passwort wird nicht gespeichert. Im Schlüsselbund liegt nur die Anmeldung dieses Macs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Server") {
                    TextField("Bezeichnung", text: $name)
                    TextField("WebDAV-Adresse", text: $serverURL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                    TextField("Benutzername", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                    SecureField("Neues Passwort (leer lassen, um es zu behalten)", text: $newPassword)
                        .textContentType(.password)
                    Toggle("Unverschlüsselte Verbindung erlauben (nur für Testserver)", isOn: $allowInsecureHTTP)
                    HStack {
                        Button(testing ? "Prüfe …" : "Verbindung testen") { testConnection() }
                            .disabled(testing || serverURL.isEmpty)
                        if let testResult {
                            Text(testResult)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }

            Section("Ordner auf diesem Mac") {
                HStack {
                    Text(folderURL?.path ?? model.account?.localRootPath ?? "–")
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Im Finder zeigen") { model.openLocalFolder() }
                    Button("Ändern …") {
                        Task { @MainActor in
                            if let url = await model.chooseFolder() { folderURL = url.resolvingSymlinksInPath().standardizedFileURL }
                        }
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first else { return false }
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
                    folderURL = url.resolvingSymlinksInPath().standardizedFileURL
                    return true
                }
                Text("Wenn du den Ordner änderst, beginnt der Abgleich dort neu. Dabei wird nichts gelöscht. Du kannst einen Ordner auch aus dem Finder auf diese Zeile ziehen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Dieser Mac") {
                Toggle("Beim Anmelden am Mac starten", isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem(enabled: $0) }))
                if model.loginItemRequiresApproval {
                    HStack {
                        Text("Bitte bestätige den automatischen Start in den Systemeinstellungen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Systemeinstellungen öffnen") { LoginItemManager.openSystemSettings() }
                            .controlSize(.small)
                    }
                }
                Toggle("Mitteilungen bei Konflikten und Fehlern", isOn: $notificationsEnabled)
                Toggle("Symbol im Dock anzeigen", isOn: $model.showDockIcon)
            }

            Section {
                Button("Verbindung entfernen …", role: .destructive) { confirmRemove = true }
                    .confirmationDialog("Verbindung entfernen?", isPresented: $confirmRemove) {
                        Button("Verbindung entfernen", role: .destructive) { Task { await model.removeAccount() } }
                        Button("Abbrechen", role: .cancel) {}
                    } message: {
                        Text("Die Anmeldung und der Abgleichsstand werden entfernt. Deine Dateien bleiben auf dem Mac und auf dem Server, wie sie sind.")
                    }
            }
        }
        .formStyle(.grouped)
    }

    private func remoteFolderTitle(_ account: AccountConfiguration) -> String {
        let path = CloudreveURI.folderPath(from: account.davAccountURI ?? "cloudreve://my/")
        return path == "/" || path.isEmpty ? "Alle Dateien" : path
    }

    // MARK: Abgleich

    private var syncTab: some View {
        Form {
            Section("Tempo") {
                if model.isCloudreveAccount {
                    LabeledContent("Änderungen vom Server") {
                        Label(model.liveUpdatesActive ? "sofort (Live-Verbindung)" : "per Abfrage",
                              systemImage: model.liveUpdatesActive ? "bolt.fill" : "clock")
                            .foregroundStyle(model.liveUpdatesActive ? Theme.ok : Color.secondary)
                    }
                }
                Picker(model.isCloudreveAccount ? "Abfrage ohne Live-Verbindung alle" : "Server abfragen alle", selection: $pollInterval) {
                    Text("30 Sekunden").tag(30.0)
                    Text("60 Sekunden").tag(60.0)
                    Text("2 Minuten").tag(120.0)
                    Text("5 Minuten").tag(300.0)
                    Text("15 Minuten").tag(900.0)
                }
                Stepper("Gleichzeitige Übertragungen: \(maxConcurrent)", value: $maxConcurrent, in: 1...8)
            }

            Section("Schutz vor versehentlichem Löschen") {
                Stepper("Nachfragen ab \(deletionThreshold) Löschungen", value: $deletionThreshold, in: 5...500, step: 5)
                Text("Würden auf einmal so viele Einträge (oder mehr als 20 % deiner Dateien) gelöscht, wartet reichi Sync auf deine Zustimmung.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Nicht abgleichen") {
                TextEditor(text: $exclusions)
                    .font(.body.monospaced())
                    .frame(minHeight: 90)
                Text("Ein Muster pro Zeile, z. B. `*.tmp`, `node_modules` oder `/Cache` (nur ganz oben). Systemdateien wie .DS_Store werden nie abgeglichen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Erweitert

    private var advancedTab: some View {
        ScrollView {
            DiagnosticsView()
                .padding(20)
        }
    }

    private var isDirty: Bool {
        guard let account = model.account else { return false }
        return name != account.name || serverURL != account.serverURL.absoluteString || username != account.username || !newPassword.isEmpty
            || folderURL != nil || pollInterval != account.pollInterval || exclusionList != account.exclusionPatterns || allowInsecureHTTP != account.allowInsecureHTTP
            || notificationsEnabled != account.notificationsEnabled || deletionThreshold != account.deletionGuardThreshold || maxConcurrent != account.maxConcurrentTransfers
            || chunkedUploads != account.chunkedUploadsEnabled || Int64(chunkThresholdMB) * 1024 * 1024 != account.chunkedUploadThreshold
    }

    private var exclusionList: [String] {
        exclusions.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func load(force: Bool = false) {
        guard let account = model.account, force || !loaded else { return }
        loaded = true
        name = account.name
        serverURL = account.serverURL.absoluteString
        username = account.username
        newPassword = ""
        folderURL = nil
        pollInterval = account.pollInterval
        exclusions = account.exclusionPatterns.joined(separator: "\n")
        allowInsecureHTTP = account.allowInsecureHTTP
        notificationsEnabled = account.notificationsEnabled
        deletionThreshold = account.deletionGuardThreshold
        maxConcurrent = account.maxConcurrentTransfers
        chunkedUploads = account.chunkedUploadsEnabled
        chunkThresholdMB = max(1, Int(account.chunkedUploadThreshold / (1024 * 1024)))
        testResult = nil
        model.refreshLoginItemState()
    }

    private func save() {
        guard var account = model.account else { return }
        guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil else {
            model.presentedError = "Die Server-Adresse ist ungültig."
            return
        }
        account.name = name
        account.serverURL = url
        account.username = username
        account.pollInterval = pollInterval
        account.exclusionPatterns = exclusionList
        account.allowInsecureHTTP = allowInsecureHTTP
        account.notificationsEnabled = notificationsEnabled
        account.deletionGuardThreshold = deletionThreshold
        account.maxConcurrentTransfers = maxConcurrent
        account.chunkedUploadsEnabled = chunkedUploads
        account.chunkedUploadThreshold = Int64(chunkThresholdMB) * 1024 * 1024
        saving = true
        Task { @MainActor in
            await model.updateAccount(account, newPassword: newPassword.isEmpty ? nil : newPassword, newFolder: folderURL)
            saving = false
            load(force: true)
        }
    }

    private func testConnection() {
        testing = true
        testResult = nil
        let password = newPassword
        Task { @MainActor in
            defer { testing = false }
            do {
                let pw: String
                if !password.isEmpty {
                    pw = password
                } else {
                    guard let account = model.account,
                          let stored = try KeychainStore().password(accountID: account.id) else {
                        testResult = "Bitte gib das Passwort ein."
                        return
                    }
                    pw = stored
                }
                let result = try await model.testConnection(urlString: serverURL, username: username, password: pw, allowInsecureHTTP: allowInsecureHTTP)
                testResult = "Verbindung erfolgreich (\(result.capabilities.serverSoftware ?? "WebDAV")\(result.capabilities.supportsSyncCollection ? ", WebDAV-Sync" : ""))."
            } catch let error as WebDAVError {
                testResult = error.userDescription
            } catch {
                testResult = error.localizedDescription
            }
        }
    }
}

/// Erneute Cloudreve-Anmeldung nach Ablauf der Sitzung.
struct CloudreveReauthSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var otp = ""
    @State private var needsOTP = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Kicker("Anmeldung")
            BrandHeadline("Neu anmelden", size: 22)
            Text(model.account?.cloudreveEmail ?? "–")
                .foregroundStyle(Theme.inkSecondary)
            SecureField("Passwort", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !password.isEmpty { submit() } }
            if needsOTP {
                TextField("Code aus deiner Authenticator-App", text: $otp)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.oneTimeCode)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(working ? "Anmeldung …" : "Anmelden") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(BrandButtonStyle(kind: .primary))
                    .disabled(working || password.isEmpty || (needsOTP && otp.count < 6))
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(Theme.background)
        .tint(Theme.accent)
    }

    private func submit() {
        working = true
        error = nil
        let (pw, code) = (password, otp)
        Task { @MainActor in
            defer { working = false }
            do {
                try await model.reauthenticateCloudreve(password: pw, otp: needsOTP ? code : nil)
                dismiss()
            } catch CloudreveError.twoFactorRequired {
                needsOTP = true
            } catch let err as CloudreveError {
                // Bei einer abgelehnten Anmeldung genügt der Grund ohne Fehlernummer.
                if case .api(_, let message) = err { error = message } else { error = err.userDescription }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
