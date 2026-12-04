import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Serverzugriff für Cloudreve vollständig über die REST-API (`/api/v4`).
///
/// Gegenüber WebDAV bringt das drei Dinge, die Cloudreve über `/dav` nicht bietet:
/// Löschungen landen im Cloudreve-Papierkorb und sind damit rückholbar, Verschieben und
/// Umbenennen erhalten die Datei samt Versionen, und es wird kein eigenes WebDAV-Konto
/// mehr benötigt – die Anmeldung genügt.
///
/// Der Validator eines Eintrags ist die ID seiner aktuellen Inhaltsversion in
/// Anführungszeichen. Das ist exakt der ETag, den Cloudreve über WebDAV liefert; ein über
/// WebDAV aufgebauter gemeinsamer Stand bleibt deshalb ohne erneuten Abgleich gültig.
public final class CloudreveRemoteClient: WebDAVClientProtocol, @unchecked Sendable {
    public let api: CloudreveAPIClient
    /// Wurzel des synchronisierten Ordners, z. B. `cloudreve://my/Sync`.
    public let rootURI: String

    public init(api: CloudreveAPIClient, rootURI: String) throws {
        // Früh prüfen, damit eine ungültige Wurzel nicht erst beim ersten Zugriff auffällt.
        _ = try CloudreveURI.fileURI(root: rootURI, relativePath: "")
        self.api = api
        self.rootURI = rootURI
    }

    // MARK: - Hilfen

    private func uri(_ rawPath: String) throws -> String {
        try CloudreveURI.fileURI(root: rootURI, relativePath: rawPath)
    }

    static func validator(for file: CloudreveFile) -> String? {
        guard !file.isFolder, let entity = file.primaryEntity, !entity.isEmpty else { return nil }
        let quoted = "\"\(entity)\""
        return quoted.isStrongHTTPETag ? quoted : nil
    }

    static func item(_ file: CloudreveFile, rawPath: String) -> RemoteItem {
        let validator = validator(for: file)
        return RemoteItem(path: rawPath, rawPath: rawPath, kind: file.isFolder ? .directory : .file,
                          size: file.isFolder ? 0 : file.size, modified: file.updatedAt?.timeIntervalSince1970,
                          validator: validator, validatorIsStrong: validator != nil)
    }

    /// Übersetzt API-Fehler in die Fehlerklassen, auf die die Engine reagiert
    /// (offline, Anmeldung erforderlich, Version geändert …).
    private func mapped<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as CloudreveError {
            throw error.asWebDAVError
        }
    }

    // MARK: - WebDAVClientProtocol

    public func detectCapabilities() async throws -> WebDAVCapabilities {
        let version = try? await api.ping()
        return WebDAVCapabilities(davClasses: [], supportsSyncCollection: false, providesETags: true, strongETags: true,
                                  serverSoftware: "Cloudreve", likelyHasServerTrash: true, serverKind: .cloudreve,
                                  honorsIfMatch: false, serverVersion: version, allowsVerifiedMutations: true)
    }

    public func probe() async throws -> RemoteItem {
        guard let root = try await stat("") else { throw WebDAVError.notFound }
        guard root.kind == .directory else { throw WebDAVError.invalidResponse("Die Adresse zeigt nicht auf einen Ordner") }
        return root
    }

    public func list(directory rawPath: String) async throws -> [RemoteItem] {
        let directoryURI = try uri(rawPath)
        let files = try await mapped { try await api.listFiles(uri: directoryURI) }
        return files.map { file in
            Self.item(file, rawPath: RelativePath.join(rawPath, file.name))
        }
    }

    public func stat(_ rawPath: String) async throws -> RemoteItem? {
        let target = try uri(rawPath)
        if rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty {
            // Die Wurzel der Ablage lässt sich nicht einzeln abfragen (`file/info` lehnt sie ab).
            guard let folder = try await mapped({ try await api.folderInfo(uri: target) }) else { return nil }
            return Self.item(folder, rawPath: rawPath)
        }
        guard let file = try await mapped({ try await api.fileInfo(uri: target) }) else { return nil }
        return Self.item(file, rawPath: rawPath)
    }

    public func syncCollection(token: String?) async throws -> SyncCollectionResult {
        throw WebDAVError.invalidSyncToken
    }

    public func currentSyncToken() async throws -> String? { nil }

    public func download(_ rawPath: String, to destination: URL, progress: TransferProgress?) async throws -> DownloadResult {
        let target = try uri(rawPath)
        let url = try await mapped { try await api.downloadURL(uri: target) }
        return try await api.downloadFile(from: url, to: destination, progress: progress)
    }

    public func upload(file: URL, to rawPath: String, ifMatch: String?, ifNoneMatchAll: Bool, progress: TransferProgress?) async throws -> UploadResult {
        // Uploads laufen ausschließlich über die versionierte Upload-Sitzung (`CloudreveUploadTransport`).
        throw WebDAVError.invalidResponse("Cloudreve-Uploads benötigen die Upload-Sitzung der REST-API")
    }

    public func makeDirectory(_ rawPath: String) async throws {
        let target = try uri(rawPath)
        try await mapped { try await api.makeFolder(uri: target) }
    }

    public func delete(_ rawPath: String, ifMatch: String?) async throws {
        let target = try uri(rawPath)
        if let ifMatch {
            guard let current = try await stat(rawPath) else { return }
            guard current.validator == ifMatch else { throw WebDAVError.preconditionFailed }
        }
        try await mapped { try await api.deleteFiles(uris: [target]) }
    }

    public func move(from rawPath: String, to destinationRawPath: String, overwrite: Bool, ifMatch: String?) async throws {
        let source = try uri(rawPath)
        if let ifMatch {
            guard let current = try await stat(rawPath) else { throw WebDAVError.notFound }
            guard current.validator == ifMatch else { throw WebDAVError.preconditionFailed }
        }
        // Cloudreve überschreibt beim Verschieben nie; ein belegtes Ziel ist immer ein Konflikt.
        if try await stat(destinationRawPath) != nil { throw WebDAVError.preconditionFailed }
        let sourceName = RelativePath.name(of: rawPath)
        let destinationName = RelativePath.name(of: destinationRawPath)
        guard let sourceParent = RelativePath.parent(of: rawPath),
              let destinationParent = RelativePath.parent(of: destinationRawPath),
              !sourceName.isEmpty, !destinationName.isEmpty else {
            throw WebDAVError.invalidResponse("Ungültiger Pfad für eine Umbenennung")
        }
        try await mapped {
            if sourceParent == destinationParent {
                try await api.renameFile(uri: source, newName: destinationName)
                return
            }
            let parentURI = try uri(destinationParent)
            if sourceName == destinationName {
                try await api.moveFiles(uris: [source], destinationFolderURI: parentURI)
                return
            }
            // Ordner und Name ändern sich: erst im alten Ordner umbenennen, dann verschieben.
            // Bricht der zweite Schritt ab, liegt die Datei vollständig unter dem neuen Namen
            // im alten Ordner und wird beim nächsten Abgleich regulär eingeordnet.
            let intermediate = RelativePath.join(sourceParent, destinationName)
            if try await stat(intermediate) != nil { throw WebDAVError.preconditionFailed }
            try await api.renameFile(uri: source, newName: destinationName)
            try await api.moveFiles(uris: [try uri(intermediate)], destinationFolderURI: parentURI)
        }
    }
}
