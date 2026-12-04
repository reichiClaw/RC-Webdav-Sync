import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Datei oder Ordner aus der Cloudreve-REST-API (`FileResponse`).
public struct CloudreveFile: Sendable, Hashable {
    /// Stabile Objekt-ID; bleibt bei Umbenennen und Verschieben gleich.
    public var id: String
    public var name: String
    public var isFolder: Bool
    public var size: Int64
    public var createdAt: Date?
    public var updatedAt: Date?
    /// Vollständige URI (`cloudreve://my/…`), falls vom Server geliefert.
    public var uri: String?
    /// ID der aktuellen Inhaltsversion. Sie ändert sich mit jedem neuen Upload und entspricht
    /// dem WebDAV-ETag ohne Anführungszeichen.
    public var primaryEntity: String?

    public init(id: String, name: String, isFolder: Bool, size: Int64 = 0, createdAt: Date? = nil, updatedAt: Date? = nil,
                uri: String? = nil, primaryEntity: String? = nil) {
        self.id = id
        self.name = name
        self.isFolder = isFolder
        self.size = size
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.uri = uri
        self.primaryEntity = primaryEntity
    }
}

/// Dateioperationen der Cloudreve-REST-API: Auflisten, Abfragen, Löschen (Papierkorb),
/// Verschieben, Umbenennen und Herunterladen.
extension CloudreveAPIClient {
    /// Antwortcodes, die „dieser Pfad existiert nicht (mehr)“ bedeuten.
    static func isMissingObject(code: Int) -> Bool {
        code == CloudreveError.Code.notFound
            || code == CloudreveError.Code.fileNotFound
            || code == CloudreveError.Code.parentNotExist
            || code == CloudreveError.Code.fileDeleted
    }

    static func parseFile(_ raw: [String: Any]) -> CloudreveFile? {
        guard let id = raw["id"] as? String, !id.isEmpty,
              let name = raw["name"] as? String,
              let type = (raw["type"] as? NSNumber)?.intValue else { return nil }
        let entity = raw["primary_entity"] as? String
        return CloudreveFile(
            id: id,
            name: name,
            isFolder: type == 1,
            size: (raw["size"] as? NSNumber)?.int64Value ?? 0,
            createdAt: parseDate(raw["created_at"]),
            updatedAt: parseDate(raw["updated_at"]),
            uri: raw["path"] as? String,
            primaryEntity: (entity?.isEmpty == false) ? entity : nil
        )
    }

    /// `GET /api/v4/file` – alle direkten Kinder eines Ordners (alle Seiten).
    ///
    /// Wirft, sobald eine Seite nicht eindeutig lesbar ist: Ein unvollständiges Listing darf
    /// niemals wie ein vollständiges aussehen, sonst würden daraus Löschungen abgeleitet.
    public func listFiles(uri: String, pageSize: Int = 1000) async throws -> [CloudreveFile] {
        var files: [CloudreveFile] = []
        var seen: Set<String> = []
        var page = 0
        var token: String?
        // Obergrenze gegen Endlosschleifen bei fehlerhafter Paginierung.
        for _ in 0..<100_000 {
            try Task.checkCancellation()
            var query = [URLQueryItem(name: "uri", value: uri), URLQueryItem(name: "page_size", value: String(pageSize))]
            if let token {
                query.append(URLQueryItem(name: "next_page_token", value: token))
            } else {
                query.append(URLQueryItem(name: "page", value: String(page)))
            }
            let response = try await sendAuthorized("GET", "file", query: query)
            try check(response, context: "Ordner auflisten")
            guard let data = response.data as? [String: Any], let rawFiles = data["files"] as? [[String: Any]] else {
                throw CloudreveError.invalidResponse("Ordnerliste unvollständig")
            }
            var added = 0
            for raw in rawFiles {
                guard let file = Self.parseFile(raw) else {
                    throw CloudreveError.invalidResponse("Ordnerliste enthält einen unlesbaren Eintrag")
                }
                if seen.insert(file.id).inserted {
                    files.append(file)
                    added += 1
                }
            }
            let pagination = data["pagination"] as? [String: Any] ?? [:]
            let nextToken = pagination["next_token"] as? String
            if let nextToken, !nextToken.isEmpty {
                guard nextToken != token else {
                    throw CloudreveError.invalidResponse("Ordnerliste: Seitenmarke wiederholt sich")
                }
                token = nextToken
                continue
            }
            if (pagination["is_cursor"] as? Bool) == true || token != nil {
                // Cursor-Paginierung ohne Folgemarke: fertig.
                return files
            }
            let effectivePageSize = (pagination["page_size"] as? NSNumber)?.intValue ?? pageSize
            if let total = (pagination["total_items"] as? NSNumber)?.intValue {
                if files.count >= total || rawFiles.isEmpty { return files }
            } else if rawFiles.count < max(1, effectivePageSize) || added == 0 {
                return files
            }
            page += 1
        }
        throw CloudreveError.invalidResponse("Ordnerliste: zu viele Seiten")
    }

    /// `GET /api/v4/file/info` – `nil`, wenn der Pfad nicht existiert.
    public func fileInfo(uri: String) async throws -> CloudreveFile? {
        let response = try await sendAuthorized("GET", "file/info", query: [URLQueryItem(name: "uri", value: uri)])
        if Self.isMissingObject(code: response.code) { return nil }
        try check(response, context: "Dateiinformationen")
        guard let raw = response.data as? [String: Any], let file = Self.parseFile(raw) else {
            throw CloudreveError.invalidResponse("Dateiinformationen unvollständig")
        }
        return file
    }

    /// Beschreibt einen Ordner über die Kopfdaten seines Listings. Anders als `file/info`
    /// funktioniert das auch für die Wurzel der Ablage (`cloudreve://my`), für die Cloudreve
    /// die Einzelabfrage ablehnt. `nil`, wenn der Ordner nicht existiert.
    public func folderInfo(uri: String) async throws -> CloudreveFile? {
        let query = [URLQueryItem(name: "uri", value: uri), URLQueryItem(name: "page", value: "0"),
                     URLQueryItem(name: "page_size", value: "50")]
        let response = try await sendAuthorized("GET", "file", query: query)
        if Self.isMissingObject(code: response.code) { return nil }
        try check(response, context: "Ordner abfragen")
        guard let data = response.data as? [String: Any], data["files"] is [[String: Any]] else {
            throw CloudreveError.invalidResponse("Ordnerabfrage unvollständig")
        }
        if let raw = data["parent"] as? [String: Any], let parent = Self.parseFile(raw) {
            guard parent.isFolder else { throw CloudreveError.invalidResponse("Die Adresse zeigt nicht auf einen Ordner") }
            return parent
        }
        // Das Listing war erfolgreich, der Ordner existiert also; manche Versionen liefern
        // für die Wurzel keine vollständigen Kopfdaten.
        return CloudreveFile(id: uri, name: "", isFolder: true, uri: uri)
    }

    /// `DELETE /api/v4/file` – verschiebt die Einträge in den Cloudreve-Papierkorb.
    /// Bereits fehlende Einträge gelten nicht als Fehler.
    public func deleteFiles(uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        let response = try await sendAuthorized("DELETE", "file", json: ["uris": uris])
        if Self.isMissingObject(code: response.code) { return }
        if response.code == CloudreveError.Code.batchNotFullyCompleted {
            // Sammelfehler: Er ist unkritisch, wenn die Einträge schlicht nicht mehr existieren.
            for uri in uris where try await fileInfo(uri: uri) != nil {
                throw CloudreveError.api(code: response.code, message: response.message.isEmpty ? "Löschen unvollständig" : response.message)
            }
            return
        }
        try check(response, context: "Löschen")
    }

    /// `POST /api/v4/file/move` – verschiebt Einträge in einen anderen Ordner (Name bleibt).
    public func moveFiles(uris: [String], destinationFolderURI: String) async throws {
        guard !uris.isEmpty else { return }
        let response = try await sendAuthorized("POST", "file/move", json: ["uris": uris, "dst": destinationFolderURI])
        try check(response, context: "Verschieben")
    }

    /// `POST /api/v4/file/rename` – benennt einen Eintrag innerhalb seines Ordners um.
    @discardableResult
    public func renameFile(uri: String, newName: String) async throws -> CloudreveFile? {
        let response = try await sendAuthorized("POST", "file/rename", json: ["uri": uri, "new_name": newName])
        try check(response, context: "Umbenennen")
        return (response.data as? [String: Any]).flatMap(Self.parseFile)
    }

    /// `POST /api/v4/file/create` mit `type: folder`. Anders als `createFolder(uri:)` meldet
    /// diese Variante, ob der Ordner neu angelegt wurde.
    public func makeFolder(uri: String) async throws {
        let response = try await sendAuthorized("POST", "file/create", json: ["type": "folder", "uri": uri, "err_on_conflict": true])
        if response.code == CloudreveError.Code.objectExist { return }
        try check(response, context: "Ordner anlegen")
    }

    /// `POST /api/v4/file/url` – kurzlebige, signierte Download-Adresse.
    public func downloadURL(uri: String) async throws -> URL {
        let response = try await sendAuthorized("POST", "file/url", json: ["uris": [uri], "download": true])
        if Self.isMissingObject(code: response.code) { throw WebDAVError.notFound }
        try check(response, context: "Download-Adresse")
        guard let data = response.data as? [String: Any],
              let urls = data["urls"] as? [[String: Any]],
              let text = urls.first?["url"] as? String, !text.isEmpty,
              let url = URL(string: text, relativeTo: siteURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), url.host != nil, url.user == nil, url.password == nil else {
            throw CloudreveError.invalidResponse("Download-Adresse unvollständig")
        }
        // Fremde Speicheranbieter nur über HTTPS; http ist allein für die eigene Site erlaubt
        // (dort wurde es bei der Einrichtung bereits ausdrücklich zugelassen).
        guard scheme == "https" || (scheme == "http" && TransportDelegate.hasSameOrigin(url, siteURL)) else {
            throw CloudreveError.invalidResponse("Download-Adresse ist nicht verschlüsselt")
        }
        return url
    }

    /// Lädt den Inhalt einer signierten Adresse in eine Datei. Es werden keine Zugangsdaten
    /// mitgeschickt; die Adresse trägt ihre Berechtigung selbst.
    public func downloadFile(from url: URL, to destination: URL, progress: TransferProgress?) async throws -> DownloadResult {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        logger.debug("cloudreve", "GET \(url.path)")
        let session = self.session
        let delegate = self.delegate
        let holder = TaskHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<DownloadResult, Error>) in
                let task = session.downloadTask(with: request) { tempURL, response, error in
                    defer { if let id = holder.taskIdentifier { delegate.finishTask(taskIdentifier: id) } }
                    if let error {
                        continuation.resume(throwing: Self.mapTransportError(error).asWebDAVError)
                        return
                    }
                    guard let http = response as? HTTPURLResponse, let tempURL else {
                        continuation.resume(throwing: WebDAVError.invalidResponse("Keine HTTP-Antwort"))
                        return
                    }
                    guard http.statusCode == 200 else {
                        try? FileManager.default.removeItem(at: tempURL)
                        let failure: WebDAVError
                        switch http.statusCode {
                        case 401: failure = .authenticationRequired(status: 401)
                        case 404, 410: failure = .notFound
                        case 507: failure = .insufficientStorage
                        default: failure = .unexpectedStatus(http.statusCode, "Download")
                        }
                        continuation.resume(throwing: failure)
                        return
                    }
                    do {
                        let fm = FileManager.default
                        let attributes = try fm.attributesOfItem(atPath: tempURL.path)
                        guard let number = attributes[.size] as? NSNumber else {
                            throw WebDAVError.invalidResponse("Downloadgröße konnte nicht bestimmt werden")
                        }
                        let size = number.int64Value
                        if http.expectedContentLength >= 0, size != http.expectedContentLength {
                            throw WebDAVError.invalidResponse("Unvollständiger Download: \(size) statt \(http.expectedContentLength) Bytes")
                        }
                        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                        try fm.moveItem(at: tempURL, to: destination)
                        // Der ETag einer signierten Speicheradresse ist kein Cloudreve-Validator.
                        continuation.resume(returning: DownloadResult(etag: nil, lastModified: nil, contentLength: size,
                                                                      isDirectDAVResponse: false))
                    } catch {
                        try? FileManager.default.removeItem(at: tempURL)
                        continuation.resume(throwing: error)
                    }
                }
                holder.task = task
                if let progress { delegate.setProgress(progress, taskIdentifier: task.taskIdentifier) }
                task.resume()
            }
        } onCancel: {
            holder.cancel()
        }
    }
}
