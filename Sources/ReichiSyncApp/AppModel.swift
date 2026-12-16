import AppKit
import Combine
import Foundation
import ReichiSyncCore

/// Bindeglied zwischen Oberfläche und Synchronisierungs-Engine.
@MainActor
final class AppModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case overview, activity, conflicts, shares
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return "Status"
            case .activity: return "Aktivität"
            case .conflicts: return "Konflikte"
            case .shares: return "Freigaben"
            }
        }

        var symbol: String {
            switch self {
            case .overview: return "circle.hexagongrid"
            case .activity: return "arrow.up.arrow.down"
            case .conflicts: return "exclamationmark.triangle"
            case .shares: return "link"
            }
        }
    }

    @Published var selectedSection: Section = .overview
    @Published private(set) var status = SyncStatus()
    @Published private(set) var account: AccountConfiguration?
    @Published private(set) var transfers: [TransferRecord] = []
    @Published private(set) var conflicts: [ConflictRecord] = []
    @Published private(set) var pendingDeletions: [PendingDeletion] = []
    @Published private(set) var queue: [QueuedItem] = []
    @Published private(set) var logEntries: [LogEntry] = []
    @Published private(set) var loginItemEnabled = false
    @Published private(set) var loginItemRequiresApproval = false
    @Published var showDockIcon: Bool {
        didSet {
            UserDefaults.standard.set(showDockIcon, forKey: "showDockIcon")
            NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
        }
    }
    @Published var presentedError: String?
    @Published private(set) var isReady = false
    @Published private(set) var storeError: String?
    /// Cloudreve: API-Sitzung gültig (Chunk-Upload und Freigaben verfügbar).
    @Published var cloudreveSignedIn = false
    @Published var shares: [CloudreveShare] = []
    @Published var sharesLoading = false
    /// Pfad, für den die Oberfläche das Freigabe-Formular öffnen soll.
    @Published var shareRequestPath: String?
    /// `true`, solange der Server Änderungen sofort meldet (Cloudreve-Änderungsstrom).
    @Published private(set) var liveUpdatesActive = false

    var needsSetup: Bool { isReady && account == nil && storeError == nil }
    var localRootURL: URL? { accessedRoot ?? account.map { URL(fileURLWithPath: $0.localRootPath, isDirectory: true) } }
    /// `true`, wenn die aktuelle Verbindung eine Cloudreve-Instanz ist (Freigaben möglich).
    var isCloudreveAccount: Bool { account?.isCloudreve ?? false }

    /// Veröffentlicht ein bereits persistiertes Konto aus einer AppModel-Erweiterung.
    func setActiveAccount(_ newAccount: AccountConfiguration) {
        account = newAccount
    }

    var store: SyncStore?
    private var engine: SyncEngine?
    /// Cloudreve-REST-Client (nur bei Cloudreve-Verbindungen).
    var cloudreveAPI: CloudreveAPIClient?
    private var watcher: FolderWatcher?
    private var connectivity: ConnectivityMonitor?
    private var wakeObserver: SleepWakeObserver?
    private var pollTask: Task<Void, Never>?
    private var eventStream: CloudreveEventStream?
    private var remoteChangeTask: Task<Void, Never>?
    private var eventStreamConnectedOnce = false
    /// Konten, deren Ordnerkennung in diesem Lauf bereits einmal neu gebunden wurde.
    private var allowIdentityRebind: Set<String> = []
    private var accessedRoot: URL?
    let keychain = KeychainStore()
    let bookmarks = BookmarkStore()
    let notifications = NotificationService()
    private var logObserver: UUID?
    private var lastStatusRunning = false
    /// Monotoner Lebenszyklus-Token. Jede Start-/Stop-Operation macht alle
    /// älteren Fortsetzungen und Callbacks nach einem `await` wirkungslos.
    private(set) var lifecycleGeneration: UInt64 = 0

    init() {
        showDockIcon = UserDefaults.standard.object(forKey: "showDockIcon") as? Bool ?? false
        SyncLogger.shared.enableFileLogging(at: AppPaths.logFile)
        logEntries = SyncLogger.shared.recentEntries(limit: 300)
        logObserver = SyncLogger.shared.addObserver { [weak self] entry in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.logEntries.append(entry)
                if self.logEntries.count > 500 { self.logEntries.removeFirst(self.logEntries.count - 500) }
            }
        }
    }

    // MARK: - Start

    private var bootstrapped = false
    private var bootstrapTask: Task<Void, Never>?

    /// Startet die Initialisierung als vom Fensterlebenszyklus unabhängige
    /// Aufgabe. Das Schließen des letzten Fensters darf den Menüleistenprozess
    /// nicht in einem halb initialisierten Zustand zurücklassen.
    func beginBootstrap() {
        guard bootstrapTask == nil else { return }
        bootstrapTask = Task { @MainActor [weak self] in
            await self?.bootstrap()
        }
    }

    private func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
        refreshLoginItemState()
        if store == nil {
            let databasePath = AppPaths.database.path
            do {
                store = try await Task.detached(priority: .utility) {
                    try SyncStore(path: databasePath)
                }.value
            } catch {
                storeError = "Die Datenbank konnte nicht geöffnet oder aktualisiert werden: \(error.localizedDescription)"
                presentedError = storeError
            }
        }
        guard let store else { isReady = true; return }
        do {
            if let first = (try await store.accounts()).first {
                account = first
                // Beim ersten Start nach einem Schema-Upgrade wird eine aus
                // dem Dateisystem ergänzte Root-Identität dauerhaft gebunden.
                // Sonst könnte ein später ersetzter Ordner am gleichen Pfad
                // bei jedem Neustart als neue legitime Wurzel erscheinen.
                do {
                    try await store.saveAccount(first)
                } catch {
                    // Die geladene Verbindung bleibt verwendbar. Ein
                    // ergänzender Migrations-Write darf den Start nicht als
                    // vermeintlichen Lesefehler blockieren.
                    SyncLogger.shared.warning(
                        "app",
                        "Ergänzte Ordneridentität konnte nicht gespeichert werden: \(error.localizedDescription)"
                    )
                    presentedError = "Die Verbindung wurde geladen, aber eine ergänzte Ordneridentität konnte nicht gespeichert werden: \(error.localizedDescription)"
                }
                if first.notificationsEnabled { await notifications.requestAuthorizationIfNeeded() }
                await startEngine(for: first)
            }
        } catch {
            storeError = "Die gespeicherte Verbindung konnte nicht gelesen werden: \(error.localizedDescription)"
            presentedError = storeError
        }
        isReady = true
    }

    func startEngine(for account: AccountConfiguration) async {
        guard let store else { return }
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        await detachAndStopCurrentEngine()
        guard lifecycleGeneration == generation else { return }
        let mapping: SyncMapping
        do {
            mapping = try await store.mapping(for: account)
        } catch {
            if lifecycleGeneration == generation {
                presentedError = "Der Synchronisierungsstand konnte nicht geladen werden: \(error)"
            }
            return
        }
        guard lifecycleGeneration == generation else { return }
        let client: WebDAVClientProtocol
        var api: CloudreveAPIClient?
        var uploadTransport: ResumableUploadTransport?
        var streamRootURI: String?
        if account.isCloudreve {
            // Cloudreve: alle Zugriffe laufen über die REST-API mit der gespeicherten Sitzung.
            guard let made = makeCloudreveClient(for: account, lifecycleGeneration: generation),
                  let rootURI = account.davAccountURI else {
                showStartupIssue("Die Verbindung zu reichi.cloud ist unvollständig. Bitte entferne sie in den Einstellungen und richte sie neu ein.",
                                 reason: .authenticationRequired)
                return
            }
            do {
                let remote = try CloudreveRemoteClient(api: made, rootURI: rootURI)
                let transport = CloudreveUploadTransport(api: made, dav: remote, store: store, mappingID: mapping.id, rootURI: rootURI)
                transport.confirmsUploadsByMetadata = true
                client = remote
                uploadTransport = transport
                api = made
                streamRootURI = rootURI
            } catch {
                showStartupIssue((error as? CloudreveError)?.userDescription ?? error.localizedDescription, reason: .authenticationRequired)
                return
            }
        } else {
            let password: String
            do {
                guard let stored = try keychain.password(accountID: account.id) else {
                    showStartupIssue("Für diese Verbindung liegt kein lesbares Passwort im Schlüsselbund. Bitte gib es in den Einstellungen neu ein.",
                                     reason: .authenticationRequired)
                    return
                }
                password = stored
            } catch {
                showStartupIssue(error.localizedDescription, reason: .authenticationRequired)
                presentedError = error.localizedDescription
                return
            }
            do {
                client = try WebDAVClient(baseURL: account.serverURL, credentials: WebDAVCredentials(username: account.username, password: password),
                                          allowInsecureHTTP: account.allowInsecureHTTP, serverKindHint: .generic)
            } catch {
                presentedError = (error as? WebDAVError)?.userDescription ?? error.localizedDescription
                return
            }
        }
        let config = SyncEngineConfiguration(
            deviceName: Host.current().localizedName ?? "Mac",
            recoveryDirectory: AppPaths.recovery,
            maxConcurrentTransfers: account.maxConcurrentTransfers,
            deletionGuard: DeletionGuard(threshold: account.deletionGuardThreshold, fraction: account.deletionGuardFraction),
            caseInsensitiveLocalFileSystem: true,
            settleTime: 2.0,
            chunkedUploadThreshold: account.chunkedUploadsEnabled ? account.chunkedUploadThreshold : nil
        )
        let root: URL
        do {
            root = try bookmarks.resolveAndStartAccessing(accountID: account.id, fallbackPath: account.localRootPath)
            do {
                try validateSyncFolder(root)
            } catch {
                root.stopAccessingSecurityScopedResource()
                throw error
            }
            let configuredPath = URL(fileURLWithPath: account.localRootPath, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
            let resolvedPath = root.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
            guard configuredPath == resolvedPath else {
                root.stopAccessingSecurityScopedResource()
                throw BookmarkStore.BookmarkError.cannotAccess
            }
            if !account.matchesLocalRootIdentity(atPath: root.path) {
                var rebound = account
                rebound.setLocalRootPath(root.path)
                SyncLogger.shared.warning("app", "Ordnerkennung weicht ab: gespeichert \(account.localRootIdentity ?? "keine"), "
                    + "gefunden \(rebound.localRootIdentity ?? "keine") für \(root.path)")
                root.stopAccessingSecurityScopedResource()
                // Solange noch nie abgeglichen wurde, gibt es keinen gemeinsamen Stand, den ein
                // ausgetauschter Ordner gefährden könnte: Die Kennung wird dann neu gebunden.
                // Das betrifft vor allem Ordner, deren Kennung bei der Einrichtung nicht oder
                // über einen Verweis gelesen wurde.
                if mapping.lastSuccessfulSync == nil, !allowIdentityRebind.contains(account.id),
                   rebound.localRootIdentity != nil, rebound.matchesLocalRootIdentity(atPath: root.path) {
                    allowIdentityRebind.insert(account.id)
                    try await store.saveAccount(rebound)
                    guard lifecycleGeneration == generation else { return }
                    self.account = rebound
                    SyncLogger.shared.notice("app", "Ordnerkennung neu gebunden; Abgleich startet")
                    await startEngine(for: rebound)
                    return
                }
                throw LocalFileError.rootMissing
            }
        } catch {
            var s = SyncStatus()
            s.health = .paused
            s.isPaused = true
            s.pauseReason = .localRootMissing
            s.lastIssue = SyncIssue(
                message: (error as? LocalFileError) == .rootMissing
                    ? "Der Ordner auf dem Mac wurde ersetzt oder ist nicht erreichbar. Wähle ihn in den Einstellungen unter „Konto“ neu aus – dabei wird nichts gelöscht."
                    : (error as? LocalFileError)?.userDescription
                    ?? "Die Ordnerberechtigung passt nicht zum gespeicherten Ordner. Wähle den Ordner in den Einstellungen unter „Konto“ neu aus.",
                detail: error.localizedDescription,
                action: .none
            )
            status = s
            return
        }
        guard lifecycleGeneration == generation else {
            root.stopAccessingSecurityScopedResource()
            return
        }
        let candidate = SyncEngine(
            account: account,
            mapping: mapping,
            client: client,
            store: store,
            fileSystem: LocalFileSystem(root: root, expectedRootFileID: account.localRootIdentity),
            rules: ExclusionRules(userPatterns: account.exclusionPatterns),
            configuration: config,
            uploadTransport: uploadTransport
        )
        await candidate.setStatusHandler { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.apply(status)
            }
        }
        let notificationsEnabled = account.notificationsEnabled
        await candidate.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.handle(event, notify: notificationsEnabled)
            }
        }
        await candidate.start()
        guard lifecycleGeneration == generation else {
            await candidate.shutdown()
            root.stopAccessingSecurityScopedResource()
            return
        }

        accessedRoot = root
        cloudreveAPI = api
        engine = candidate
        if api != nil {
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                await self.refreshShares()
            }
        }
        await refreshLists(generation: generation)
        guard lifecycleGeneration == generation else { return }

        watcher = FolderWatcher(root: root, debounce: 2.0) { [weak candidate] in
            Task { await candidate?.requestSync(trigger: .localChange) }
        }
        if watcher?.start() != true {
            presentedError = "Der lokale Ordner konnte nicht kontinuierlich überwacht werden. Der regelmäßige Abgleich bleibt aktiv."
            watcher = nil
        }
        connectivity = ConnectivityMonitor { [weak candidate] in
            Task { await candidate?.requestSync(trigger: .connectivityRestored) }
        }
        connectivity?.start()
        wakeObserver = SleepWakeObserver { [weak candidate] in
            Task { await candidate?.requestSync(trigger: .wake) }
        }
        if let api, let streamRootURI {
            startEventStream(api: api, rootURI: streamRootURI, generation: generation)
        }
        let interval = max(15, account.pollInterval)
        pollTask = Task { @MainActor [weak self, weak candidate] in
            var lastPoll = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self, self.lifecycleGeneration == generation else { break }
                // Meldet der Server Änderungen selbst, genügt ein seltener Kontrollabgleich.
                if self.liveUpdatesActive, Date().timeIntervalSince(lastPoll) < Self.relaxedPollInterval { continue }
                lastPoll = Date()
                await candidate?.requestSync(trigger: .interval)
            }
        }
        await candidate.requestSync(trigger: .appStart)
    }

    /// Abstand der Kontrollabgleiche, solange der Änderungsstrom verbunden ist.
    private static let relaxedPollInterval: TimeInterval = 15 * 60

    private func showStartupIssue(_ message: String, reason: PauseReason) {
        var s = SyncStatus()
        s.health = .paused
        s.isPaused = true
        s.pauseReason = reason
        s.lastIssue = SyncIssue(message: message, action: .checkCredentials)
        status = s
    }

    // MARK: - Änderungsstrom (Cloudreve)

    private func startEventStream(api: CloudreveAPIClient, rootURI: String, generation: UInt64) {
        eventStreamConnectedOnce = false
        let stream = CloudreveEventStream(api: api, rootURI: rootURI) { [weak self] signal in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.handleStreamSignal(signal)
            }
        }
        eventStream = stream
        stream.start()
    }

    private func handleStreamSignal(_ signal: CloudreveEventStream.Signal) {
        switch signal {
        case .connected(let resumed):
            liveUpdatesActive = true
            // Nach einer Unterbrechung ohne Nachlieferung einmal vollständig abgleichen.
            if eventStreamConnectedOnce && !resumed { scheduleRemoteChangeSync(delay: 0.2) }
            eventStreamConnectedOnce = true
        case .changed:
            scheduleRemoteChangeSync(delay: 1.5)
        case .disconnected, .unavailable:
            liveUpdatesActive = false
        case .authenticationRequired:
            liveUpdatesActive = false
            cloudreveSignedIn = false
        }
    }

    /// Fasst dicht aufeinanderfolgende Server-Ereignisse zu einem Abgleich zusammen.
    private func scheduleRemoteChangeSync(delay: TimeInterval) {
        remoteChangeTask?.cancel()
        let generation = lifecycleGeneration
        remoteChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.lifecycleGeneration == generation else { return }
            await self.engine?.requestSync(trigger: .remoteChange)
        }
    }

    /// Nach einer erneuten Anmeldung: Abgleich und Änderungsstrom wieder aufnehmen.
    func resumeAfterSignIn() {
        eventStream?.start()
        Task { await engine?.requestSync(trigger: .manual) }
    }

    private func stopEngine() async {
        lifecycleGeneration &+= 1
        await detachAndStopCurrentEngine()
    }

    /// Trennt alle Referenzen synchron auf dem Main Actor, bevor auf den alten
    /// Engine-Actor gewartet wird. Dadurch kann eine ältere Stop-Fortsetzung
    /// niemals eine inzwischen installierte neue Engine wieder entfernen.
    private func detachAndStopCurrentEngine() async {
        pollTask?.cancel()
        pollTask = nil
        remoteChangeTask?.cancel()
        remoteChangeTask = nil
        eventStream?.stop()
        eventStream = nil
        liveUpdatesActive = false
        watcher?.stop()
        watcher = nil
        connectivity?.stop()
        connectivity = nil
        wakeObserver = nil
        let oldEngine = engine
        let oldRoot = accessedRoot
        engine = nil
        cloudreveAPI = nil
        cloudreveSignedIn = false
        accessedRoot = nil
        if let oldEngine { await oldEngine.shutdown() }
        oldRoot?.stopAccessingSecurityScopedResource()
    }

    /// Wird vor dem Beenden aufgerufen: laufende Arbeiten abbrechen, Zustand sichern.
    func prepareForTermination() async {
        await stopEngine()
    }

    // MARK: - Status

    private func apply(_ newStatus: SyncStatus) {
        let finished = lastStatusRunning && !newStatus.isRunning
        let countersChanged = newStatus.openConflicts != status.openConflicts || newStatus.pendingDeletions != status.pendingDeletions
            || newStatus.completedCount != status.completedCount
        lastStatusRunning = newStatus.isRunning
        status = newStatus
        if finished || countersChanged {
            Task { await refreshLists() }
        }
    }

    func refreshLists(generation expectedGeneration: UInt64? = nil) async {
        guard let currentEngine = engine else { return }
        async let newTransfers = currentEngine.transfers()
        async let newConflicts = currentEngine.conflicts()
        async let newPendingDeletions = currentEngine.pendingDeletions()
        async let newQueue = currentEngine.queue()
        let values = await (newTransfers, newConflicts, newPendingDeletions, newQueue)
        guard engine === currentEngine,
              expectedGeneration.map({ $0 == lifecycleGeneration }) != false else { return }
        (transfers, conflicts, pendingDeletions, queue) = values
    }

    private func handle(_ event: SyncEvent, notify: Bool) {
        guard notify else { return }
        switch event {
        case .conflictDetected(let path):
            notifications.post(title: "Konflikt erkannt", body: "„\(RelativePath.name(of: path))“ wurde auf beiden Seiten geändert. Beide Versionen wurden erhalten.", identifier: "conflict-\(path)")
        case .deletionConfirmationRequired(let count):
            notifications.post(title: "Löschungen warten auf Bestätigung", body: "\(count) Einträge würden gelöscht. Bitte in reichi Sync prüfen.", identifier: "deletions")
        case .authenticationRequired:
            notifications.post(title: "Anmeldung erforderlich", body: "Der Server hat die Zugangsdaten abgelehnt. Bitte Benutzername und Passwort prüfen.", identifier: "auth")
        case .diskFull:
            notifications.post(title: "Zu wenig Speicherplatz", body: "Downloads wurden pausiert, bis wieder Speicherplatz frei ist.", identifier: "disk")
        case .syncCompleted(let transferred, let failed) where failed > 0:
            notifications.post(title: "Synchronisierung mit Fehlern", body: "\(transferred) Übertragungen erfolgreich, \(failed) fehlgeschlagen.", identifier: "sync-failed")
        default:
            break
        }
    }

    // MARK: - Aktionen

    func syncNow() {
        Task { await engine?.requestSync(trigger: .manual) }
    }

    func togglePause() {
        Task {
            guard let engine else { return }
            if await engine.currentStatus.isPaused {
                await engine.resume()
            } else {
                await engine.pause()
            }
        }
    }

    func retryFailed() {
        syncNow()
    }

    func openLocalFolder() {
        guard let url = localRootURL else { return }
        NSWorkspace.shared.open(url)
    }

    func reveal(path: String) {
        guard let root = localRootURL, let url = try? RelativePath.localURL(root: root, relativePath: path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func resolve(_ conflict: ConflictRecord, with resolution: ConflictResolution) {
        Task {
            do {
                try await engine?.resolveConflict(id: conflict.id, resolution: resolution)
            } catch SyncEngine.ConflictResolutionError.filesChangedSinceDetection {
                presentedError = "Die beteiligten Dateien wurden seit der Erkennung erneut geändert. Bitte den Konflikt nach dem nächsten Abgleich erneut prüfen."
            } catch SyncEngine.ConflictResolutionError.notApplicable {
                presentedError = "Diese Entscheidung kann für die vorliegenden Datei-/Ordnerarten nicht sicher umgesetzt werden. Bitte beide Versionen behalten oder die Dateien manuell ordnen."
            } catch {
                presentedError = "Die Entscheidung konnte nicht umgesetzt werden: \(error.localizedDescription)"
            }
            await refreshLists()
        }
    }

    func confirmDeletions() {
        Task { await engine?.confirmPendingDeletions(); await refreshLists() }
    }

    func discardDeletions() {
        Task { await engine?.discardPendingDeletions(); await refreshLists() }
    }

    // MARK: - Einrichtung und Einstellungen

    struct ConnectionCheck: Sendable {
        var capabilities: WebDAVCapabilities
    }

    nonisolated func testConnection(urlString: String, username: String, password: String, allowInsecureHTTP: Bool) async throws -> ConnectionCheck {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil else {
            throw WebDAVError.invalidResponse("Die Adresse ist ungültig")
        }
        let client = try WebDAVClient(baseURL: url, credentials: WebDAVCredentials(username: username, password: password), allowInsecureHTTP: allowInsecureHTTP)
        _ = try await client.probe()
        let caps = try await client.detectCapabilities()
        return ConnectionCheck(capabilities: caps)
    }

    func validateSyncFolder(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        let path = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: path.path) else {
            throw LocalFileError.io("Der ausgewählte Ordner ist nicht vorhanden oder nicht beschreibbar")
        }
        let folderComponents = path.pathComponents
        let supportComponents = AppPaths.applicationSupport.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let overlapsApplicationState = folderComponents.starts(with: supportComponents)
            || supportComponents.starts(with: folderComponents)
        guard !overlapsApplicationState else {
            throw LocalFileError.io("Der Synchronisierungsordner darf den internen Datenordner von reichi Sync weder enthalten noch darin liegen")
        }
    }

    func completeSetup(name: String, urlString: String, username: String, password: String, folder: URL, allowInsecureHTTP: Bool) async throws {
        guard let store else { throw NSError(domain: "reichi", code: 1, userInfo: [NSLocalizedDescriptionKey: storeError ?? "Datenbank nicht verfügbar"]) }
        try validateSyncFolder(folder)
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw WebDAVError.invalidResponse("Ungültige Adresse") }
        _ = try await testConnection(
            urlString: url.absoluteString,
            username: username,
            password: password,
            allowInsecureHTTP: allowInsecureHTTP
        )
        let newAccount = AccountConfiguration(name: name.isEmpty ? "WebDAV" : name, serverURL: url, username: username,
                                              localRootPath: folder.standardizedFileURL.path, allowInsecureHTTP: allowInsecureHTTP)
        let bookmarkData = try bookmarks.makeData(folder: folder)
        try keychain.savePassword(password, accountID: newAccount.id, label: "reichi Sync – \(newAccount.name)")
        do {
            try await store.saveAccount(newAccount)
        } catch {
            try? keychain.deletePassword(accountID: newAccount.id)
            throw error
        }
        bookmarks.save(data: bookmarkData, accountID: newAccount.id)
        account = newAccount
        if newAccount.notificationsEnabled { await notifications.requestAuthorizationIfNeeded() }
        await startEngine(for: newAccount)
    }

    /// Speichert geänderte Einstellungen. Ändert sich Server-Adresse oder lokaler Ordner,
    /// entsteht automatisch eine neue Zuordnung mit leerem Synchronisierungsstand.
    func updateAccount(_ updated: AccountConfiguration, newPassword: String?, newFolder: URL?) async {
        guard let store else { return }
        var updated = updated
        let oldAccount = account
        do {
            let bookmarkData = try newFolder.map { try bookmarks.makeData(folder: $0) }
            if let newFolder {
                try validateSyncFolder(newFolder)
                updated.setLocalRootPath(newFolder.standardizedFileURL.path)
            }
            let connectionChanged = oldAccount?.serverURL != updated.serverURL
                || oldAccount?.username != updated.username
                || oldAccount?.allowInsecureHTTP != updated.allowInsecureHTTP
                || (newPassword?.isEmpty == false)
            if connectionChanged && !updated.isCloudreve {
                let effectivePassword: String
                if let newPassword, !newPassword.isEmpty {
                    effectivePassword = newPassword
                } else if let stored = try keychain.password(accountID: updated.id) {
                    effectivePassword = stored
                } else {
                    throw NSError(
                        domain: "de.reichi.sync.settings",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Im Schlüsselbund ist kein lesbares Passwort für die Verbindungsprüfung verfügbar."]
                    )
                }
                let candidate = try WebDAVClient(
                    baseURL: updated.serverURL,
                    credentials: WebDAVCredentials(username: updated.username, password: effectivePassword),
                    allowInsecureHTTP: updated.allowInsecureHTTP,
                    serverKindHint: updated.isCloudreve ? .cloudreve : .generic
                )
                _ = try await candidate.probe()
                guard self.account?.id == updated.id else { return }
            }
            let oldPassword = try newPassword.flatMap { $0.isEmpty ? nil : try keychain.password(accountID: updated.id) }
            if let newPassword, !newPassword.isEmpty {
                try keychain.savePassword(newPassword, accountID: updated.id, label: "reichi Sync – \(updated.name)")
            }
            do {
                try await store.saveAccount(updated)
            } catch {
                if let newPassword, !newPassword.isEmpty {
                    if let oldPassword {
                        try? keychain.savePassword(oldPassword, accountID: updated.id, label: "reichi Sync – \(oldAccount?.name ?? updated.name)")
                    } else {
                        try? keychain.deletePassword(accountID: updated.id)
                    }
                }
                throw error
            }
            if let bookmarkData { bookmarks.save(data: bookmarkData, accountID: updated.id) }
        } catch {
            presentedError = error.localizedDescription
            return
        }
        let needsRestart = account.map { $0.mappingKey != updated.mappingKey || $0.pollInterval != updated.pollInterval || $0.exclusionPatterns != updated.exclusionPatterns
            || $0.maxConcurrentTransfers != updated.maxConcurrentTransfers || $0.allowInsecureHTTP != updated.allowInsecureHTTP || $0.username != updated.username
            || $0.deletionGuardThreshold != updated.deletionGuardThreshold || $0.notificationsEnabled != updated.notificationsEnabled
            || $0.chunkedUploadsEnabled != updated.chunkedUploadsEnabled || $0.chunkedUploadThreshold != updated.chunkedUploadThreshold } ?? true
        account = updated
        if needsRestart || newPassword != nil || newFolder != nil {
            if updated.notificationsEnabled { await notifications.requestAuthorizationIfNeeded() }
            await startEngine(for: updated)
        }
    }

    func removeAccount() async {
        guard let store, let account else { return }
        let apiForRevocation = cloudreveAPI
        await stopEngine()
        do {
            try await store.deleteAccount(id: account.id)
        } catch {
            presentedError = "Die Verbindung konnte nicht entfernt werden: \(error.localizedDescription)"
            await startEngine(for: account)
            return
        }
        var cleanupIssues: [String] = []
        if account.davAccountManaged, let davAccountID = account.davAccountID {
            if let apiForRevocation, apiForRevocation.isSignedIn {
                do {
                    try await apiForRevocation.deleteDavAccount(id: davAccountID)
                } catch {
                    cleanupIssues.append("Das von der App angelegte Cloudreve-WebDAV-Konto konnte nicht widerrufen werden: \(error.localizedDescription)")
                }
            } else {
                cleanupIssues.append("Das von der App angelegte Cloudreve-WebDAV-Konto konnte ohne gültige Anmeldung nicht widerrufen werden. Bitte entferne es in Cloudreve manuell.")
            }
        }
        do {
            try keychain.deletePassword(accountID: account.id)
            try keychain.deletePassword(accountID: Self.cloudreveTokenKey(accountID: account.id))
        } catch {
            cleanupIssues.append("Schlüsselbunddaten konnten nicht vollständig gelöscht werden: \(error.localizedDescription)")
        }
        bookmarks.remove(accountID: account.id)
        self.account = nil
        status = SyncStatus()
        transfers = []
        conflicts = []
        pendingDeletions = []
        queue = []
        shares = []
        if !cleanupIssues.isEmpty {
            presentedError = "Die Verbindung wurde lokal entfernt. " + cleanupIssues.joined(separator: "\n")
        }
    }

    /// Zeigt die Ordnerauswahl als Blatt am aktiven Fenster. Bewusst ohne `runModal()`:
    /// Eine verschachtelte modale Schleife mitten in einer SwiftUI-Aktion kann die
    /// Oberfläche blockieren.
    func chooseFolder(prompt: String = "Ordner auswählen") async -> URL? {
        Self.resetSavedPanelState()
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = "Wähle den Ordner, der mit dem Server abgeglichen werden soll."
        NSApp.activate(ignoringOtherApps: true)
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        SyncLogger.shared.info("app", "Ordnerauswahl wird geöffnet (\(window == nil ? "eigenes Fenster" : "am Fenster"))")
        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        SyncLogger.shared.info("app", "Ordnerauswahl beendet (\(response == .OK ? "Ordner gewählt" : "abgebrochen"))")
        return response == .OK ? panel.url : nil
    }

    /// Verwirft den von macOS gemerkten Zustand der Dateiauswahl (letzter Ordner, Größe,
    /// Seitenleiste). Ein beschädigter Eintrag – etwa nach einem erzwungenen Beenden bei
    /// offener Auswahl – kann den Auswahldialog des Systems zum Absturz bringen.
    static func resetSavedPanelState() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("NSNav") || key.hasPrefix("NSOSPLastRootDirectory") || key.hasPrefix("NSWindow Frame NSNav") {
            defaults.removeObject(forKey: key)
        }
    }

    /// Zählt die sichtbaren Einträge eines Ordners, ohne die Oberfläche aufzuhalten.
    nonisolated func visibleEntryCount(in folder: URL) async -> Int {
        await Task.detached(priority: .utility) {
            let keys: [URLResourceKey] = []
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            return entries.count
        }.value
    }

    // MARK: - Start bei Anmeldung

    func refreshLoginItemState() {
        loginItemEnabled = LoginItemManager.isEnabled
        loginItemRequiresApproval = LoginItemManager.requiresApproval
    }

    func setLoginItem(enabled: Bool) {
        do {
            try LoginItemManager.setEnabled(enabled)
        } catch {
            presentedError = "Start bei der Anmeldung konnte nicht geändert werden: \(error.localizedDescription)"
        }
        refreshLoginItemState()
    }

    // MARK: - Fenster

    /// Wird von der App-Struktur gesetzt (`openWindow(id: "main")`).
    var openMainWindowHandler: (() -> Void)?

    func showMainWindow(section: Section? = nil) {
        if let section { selectedSection = section }
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true || $0.title == "reichi Sync" }), window.isVisible {
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowHandler?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Wird von den Fenstern gesetzt (`openSettings()` aus der SwiftUI-Umgebung).
    var openSettingsHandler: (() -> Void)?

    func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettingsHandler?()
    }

    func openWebsite() {
        guard let url = account?.cloudreveSiteURL else { return }
        NSWorkspace.shared.open(url)
    }

    func quit() {
        NSApp.terminate(nil)
    }
}

extension SyncStatus {
    /// Beschreibung für VoiceOver.
    var accessibilityDescription: String {
        "reichi Sync: \(headline)"
    }
}
