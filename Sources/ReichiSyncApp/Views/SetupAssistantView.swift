import AppKit
import SwiftUI
import ReichiSyncCore

/// Einrichtung in zwei Schritten: anmelden, Ordner wählen. Standard ist reichi.cloud;
/// ein anderer Cloudreve- oder WebDAV-Server lässt sich über „Anderer Server“ verbinden.
struct SetupAssistantView: View {
    @EnvironmentObject private var model: AppModel

    private enum Mode {
        case cloudreve, webdav
    }

    private enum Step {
        case signIn, folders
    }

    @State private var mode: Mode = .cloudreve
    @State private var step: Step = .signIn
    @State private var working = false
    @State private var errorText: String?
    @State private var folder: URL?
    @State private var folderEntryCount = 0
    @State private var choosingFolder = false
    @State private var dropTargeted = false

    // reichi.cloud / Cloudreve
    @State private var showServerField = false
    @State private var siteURL = AccountConfiguration.defaultSiteURL.absoluteString
    @State private var email = ""
    @State private var password = ""
    @State private var otp = ""
    @State private var twoFactorSessionID: String?
    @State private var api: CloudreveAPIClient?
    @State private var remoteFolders: [String] = []
    @State private var remoteChoice = ""

    // WebDAV
    @State private var davURL = "https://"
    @State private var davUser = ""
    @State private var davPassword = ""
    @State private var allowInsecureHTTP = false

    var body: some View {
        HStack(spacing: 0) {
            brandPanel
            Rectangle().fill(Theme.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .signIn: signIn
                    case .folders: folders
                    }
                }
                .padding(36)
                .frame(maxWidth: 460, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
    }

    // MARK: Markenfläche

    private var brandPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandWordmark()
            Spacer()
            Kicker("Deine Dateien. Mein Server.")
                .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 0) {
                BrandHeadline("Hochladen", size: 32)
                BrandHeadline("Teilen", size: 32)
                BrandHeadline("Erledigt", size: 32)
            }
            Text("Deine Ablage liegt als ganz normaler Ordner auf dem Mac – auch ohne Internet. Änderungen gleicht reichi Sync in beide Richtungen ab.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                promise("Gelöschtes landet im Papierkorb – hier und auf dem Server.")
                promise("Bei Konflikten bleiben beide Versionen erhalten.")
                promise("Dein Passwort wird nicht gespeichert.")
            }
        }
        .padding(28)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
    }

    private func promise(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(color: Theme.ok, size: 6)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Schritt 1 – Anmelden

    @ViewBuilder
    private var signIn: some View {
        Kicker("Schritt 1 von 2")
        BrandHeadline(mode == .cloudreve ? "Anmelden" : "Server verbinden", size: 28)
        if mode == .cloudreve {
            Text("Melde dich mit deinem reichi.cloud-Konto an.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkSecondary)
            if showServerField {
                field("Server") {
                    TextField("https://reichi.cloud", text: $siteURL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                }
                if siteURL.lowercased().hasPrefix("http://") {
                    Toggle("Unverschlüsselte Verbindung erlauben (nur für Testserver)", isOn: $allowInsecureHTTP)
                        .font(.system(size: 12))
                }
            }
            field("E-Mail") {
                TextField("du@example.com", text: $email)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .disabled(twoFactorSessionID != nil)
            }
            field("Passwort") {
                SecureField("", text: $password)
                    .textContentType(.password)
                    .disabled(twoFactorSessionID != nil)
                    .onSubmit { if canSignIn { submitSignIn() } }
            }
            if twoFactorSessionID != nil {
                field("Code aus deiner Authenticator-App") {
                    TextField("123456", text: $otp)
                        .textContentType(.oneTimeCode)
                        .font(Theme.mono(15, weight: .medium))
                        .onSubmit { if canSignIn { submitSignIn() } }
                }
            }
        } else {
            Text("Gib die WebDAV-Adresse des Ordners an, der abgeglichen werden soll.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            field("WebDAV-Adresse") {
                TextField("https://server.example.org/dav/ordner", text: $davURL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
            }
            field("Benutzername") {
                TextField("", text: $davUser)
                    .textContentType(.username)
                    .autocorrectionDisabled()
            }
            field("Passwort") {
                SecureField("", text: $davPassword)
                    .textContentType(.password)
                    .onSubmit { if canSignIn { submitSignIn() } }
            }
            if davURL.lowercased().hasPrefix("http://") {
                Toggle("Unverschlüsselte Verbindung erlauben (nur für Testserver)", isOn: $allowInsecureHTTP)
                    .font(.system(size: 12))
            }
        }

        errorLine

        HStack(spacing: 10) {
            Button(working ? "Einen Moment …" : (mode == .cloudreve ? "Anmelden" : "Verbinden")) { submitSignIn() }
                .buttonStyle(BrandButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSignIn)
            if working { ProgressView().controlSize(.small) }
            if twoFactorSessionID != nil {
                Button("Zurück") { twoFactorSessionID = nil; otp = ""; errorText = nil }
                    .buttonStyle(BrandButtonStyle(kind: .quiet))
                    .disabled(working)
            }
        }

        Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 8)
        HStack(spacing: 14) {
            if mode == .cloudreve {
                if !showServerField {
                    Button("Eigener Cloudreve-Server") { showServerField = true }
                        .buttonStyle(.link)
                }
                Button("WebDAV-Server verbinden") { switchMode(.webdav) }
                    .buttonStyle(.link)
            } else {
                Button("Zurück zu reichi.cloud") { switchMode(.cloudreve) }
                    .buttonStyle(.link)
            }
        }
        .font(.system(size: 12))
        .disabled(working)
    }

    private var canSignIn: Bool {
        guard !working else { return false }
        switch mode {
        case .cloudreve:
            if twoFactorSessionID != nil { return otp.trimmingCharacters(in: .whitespaces).count >= 6 }
            return email.contains("@") && !password.isEmpty
        case .webdav:
            return URL(string: davURL.trimmingCharacters(in: .whitespaces))?.host != nil && !davUser.isEmpty && !davPassword.isEmpty
        }
    }

    private func switchMode(_ newMode: Mode) {
        mode = newMode
        errorText = nil
        twoFactorSessionID = nil
        otp = ""
        allowInsecureHTTP = false
    }

    // MARK: Schritt 2 – Ordner

    @ViewBuilder
    private var folders: some View {
        Kicker("Schritt 2 von 2")
        BrandHeadline("Ordner wählen", size: 28)

        if mode == .cloudreve {
            VStack(alignment: .leading, spacing: 8) {
                fieldLabel("Was soll auf den Mac?")
                Picker("Was soll auf den Mac?", selection: $remoteChoice) {
                    Text("Alle Dateien").tag("")
                    ForEach(remoteFolders, id: \.self) { name in
                        Text("Nur „\(name)“").tag("/" + name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300, alignment: .leading)
                Text("Das lässt sich später nur über eine neue Einrichtung ändern.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Wohin auf dem Mac?")
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .foregroundStyle(Theme.accent)
                Text(folder?.path ?? "Noch kein Ordner gewählt")
                    .font(Theme.mono(12))
                    .foregroundStyle(folder == nil ? Theme.inkTertiary : Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(folder == nil ? "Auswählen …" : "Ändern …") { chooseFolder() }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, compact: true))
                    .disabled(choosingFolder || working)
            }
            .card(padding: 10, accent: dropTargeted ? Theme.accent : nil)
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, isDirectory(url) else { return false }
                useFolder(url)
                return true
            } isTargeted: { dropTargeted = $0 }
            Text("Du kannst den Ordner auch aus dem Finder hierher ziehen.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.inkTertiary)
            if let note = folderNote {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        errorLine

        HStack(spacing: 10) {
            Button(working ? "Wird eingerichtet …" : "Abgleich starten") { finish() }
                .buttonStyle(BrandButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(working || folder == nil)
            if working { ProgressView().controlSize(.small) }
            Button("Zurück") { step = .signIn; errorText = nil }
                .buttonStyle(BrandButtonStyle(kind: .quiet))
                .disabled(working)
        }
    }

    private var folderNote: String? {
        guard folder != nil else {
            return "Am besten ein neuer, leerer Ordner – zum Beispiel „reichi.cloud“ in deinem Benutzerordner."
        }
        guard folderEntryCount > 0 else { return nil }
        return "Der Ordner enthält schon \(folderEntryCount) Einträge. Sie werden mit dem Server zusammengeführt; es wird dabei nichts gelöscht."
    }

    private func chooseFolder() {
        choosingFolder = true
        Task { @MainActor in
            defer { choosingFolder = false }
            guard let url = await model.chooseFolder(prompt: "Diesen Ordner verwenden") else { return }
            useFolder(url)
        }
    }

    private func useFolder(_ picked: URL) {
        // Immer den echten Ort verwenden, nicht einen Verweis darauf.
        let url = picked.resolvingSymlinksInPath().standardizedFileURL
        folder = url
        folderEntryCount = 0
        errorText = nil
        Task { @MainActor in
            let count = await model.visibleEntryCount(in: url)
            if folder == url { folderEntryCount = count }
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Bausteine

    @ViewBuilder
    private var errorLine: some View {
        if let errorText {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.danger)
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(Theme.mono(10, weight: .medium))
            .tracking(1)
            .foregroundStyle(Theme.inkTertiary)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel(title)
            content()
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                        .strokeBorder(Theme.lineStrong, lineWidth: 1)
                )
                .accessibilityLabel(title)
        }
    }

    // MARK: Abläufe

    private func submitSignIn() {
        working = true
        errorText = nil
        switch mode {
        case .cloudreve:
            if let sessionID = twoFactorSessionID, let api {
                let code = otp
                Task { @MainActor in
                    defer { working = false }
                    do {
                        try await model.cloudreveVerifyTwoFactor(api: api, sessionID: sessionID, code: code)
                        await enterFolders(api: api)
                    } catch {
                        errorText = describe(error)
                    }
                }
            } else {
                let (site, mail, pw, insecure) = (siteURL, email, password, allowInsecureHTTP)
                Task { @MainActor in
                    defer { working = false }
                    do {
                        switch try await model.cloudreveLogin(siteURLString: site, email: mail, password: pw, allowInsecureHTTP: insecure) {
                        case .signedIn(let client):
                            api = client
                            await enterFolders(api: client)
                        case .twoFactorRequired(let client, let sessionID):
                            api = client
                            twoFactorSessionID = sessionID
                        }
                    } catch {
                        errorText = describe(error)
                    }
                }
            }
        case .webdav:
            let (url, user, pw, insecure) = (davURL, davUser, davPassword, allowInsecureHTTP)
            Task { @MainActor in
                defer { working = false }
                do {
                    _ = try await model.testConnection(urlString: url, username: user, password: pw, allowInsecureHTTP: insecure)
                    step = .folders
                } catch {
                    errorText = describe(error)
                }
            }
        }
    }

    private func enterFolders(api: CloudreveAPIClient) async {
        // Die Ordnerliste ist nur eine Auswahlhilfe; ohne sie bleibt „Alle Dateien“.
        remoteFolders = (try? await model.cloudreveTopLevelFolders(api: api)) ?? []
        if !remoteChoice.isEmpty, !remoteFolders.contains(String(remoteChoice.dropFirst())) { remoteChoice = "" }
        password = ""
        step = .folders
    }

    private func finish() {
        guard let folder else { return }
        working = true
        errorText = nil
        Task { @MainActor in
            defer { working = false }
            do {
                switch mode {
                case .cloudreve:
                    guard let api else { throw CloudreveError.authenticationRequired("Bitte melde dich erneut an.") }
                    try await model.completeCloudreveSetup(name: api.siteURL.host ?? "reichi.cloud", api: api, email: email,
                                                           remoteFolder: remoteChoice.isEmpty ? "/" : remoteChoice, folder: folder,
                                                           allowInsecureHTTP: allowInsecureHTTP)
                case .webdav:
                    let name = URL(string: davURL.trimmingCharacters(in: .whitespaces))?.host ?? "WebDAV"
                    try await model.completeSetup(name: name, urlString: davURL, username: davUser, password: davPassword, folder: folder,
                                                  allowInsecureHTTP: allowInsecureHTTP)
                }
            } catch {
                errorText = describe(error)
            }
        }
    }

    private func describe(_ error: Error) -> String {
        if let cloudreve = error as? CloudreveError { return cloudreve.userDescription }
        if let dav = error as? WebDAVError { return dav.userDescription }
        if let local = error as? LocalFileError { return local.userDescription }
        return error.localizedDescription
    }
}
