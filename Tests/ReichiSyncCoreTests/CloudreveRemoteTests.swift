import XCTest
@testable import ReichiSyncCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Prüft den REST-basierten Serverzugriff für Cloudreve (Auflisten, Papierkorb-Löschung,
/// Verschieben, Download, Änderungsstrom) und die Engine darüber – gegen die
/// Cloudreve-Emulation des Python-Testservers.
final class CloudreveRemoteTests: XCTestCase {
    private var server: DevServerLauncher!
    private var base: URL!
    private let chunkSize: Int64 = 64 * 1024

    override func setUpWithError() throws {
        server = try DevServerLauncher()
        try server.start(user: "anna@example.org", password: "geheim",
                         extraArguments: ["--cloudreve", "--chunk-size", String(chunkSize), "--list-page-size", "2", "--keepalive", "0.5"])
        base = FileManager.default.temporaryDirectory.appendingPathComponent("reichi-crr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    // MARK: - Hilfen

    private func signedInAPI(clientID: String? = nil) async throws -> CloudreveAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        let api = try CloudreveAPIClient(siteURL: server.siteURL, allowInsecureHTTP: true, clientID: clientID, sessionConfiguration: configuration)
        let result = try await api.login(email: "anna@example.org", password: "geheim")
        guard case .signedIn = result else { XCTFail("Anmeldung erwartet"); throw CloudreveError.authenticationRequired("Test") }
        return api
    }

    private func serverFile(_ path: String) -> URL { server.serverRoot.appendingPathComponent(path) }

    private func writeServer(_ path: String, _ text: String) throws {
        let url = serverFile(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func writeLocal(_ root: URL, _ path: String, _ text: String, age: TimeInterval = 30) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func trash() async throws -> [String] {
        let data = try await server.hook("trash")
        return try JSONSerialization.jsonObject(with: data) as? [String] ?? []
    }

    private struct Rig {
        var engine: SyncEngine
        var store: SyncStore
        var mapping: SyncMapping
        var client: CloudreveRemoteClient
        var root: URL
    }

    private func makeRig(rootName: String = "Sync") async throws -> Rig {
        let api = try await signedInAPI()
        let root = base.appendingPathComponent(rootName)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SyncStore(path: base.appendingPathComponent("db-\(UUID().uuidString).sqlite").path)
        let account = AccountConfiguration(name: "Cloudreve", serverURL: server.siteURL, username: "anna@example.org", localRootPath: root.path,
                                           allowInsecureHTTP: true, serverKind: .cloudreve, cloudreveSiteURL: server.siteURL,
                                           cloudreveEmail: "anna@example.org", davAccountURI: "cloudreve://my/", chunkedUploadThreshold: chunkSize)
        let mapping = try await store.mapping(for: account)
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")
        let transport = CloudreveUploadTransport(api: api, dav: client, store: store, mappingID: mapping.id, rootURI: "cloudreve://my/")
        transport.confirmsUploadsByMetadata = true
        let config = SyncEngineConfiguration(deviceName: "Mac", recoveryDirectory: base.appendingPathComponent("Recovery"), settleTime: 0,
                                             minimumFreeSpace: 0, chunkedUploadThreshold: chunkSize)
        let engine = SyncEngine(account: account, mapping: mapping, client: client, store: store, fileSystem: LocalFileSystem(root: root),
                                rules: ExclusionRules(), configuration: config, uploadTransport: transport)
        await engine.start()
        return Rig(engine: engine, store: store, mapping: mapping, client: client, root: root)
    }

    private func assertSynced(_ rig: Rig, file: StaticString = #filePath, line: UInt = #line) async {
        let status = await rig.engine.currentStatus
        XCTAssertEqual(status.health, .synced, status.headline, file: file, line: line)
    }

    // MARK: - Client

    func testListFollowsPaginationAndMatchesWebDAVValidators() async throws {
        for index in 0..<5 { try writeServer("datei-\(index).txt", "Inhalt \(index)") }
        try writeServer("Ordner/innen.txt", "x")
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")

        let items = try await client.list(directory: "")
        XCTAssertEqual(items.map(\.path).sorted(), ["Ordner", "datei-0.txt", "datei-1.txt", "datei-2.txt", "datei-3.txt", "datei-4.txt"])
        let log = try await server.requestLog()
        XCTAssertEqual(log.filter { $0 == "GET /api/v4/file" }.count, 3, "Sechs Einträge bei Seitengröße 2")

        let folder = try XCTUnwrap(items.first { $0.path == "Ordner" })
        XCTAssertEqual(folder.kind, .directory)
        XCTAssertNil(folder.validator)

        // Der Validator muss dem WebDAV-ETag entsprechen, damit ein über WebDAV aufgebauter
        // gemeinsamer Stand nach dem Umstieg gültig bleibt.
        let dav = try WebDAVClient(baseURL: server.davURL, credentials: WebDAVCredentials(username: "anna@example.org", password: "geheim"),
                                   allowInsecureHTTP: true, serverKindHint: .cloudreve)
        let davItems = try await dav.list(directory: "")
        for item in items where item.kind == .file {
            let other = try XCTUnwrap(davItems.first { $0.path == item.path })
            XCTAssertEqual(item.validator, other.validator)
            XCTAssertTrue(item.validatorIsStrong)
            XCTAssertEqual(item.size, other.size)
        }

        let nested = try await client.list(directory: "Ordner")
        XCTAssertEqual(nested.map(\.path), ["Ordner/innen.txt"])
    }

    func testStatProbeAndDownload() async throws {
        try writeServer("a b/ümlaut #1.txt", "Hallo Welt")
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")

        let root = try await client.probe()
        XCTAssertEqual(root.kind, .directory)
        let missing = try await client.stat("gibt/es/nicht.txt")
        XCTAssertNil(missing)
        let stat = try await client.stat("a b/ümlaut #1.txt")
        XCTAssertEqual(stat?.size, 10)
        XCTAssertEqual(stat?.kind, .file)

        let target = base.appendingPathComponent("download.bin")
        let result = try await client.download("a b/ümlaut #1.txt", to: target, progress: nil)
        XCTAssertEqual(result.contentLength, 10)
        XCTAssertNil(result.etag, "Der ETag einer signierten Adresse ist kein Cloudreve-Validator")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "Hallo Welt")

        do {
            _ = try await client.download("fehlt.txt", to: target, progress: nil)
            XCTFail("Fehlende Datei muss einen Fehler liefern")
        } catch let error as WebDAVError {
            XCTAssertEqual(error, .notFound)
        }
    }

    func testCapabilitiesAllowVerifiedMutations() async throws {
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")
        let capabilities = try await client.detectCapabilities()
        XCTAssertEqual(capabilities.serverKind, .cloudreve)
        XCTAssertFalse(capabilities.honorsIfMatch)
        XCTAssertTrue(capabilities.allowsVerifiedMutations)
        XCTAssertTrue(capabilities.likelyHasServerTrash)

        let decoded = try JSONDecoder().decode(WebDAVCapabilities.self, from: Data("{}".utf8))
        XCTAssertFalse(decoded.allowsVerifiedMutations, "Alte gespeicherte Fähigkeiten dürfen nichts freischalten")
    }

    func testDeleteMovesToTrashAndHonoursVersionCheck() async throws {
        try writeServer("weg.txt", "eins")
        try writeServer("bleibt.txt", "zwei")
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")

        do {
            try await client.delete("bleibt.txt", ifMatch: "\"andere-version\"")
            XCTFail("Abweichende Version darf nicht gelöscht werden")
        } catch let error as WebDAVError {
            XCTAssertEqual(error, .preconditionFailed)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: serverFile("bleibt.txt").path))

        let current = try await client.stat("weg.txt")
        try await client.delete("weg.txt", ifMatch: current?.validator)
        XCTAssertFalse(FileManager.default.fileExists(atPath: serverFile("weg.txt").path))
        let trashed = try await trash()
        XCTAssertEqual(trashed, ["weg.txt"], "Gelöschte Dateien müssen im Papierkorb liegen")

        // Bereits entfernte Einträge sind kein Fehler.
        try await client.delete("weg.txt", ifMatch: nil)
    }

    func testMoveRenamesMovesAndKeepsVersion() async throws {
        try writeServer("alt.txt", "Inhalt")
        try writeServer("besetzt.txt", "anderer Inhalt")
        try FileManager.default.createDirectory(at: serverFile("Ziel"), withIntermediateDirectories: true)
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")
        let before = try await client.stat("alt.txt")
        let version = try XCTUnwrap(before?.validator)

        do {
            try await client.move(from: "alt.txt", to: "besetzt.txt", overwrite: false, ifMatch: version)
            XCTFail("Belegtes Ziel darf nicht überschrieben werden")
        } catch let error as WebDAVError {
            XCTAssertEqual(error, .preconditionFailed)
        }

        try await client.move(from: "alt.txt", to: "neu.txt", overwrite: false, ifMatch: version)
        let renamed = try await client.stat("neu.txt")
        XCTAssertEqual(renamed?.validator, version, "Umbenennen erhält die Inhaltsversion")

        try await client.move(from: "neu.txt", to: "Ziel/neu.txt", overwrite: false, ifMatch: version)
        let moved = try await client.stat("Ziel/neu.txt")
        XCTAssertEqual(moved?.validator, version)

        try await client.move(from: "Ziel/neu.txt", to: "final.txt", overwrite: false, ifMatch: version)
        let final = try await client.stat("final.txt")
        XCTAssertEqual(final?.validator, version)
        XCTAssertEqual(try String(contentsOf: serverFile("final.txt"), encoding: .utf8), "Inhalt")
        let leftover = try await client.stat("Ziel/final.txt")
        XCTAssertNil(leftover)
    }

    func testFailedPageMakesListingFailInsteadOfLookingComplete() async throws {
        for index in 0..<5 { try writeServer("datei-\(index).txt", "x") }
        let api = try await signedInAPI()
        let client = try CloudreveRemoteClient(api: api, rootURI: "cloudreve://my/")
        _ = try await client.list(directory: "")
        // Erste Seite gelingt nicht mehr: Die Auflistung muss scheitern, statt leer zu sein.
        try await server.hook("fail-route", json: ["path": "/api/v4/file", "count": 1])
        do {
            _ = try await client.list(directory: "")
            XCTFail("Fehlerhafte Seite darf kein Listing liefern")
        } catch {}
    }

    // MARK: - Engine über REST

    func testEngineSyncsBothDirectionsWithoutVerificationDownloads() async throws {
        try writeServer("vom-server.txt", "Server")
        let rig = try await makeRig()
        try writeLocal(rig.root, "lokal.txt", "Lokal")
        try writeLocal(rig.root, "Ordner/tief.txt", "Tief")
        let big = Data((0..<(Int(chunkSize) * 2 + 7)).map { UInt8($0 & 0xFF) })
        try big.write(to: rig.root.appendingPathComponent("gross.bin"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30)],
                                              ofItemAtPath: rig.root.appendingPathComponent("gross.bin").path)

        await rig.engine.syncAndWait()
        await assertSynced(rig)
        XCTAssertEqual(try String(contentsOf: rig.root.appendingPathComponent("vom-server.txt"), encoding: .utf8), "Server")
        XCTAssertEqual(try String(contentsOf: serverFile("lokal.txt"), encoding: .utf8), "Lokal")
        XCTAssertEqual(try String(contentsOf: serverFile("Ordner/tief.txt"), encoding: .utf8), "Tief")
        XCTAssertEqual(try Data(contentsOf: serverFile("gross.bin")), big)

        let log = try await server.requestLog()
        XCTAssertFalse(log.contains { $0.contains("/dav") }, "Es darf kein WebDAV-Zugriff mehr stattfinden")
        XCTAssertEqual(log.filter { $0 == "POST /api/v4/file/url" }.count, 1,
                       "Nur die eine Serverdatei wird geladen; Uploads werden nicht zur Kontrolle zurückgeladen")

        // Zweiter Durchgang: nichts zu tun, keine Übertragung.
        try await server.hook("reset-log", json: [:])
        await rig.engine.syncAndWait()
        await assertSynced(rig)
        let second = try await server.requestLog()
        XCTAssertTrue(second.filter { $0.contains("/file/upload") || $0.contains("/file/url") }.isEmpty)
        await rig.engine.shutdown()
    }

    func testLocalDeletionReachesServerTrash() async throws {
        let rig = try await makeRig()
        try writeLocal(rig.root, "a.txt", "A")
        try writeLocal(rig.root, "Ordner/b.txt", "B")
        try writeLocal(rig.root, "Ordner/c.txt", "C")
        await rig.engine.syncAndWait()
        await assertSynced(rig)

        try FileManager.default.removeItem(at: rig.root.appendingPathComponent("a.txt"))
        try FileManager.default.removeItem(at: rig.root.appendingPathComponent("Ordner"))
        // Auf dem Server liegt im Ordner zusätzlich eine ausgeschlossene Systemdatei.
        try writeServer("Ordner/.DS_Store", "finder")
        await rig.engine.syncAndWait()
        // Alles zu löschen ist ungewöhnlich: Der Löschschutz fragt nach, bevor etwas passiert.
        let held = await rig.engine.pendingDeletions()
        XCTAssertFalse(held.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: serverFile("a.txt").path))
        await rig.engine.confirmPendingDeletions()
        await rig.engine.syncAndWait()
        await assertSynced(rig)

        XCTAssertFalse(FileManager.default.fileExists(atPath: serverFile("a.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: serverFile("Ordner").path), "Auch der leere Ordner muss verschwinden")
        let trashed = try await trash()
        XCTAssertTrue(trashed.contains("a.txt"))
        XCTAssertTrue(trashed.contains("b.txt"))
        XCTAssertTrue(trashed.contains("c.txt"))
        let baseline = try await rig.store.baseline(mappingID: rig.mapping.id)
        XCTAssertTrue(baseline.isEmpty, "Gemeinsamer Stand: \(baseline.keys.sorted())")
        await rig.engine.shutdown()
    }

    func testRemoteFolderWithNewFileSurvivesLocalFolderDeletion() async throws {
        let rig = try await makeRig()
        try writeLocal(rig.root, "Ordner/b.txt", "B")
        await rig.engine.syncAndWait()
        await assertSynced(rig)

        try FileManager.default.removeItem(at: rig.root.appendingPathComponent("Ordner"))
        try writeServer("Ordner/neu-vom-server.txt", "bleibt")
        await rig.engine.syncAndWait()
        await rig.engine.confirmPendingDeletions()
        await rig.engine.syncAndWait()

        XCTAssertTrue(FileManager.default.fileExists(atPath: serverFile("Ordner/neu-vom-server.txt").path),
                      "Eine auf dem Server neu angelegte Datei darf nie mit dem Ordner gelöscht werden")
        XCTAssertEqual(try String(contentsOf: rig.root.appendingPathComponent("Ordner/neu-vom-server.txt"), encoding: .utf8), "bleibt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: serverFile("Ordner/b.txt").path))
        await assertSynced(rig)
        await rig.engine.shutdown()
    }

    func testLocalRenameBecomesServerRenameWithoutTransfer() async throws {
        let rig = try await makeRig()
        try writeLocal(rig.root, "bericht.txt", "Ein längerer Bericht")
        try writeLocal(rig.root, "Archiv/platzhalter.txt", "p")
        await rig.engine.syncAndWait()
        await assertSynced(rig)
        let versionBefore = try await rig.client.stat("bericht.txt")

        try FileManager.default.moveItem(at: rig.root.appendingPathComponent("bericht.txt"),
                                         to: rig.root.appendingPathComponent("Archiv/bericht-2026.txt"))
        try await server.hook("reset-log", json: [:])
        await rig.engine.syncAndWait()
        await assertSynced(rig)

        XCTAssertFalse(FileManager.default.fileExists(atPath: serverFile("bericht.txt").path))
        XCTAssertEqual(try String(contentsOf: serverFile("Archiv/bericht-2026.txt"), encoding: .utf8), "Ein längerer Bericht")
        let versionAfter = try await rig.client.stat("Archiv/bericht-2026.txt")
        XCTAssertEqual(versionAfter?.validator, versionBefore?.validator, "Die Datei wurde verschoben, nicht neu hochgeladen")
        let log = try await server.requestLog()
        XCTAssertTrue(log.filter { $0.contains("/file/upload") || $0.contains("/file/url") }.isEmpty, "Keine Übertragung: \(log)")
        let trashed = try await trash()
        XCTAssertTrue(trashed.isEmpty, "Umbenennen darf nichts in den Papierkorb legen")
        await rig.engine.shutdown()
    }

    func testRemoteChangeBeforeDeletionKeepsServerVersion() async throws {
        let rig = try await makeRig()
        try writeLocal(rig.root, "dokument.txt", "Version 1")
        await rig.engine.syncAndWait()
        await assertSynced(rig)

        try FileManager.default.removeItem(at: rig.root.appendingPathComponent("dokument.txt"))
        // Jemand anderes lädt gleichzeitig eine neue Version hoch.
        let other = try await signedInAPI()
        let source = base.appendingPathComponent("fremd.txt")
        try Data("Version 2 von woanders".utf8).write(to: source)
        let previous = try await rig.client.stat("dokument.txt")
        let session = try await other.createUploadSession(uri: "cloudreve://my/dokument.txt", size: 22, lastModified: Date(), overwrite: true,
                                                          previousEntityID: previous?.validator.map { String($0.dropFirst().dropLast()) })
        try await other.uploadChunk(try Data(contentsOf: source), index: 0, session: session, progress: nil)

        await rig.engine.syncAndWait()
        XCTAssertEqual(try String(contentsOf: serverFile("dokument.txt"), encoding: .utf8), "Version 2 von woanders")
        XCTAssertEqual(try String(contentsOf: rig.root.appendingPathComponent("dokument.txt"), encoding: .utf8), "Version 2 von woanders",
                       "Die fremde Änderung gewinnt gegen die lokale Löschung")
        let trashed = try await trash()
        XCTAssertTrue(trashed.isEmpty)
        await rig.engine.shutdown()
    }

    // MARK: - Änderungsstrom

    private final class SignalBox: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [CloudreveEventStream.Signal] = []
        func append(_ value: CloudreveEventStream.Signal) { lock.lock(); values.append(value); lock.unlock() }
        var all: [CloudreveEventStream.Signal] { lock.lock(); defer { lock.unlock() }; return values }
    }

    private func waitFor(_ description: String, timeout: TimeInterval = 8, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Zeitüberschreitung: \(description)")
    }

    func testServerSentEventParser() {
        var parser = ServerSentEventParser()
        XCTAssertEqual(parser.feed(Data("event:subscribed\ndata:null\n\nevent:ev".utf8)),
                       [ServerSentEventParser.Event(name: "subscribed", data: "null")])
        XCTAssertEqual(parser.feed(Data("ent\r\ndata: {\"type\":\"modify\"}\r\n\r\n: Kommentar\n\n".utf8)),
                       [ServerSentEventParser.Event(name: "event", data: "{\"type\":\"modify\"}")])
        XCTAssertEqual(parser.feed(Data("data:a\ndata:b\n\n".utf8)), [ServerSentEventParser.Event(name: "message", data: "a\nb")])
    }

    func testEventStreamReportsChangesAndResumesAfterDrop() async throws {
        let clientID = UUID().uuidString
        let api = try await signedInAPI(clientID: clientID)
        XCTAssertEqual(api.clientID, clientID.lowercased())
        let box = SignalBox()
        let stream = CloudreveEventStream(api: api, rootURI: "cloudreve://my/", idleTimeout: 10, minimumRetryDelay: 0.2) { box.append($0) }
        stream.start()
        defer { stream.stop() }
        try await waitFor("verbunden") { box.all.contains(.connected(resumed: false)) }

        // Fremde Änderung: wird gemeldet.
        let other = try await signedInAPI()
        try await other.makeFolder(uri: "cloudreve://my/Von%20woanders")
        try await waitFor("Änderung gemeldet") { box.all.contains(.changed) }

        // Eigene Änderung (gleiche Client-ID): wird vom Server herausgefiltert.
        let changesBefore = box.all.filter { $0 == .changed }.count
        try await api.makeFolder(uri: "cloudreve://my/Eigener%20Ordner")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(box.all.filter { $0 == .changed }.count, changesBefore, "Eigene Änderungen dürfen keinen Abgleich auslösen")

        // Verbindungsabbruch: automatisch neu verbinden, Server liefert Verpasstes nach.
        try await server.hook("drop-streams", json: [:])
        try await waitFor("Abbruch bemerkt") { box.all.contains(.disconnected) }
        try await waitFor("fortgesetzt") { box.all.contains(.connected(resumed: true)) }
    }

    func testEventStreamReportsUnavailableForUnknownFolder() async throws {
        let api = try await signedInAPI()
        let box = SignalBox()
        let stream = CloudreveEventStream(api: api, rootURI: "cloudreve://my/gibt-es-nicht", idleTimeout: 10, minimumRetryDelay: 0.2,
                                          unavailableRetryDelay: 60) { box.append($0) }
        stream.start()
        defer { stream.stop() }
        try await waitFor("nicht verfügbar") { box.all.contains(.unavailable) }
        XCTAssertFalse(box.all.contains { if case .connected = $0 { return true } else { return false } })
    }

    func testEventStreamStopsOnRejectedSession() async throws {
        let api = try await signedInAPI()
        api.signOut()
        let box = SignalBox()
        let stream = CloudreveEventStream(api: api, rootURI: "cloudreve://my/", minimumRetryDelay: 0.2) { box.append($0) }
        stream.start()
        defer { stream.stop() }
        try await waitFor("Anmeldung erforderlich") { box.all.contains(.authenticationRequired) }
    }
}
