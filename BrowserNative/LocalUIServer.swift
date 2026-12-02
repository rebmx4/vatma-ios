import Foundation
import Network
import UniformTypeIdentifiers

final class LocalUIServer {
    private let queue = DispatchQueue(label: "ru.atma.ui-http")
    private var listener: NWListener?
    private var resources: [String: URL] = [:]
    private var connections: [UUID: NWConnection] = [:]
    private let defaults: UserDefaults
    private let portLock = NSLock()
    private var listeningPort: UInt16 = 0
    private var preferredPort: UInt16 = 0
    private var startRequests: [(Result<URL, Error>) -> Void] = []
    private var interruption: (() -> Void)?
    private var listenerID: UUID?
    private var deadline: DispatchWorkItem?
    private var retryIndex = 0
    private static let retryDelays: [TimeInterval] = [0.15, 0.35, 0.75, 1.5, 2.5]
    private static let portKey = "atma.ui.loopback.port"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var port: UInt16 { portLock.withLock { listeningPort } }

    private func setPort(_ port: UInt16) {
        portLock.withLock { listeningPort = port }
    }

    static var diagnosticsEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--atma-ui-diagnostics") }

    static func diagnostic(_ message: String) {
        if diagnosticsEnabled { NSLog("[ATMA UI] %@", message) }
    }

    static func resourceIndex(at directory: URL) throws -> [String: URL] {
        // iOS container paths may use aliases such as /var and /private/var.
        // Use the same canonical root for containment checks and relative keys.
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let prefix = root.path + "/"
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw BrowserFailure.invalid("Bundled BrowserUI is missing.")
        }
        var resources: [String: URL] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            // URL enumerators do not descend through symlinks. Calling
            // skipDescendants here can instead skip the last real directory.
            if values.isSymbolicLink == true { continue }
            if values.isRegularFile == true {
                let file = url.resolvingSymlinksInPath().standardizedFileURL
                guard file.path.hasPrefix(prefix) else { continue }
                resources[String(file.path.dropFirst(prefix.count))] = file
            }
        }
        guard resources["index.html"] != nil else { throw BrowserFailure.invalid("Bundled UI index.html is missing.") }
        return resources
    }

    func start(restart: Bool = false, onInterruption: (() -> Void)? = nil,
               completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            if let onInterruption { self.interruption = onInterruption }
            let port = self.port
            if port != 0 && !restart {
                let url = self.interfaceURL(port)
                DispatchQueue.main.async { completion(.success(url)) }
                return
            }
            self.startRequests.append(completion)
            guard self.startRequests.count == 1 else { return }
            if port != 0 { self.stopListener() }
            self.retryIndex = 0
            do {
                if self.resources.isEmpty {
                    guard let root = Bundle.main.resourceURL?.appendingPathComponent("BrowserUI", isDirectory: true) else {
                        throw BrowserFailure.invalid("Bundled BrowserUI is missing.")
                    }
                    self.resources = try Self.resourceIndex(at: root)
                }
                let saved = self.defaults.integer(forKey: Self.portKey)
                self.preferredPort = (1024...65535).contains(saved) ? UInt16(saved) : 0
                self.listen()
            } catch {
                self.finishStart(.failure(error))
            }
        }
    }

    private func interfaceURL(_ port: UInt16) -> URL {
        URL(string: "http://127.0.0.1:\(port)/?context=ios")!
    }

    private func listen() {
        let parameters = NWParameters.tcp
        let address = NWEndpoint.Port(rawValue: preferredPort) ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: address)
        parameters.allowLocalEndpointReuse = false
        do {
            let candidate = try NWListener(using: parameters)
            let id = UUID()
            listener = candidate
            listenerID = id
            candidate.stateUpdateHandler = { [weak self, weak candidate] state in
                guard let self, let candidate, self.listenerID == id else { return }
                switch state {
                case .ready:
                    self.deadline?.cancel()
                    self.deadline = nil
                    guard self.port == 0 else { return }
                    guard let actual = candidate.port?.rawValue, actual != 0,
                          self.preferredPort == 0 || actual == self.preferredPort else {
                        self.listenerFailed(BrowserFailure.invalid("Local UI listener did not report its port."))
                        return
                    }
                    self.setPort(actual)
                    self.defaults.set(Int(actual), forKey: Self.portKey)
                    Self.diagnostic("Listener ready on port \(actual)")
                    self.finishStart(.success(self.interfaceURL(actual)))
                case .waiting(let error):
                    Self.diagnostic("Listener waiting: \(error)")
                    if self.deadline == nil { self.watchListener(id) }
                case .failed(let error): self.listenerFailed(error)
                case .cancelled: self.listenerFailed(BrowserFailure.invalid("Local UI listener was cancelled."))
                default: break
                }
            }
            candidate.newConnectionHandler = { [weak self] connection in
                guard let self, self.listenerID == id else { connection.cancel(); return }
                self.accept(connection)
            }
            watchListener(id)
            candidate.start(queue: queue)
        } catch {
            listenerFailed(error)
        }
    }

    private func watchListener(_ id: UUID) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.listenerID == id else { return }
            self.listenerFailed(BrowserFailure.invalid("Local UI listener did not become ready."))
        }
        deadline = work
        queue.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func listenerFailed(_ error: Error) {
        let interrupted = port != 0
        stopListener()
        Self.diagnostic("Local UI listener failed: \(error)")
        if interrupted {
            let notify = interruption
            DispatchQueue.main.async { notify?() }
        } else if retryIndex < Self.retryDelays.count {
            let pause = Self.retryDelays[retryIndex]
            retryIndex += 1
            queue.asyncAfter(deadline: .now() + pause) { [weak self] in self?.listen() }
        } else {
            finishStart(.failure(error))
        }
    }

    private func stopListener() {
        setPort(0)
        deadline?.cancel()
        deadline = nil
        listenerID = nil
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
    }

    private func finishStart(_ result: Result<URL, Error>) {
        let waiting = startRequests
        startRequests.removeAll()
        DispatchQueue.main.async { waiting.forEach { $0(result) } }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.connections.removeValue(forKey: id) }
            if case .failed = state { connection.cancel() }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
        queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var accumulated = buffer
            accumulated.append(data ?? Data())
            guard accumulated.count <= 8192 else { self.respond(connection, status: "431 Request Header Fields Too Large"); return }
            if accumulated.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.handle(connection, request: accumulated)
            } else if complete || error != nil { connection.cancel() }
            else { self.receive(connection, buffer: accumulated) }
        }
    }

    private func handle(_ connection: NWConnection, request: Data) {
        guard let text = String(data: request, encoding: .utf8) else { respond(connection, status: "400 Bad Request"); return }
        let lines = text.components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ")
        guard words.count == 3, words[0] == "GET" else { respond(connection, status: "405 Method Not Allowed"); return }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1, hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)" else {
            Self.diagnostic("HTTP 404: Host rejected")
            respond(connection, status: "404 Not Found"); return
        }
        guard let relative = UIResourcePath.relative(String(words[1])), let url = resources[relative] else {
            Self.diagnostic("HTTP 404: resource not indexed")
            respond(connection, status: "404 Not Found"); return
        }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch {
            let failure = error as NSError
            Self.diagnostic("HTTP 404: read \(relative), \(failure.domain) \(failure.code)")
            respond(connection, status: "404 Not Found"); return
        }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        Self.diagnostic("HTTP 200: \(relative), \(data.count) bytes, MIME=\(mime)")
        respond(connection, status: "200 OK", data: data, mime: mime)
    }

    private func respond(_ connection: NWConnection, status: String, data: Data = Data(), mime: String = "text/plain") {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(data.count)\r\nConnection: close\r\nCache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n\r\n"
        connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
    }

    deinit { listener?.cancel(); connections.values.forEach { $0.cancel() } }
}
