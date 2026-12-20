import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Zerlegt einen Server-Sent-Events-Datenstrom in Ereignisse (Name + Daten).
struct ServerSentEventParser {
    struct Event: Equatable {
        var name: String
        var data: String
    }

    private var buffer = Data()
    private var name = ""
    private var dataLines: [String] = []

    /// Nimmt weitere Bytes entgegen und liefert alle damit abgeschlossenen Ereignisse.
    mutating func feed(_ chunk: Data) -> [Event] {
        buffer.append(chunk)
        var events: [Event] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if lineData.last == 0x0D { lineData = lineData.dropLast() }
            let line = String(decoding: lineData, as: UTF8.self)
            if line.isEmpty {
                if !name.isEmpty || !dataLines.isEmpty {
                    events.append(Event(name: name.isEmpty ? "message" : name, data: dataLines.joined(separator: "\n")))
                }
                name = ""
                dataLines = []
                continue
            }
            if line.hasPrefix(":") { continue }
            let field: String
            var value: String
            if let colon = line.firstIndex(of: ":") {
                field = String(line[line.startIndex..<colon])
                value = String(line[line.index(after: colon)...])
                if value.hasPrefix(" ") { value.removeFirst() }
            } else {
                field = line
                value = ""
            }
            switch field {
            case "event": name = value
            case "data": dataLines.append(value)
            default: break
            }
        }
        // Schutz vor einem Server, der nie einen Zeilenumbruch sendet.
        if buffer.count > 1_048_576 { buffer.removeAll() }
        return events
    }
}

/// Dauerverbindung zum Cloudreve-Änderungsstrom (`GET /api/v4/file/events`).
///
/// Der Strom ersetzt das ständige Abfragen des Servers: Sobald sich im beobachteten Ordner
/// etwas ändert, meldet Cloudreve das sofort. Die Engine wertet den Inhalt der Ereignisse
/// nicht aus, sondern startet daraufhin einen regulären, vollständig geprüften Abgleich –
/// ein verlorenes oder falsches Ereignis kann deshalb nie zu einer falschen Löschung führen.
///
/// Die Verbindung wird nach Abbrüchen mit wachsendem Abstand neu aufgebaut. Bietet der
/// Server den Strom nicht an (ältere Version oder in den Einstellungen abgeschaltet), meldet
/// die Klasse das einmal und versucht es nur noch selten erneut; der Abgleich im festen
/// Intervall bleibt dann die alleinige Quelle.
public final class CloudreveEventStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public enum Signal: Sendable, Equatable {
        /// Verbindung steht. `resumed == false` bedeutet, dass der Server keine verpassten
        /// Ereignisse nachliefern kann – der Empfänger sollte einmal vollständig abgleichen.
        case connected(resumed: Bool)
        /// Auf dem Server hat sich etwas geändert.
        case changed
        /// Verbindung verloren; ein neuer Versuch folgt automatisch.
        case disconnected
        /// Der Server bietet keinen Änderungsstrom an.
        case unavailable
        /// Die Anmeldung wurde abgelehnt; der Strom ruht, bis `start()` erneut aufgerufen wird.
        case authenticationRequired
    }

    private enum Outcome {
        case ended
        case failed
        case unavailable
        case unauthorized
    }

    private let api: CloudreveAPIClient
    private let rootURI: String
    private let logger: SyncLogger
    private let onSignal: @Sendable (Signal) -> Void
    /// Ohne Lebenszeichen gilt die Verbindung nach dieser Zeit als tot (Server sendet alle 30 s).
    private let idleTimeout: TimeInterval
    private let minimumRetryDelay: TimeInterval
    private let unavailableRetryDelay: TimeInterval

    private let lock = NSLock()
    private var session: URLSession?
    private var runner: Task<Void, Never>?
    private var parser = ServerSentEventParser()
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var currentTask: URLSessionDataTask?
    private var responseOutcome: Outcome?
    private var isStreaming = false

    public init(api: CloudreveAPIClient, rootURI: String, idleTimeout: TimeInterval = 90, minimumRetryDelay: TimeInterval = 2,
                unavailableRetryDelay: TimeInterval = 30 * 60, logger: SyncLogger = .shared,
                onSignal: @escaping @Sendable (Signal) -> Void) {
        self.api = api
        self.rootURI = rootURI
        self.idleTimeout = idleTimeout
        self.minimumRetryDelay = minimumRetryDelay
        self.unavailableRetryDelay = unavailableRetryDelay
        self.logger = logger
        self.onSignal = onSignal
    }

    deinit {
        if let session { URLSessionLifecycle.invalidate(session) }
    }

    /// Startet den Strom (mehrfacher Aufruf ist unschädlich).
    public func start() {
        lock.lock()
        guard runner == nil else { lock.unlock(); return }
        if session == nil {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = idleTimeout
            config.timeoutIntervalForResource = 60 * 60 * 24 * 365
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        }
        runner = Task { [weak self] in
            await self?.run()
        }
        lock.unlock()
    }

    /// Beendet den Strom und bricht eine bestehende Verbindung ab.
    public func stop() {
        lock.lock()
        let task = runner
        let active = currentTask
        runner = nil
        lock.unlock()
        task?.cancel()
        active?.cancel()
    }

    private func run() async {
        var delay = minimumRetryDelay
        while !Task.isCancelled {
            let outcome = await connectOnce()
            if Task.isCancelled { break }
            switch outcome {
            case .ended, .failed:
                let wasStreaming = takeStreamingFlag()
                if wasStreaming {
                    onSignal(.disconnected)
                    delay = minimumRetryDelay
                } else {
                    delay = min(delay * 2, 60)
                }
            case .unavailable:
                logger.notice("cloudreve", "Der Server bietet keinen Änderungsstrom an; Abgleich im festen Intervall")
                onSignal(.unavailable)
                delay = unavailableRetryDelay
            case .unauthorized:
                onSignal(.authenticationRequired)
                clearRunner()
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        clearRunner()
    }

    private func clearRunner() {
        lock.lock(); runner = nil; lock.unlock()
    }

    private func takeStreamingFlag() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let value = isStreaming
        isStreaming = false
        return value
    }

    private func connectOnce() async -> Outcome {
        let token: String
        do {
            token = try await api.validAccessToken()
        } catch let error as CloudreveError {
            if case .authenticationRequired = error { return .unauthorized }
            return .failed
        } catch {
            return .failed
        }
        var components = URLComponents(url: api.siteURL.appendingPathComponent("api/v4/file/events"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "uri", value: rootURI)]
        guard let url = components?.url else { return .unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(api.clientID, forHTTPHeaderField: "X-Cr-Client-Id")
        request.setValue("reichi-Sync/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let outcome: Outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                lock.lock()
                guard let session, !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: .ended)
                    return
                }
                parser = ServerSentEventParser()
                responseOutcome = nil
                self.continuation = continuation
                let task = session.dataTask(with: request)
                currentTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock(); let active = currentTask; lock.unlock()
            active?.cancel()
        }
        if outcome == .unauthorized {
            // Das Token wurde serverseitig verworfen: einmal erneuern, dann neu verbinden.
            do {
                _ = try await api.refreshAccessToken(rejectedAccessToken: token)
                return .failed
            } catch {
                if let cloudreve = error as? CloudreveError, case .authenticationRequired = cloudreve { return .unauthorized }
                return .failed
            }
        }
        return outcome
    }

    // MARK: - URLSessionDataDelegate

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        lock.lock()
        if http?.statusCode == 401 {
            responseOutcome = .unauthorized
        } else if http?.statusCode != 200 || !contentType.hasPrefix("text/event-stream") {
            // Fehlerhülle statt Strom: Route fehlt, Funktion abgeschaltet oder Ordner unbekannt.
            responseOutcome = (http?.statusCode ?? 0) >= 500 ? .failed : .unavailable
        }
        let rejected = responseOutcome
        lock.unlock()
        if rejected != nil {
            logger.notice("cloudreve", "Änderungsstrom abgelehnt: HTTP \(http?.statusCode ?? 0), Content-Type „\(contentType)“")
        }
        // Bei einer Fehlerhülle den Anfang der Antwort noch lesen, damit der Grund im Protokoll steht.
        let readBody = rejected == .unavailable && contentType.contains("json")
        completionHandler(rejected == nil || readBody ? .allow : .cancel)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if responseOutcome != nil {
            lock.unlock()
            let text = String(decoding: data.prefix(300), as: UTF8.self)
            logger.notice("cloudreve", "Antwort des Servers auf den Änderungsstrom: \(text)")
            dataTask.cancel()
            return
        }
        let events = parser.feed(data)
        var signals: [Signal] = []
        for event in events {
            switch event.name {
            case "subscribed":
                isStreaming = true
                signals.append(.connected(resumed: false))
            case "resumed":
                isStreaming = true
                signals.append(.connected(resumed: true))
            case "event":
                if signals.last != .changed { signals.append(.changed) }
            default:
                break
            }
        }
        lock.unlock()
        for signal in signals { onSignal(signal) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        currentTask = nil
        let outcome = responseOutcome ?? (error == nil ? .ended : .failed)
        lock.unlock()
        pending?.resume(returning: outcome)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Der Strom trägt das Zugriffstoken; Umleitungen werden grundsätzlich nicht verfolgt.
        completionHandler(nil)
    }
}
