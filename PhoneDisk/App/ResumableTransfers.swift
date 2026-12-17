import CryptoKit
import Foundation
import OSLog
import Security
import UIKit

struct TransferReading {
    var confirmed: Int64
    var total: Int64
    var bytesPerSecond: Double = 0
    var inFlight: Int64 = 0
    var visibleBytes: Int64 { min(total, confirmed + inFlight) }
    var connection: String
    var activeRequests: Int = 0
}

private struct UploadManifest: Decodable {
    var id: String
    var size: Int64
    var partSize: Int64
    var parts: [Int64]
    var received: Int64
    var complete: Bool
}

final class ResumableTransfers: NSObject, URLSessionDownloadDelegate {
    private struct Slice {
        let id: String
        let start: Int64
        let attempt: String?
        let downloadEnd: Int64?
        let resumed: Bool

        init?(_ task: URLSessionTask) {
            guard let value = task.taskDescription else { return nil }
            let parts = value.split(separator:":", omittingEmptySubsequences:false)
            guard (2...5).contains(parts.count), parts[0].count == 32,
                  let start = Int64(parts[1]), start >= 0 else { return nil }
            id = String(parts[0])
            self.start = start
            if parts.count >= 3 {
                guard UUID(uuidString:String(parts[2])) != nil else { return nil }
                attempt = String(parts[2])
            } else {
                attempt = nil
            }
            if parts.count >= 4 {
                guard let end = Int64(parts[3]), end > start else { return nil }
                downloadEnd = end
            } else {
                downloadEnd = nil
            }
            guard parts.count != 5 || parts[4] == "resume" else { return nil }
            resumed = parts.count == 5
        }
    }

    private struct PartFile {
        let number: Int64
        let url: URL
        let checksum: String
    }

    private struct DownloadWrite {
        let receipt: TransferReceipt
        let end: Int64
        let operation: Task<Void,Error>
    }

    private let directory: URL
    private var openLedger: TransferLedger?
    private var ledger: TransferLedger? {
        if openLedger == nil { openLedger = try? TransferLedger(directory) }
        return openLedger
    }
    private let routes = DiskRoutes.shared
    private let log = Logger(subsystem:Bundle.main.bundleIdentifier ?? "ru.atma.phonedisk",category:"Transfers")
    private var sessions: [String:URLSession] = [:]
    private var tasksByJob: [String:Set<String>] = [:]
    private var batchErrors: [String:Error] = [:]
    private var reconciling = Set<String>()
    private var downloadWrites: [String:DownloadWrite] = [:]
    private var movingTasks = Set<String>()
    private var handover: Task<Void,Never>?
    private var restoring: Task<Set<String>,Never>?
    private var bytesInFlight: [String:[String:Int64]] = [:]
    private var completions: [String:() -> Void] = [:]
    private var ended = Set<String>()
    private var work: [String:Int] = [:]
    private var downloadErrors: [String:Error] = [:]
    private var speeds: [String:(Double,Int64,Double)] = [:]
    // Keep timing only in memory. A daemon event after a cold launch must
    // not invent a start time or expose the URL, version hash or credential.
    private var downloadTimings: [String:DownloadTiming] = [:]
    private var connectingKey: Task<DiskDeviceKey,Error>?

    var cookieRequest: ((URL,String) async throws -> URLRequest)?
    var resume: ((String,Error?) async -> Void)?
    var isRunnable: ((String) -> Bool)?
    var shouldDeferBackup: (() -> Bool)?
    var onReading: ((String,TransferReading) -> Void)?
    var onChecking: ((String) -> Void)?
    var onTaskStarted: ((String,Bool) -> Void)?

    init(directory: URL) { self.directory = directory }

    func contains(_ id: String) -> Bool { (try? ledger?.read(id)) != nil }
    private func stage(_ id: String) -> URL { directory.appendingPathComponent(id) }
    private func part(_ id: String) -> URL { directory.appendingPathComponent("v2-part-" + id) }
    private func resumeFile(_ id: String) -> URL { directory.appendingPathComponent("v2-resume-" + id) }
    private func incoming(_ id: String) -> URL { directory.appendingPathComponent("v2-download-" + id) }
    private func stagedRange(_ id: String) -> URL { directory.appendingPathComponent("v2-range-" + id) }

    private func background(_ route: DiskRoute, identifier: String? = nil) -> URLSession {
        let key = identifier ?? route.backgroundIdentifier
        if let session = sessions[key] { return session }
        let configuration: URLSessionConfiguration
        #if DEBUG && targetEnvironment(simulator)
        if Transfers.base.host == "127.0.0.1" { configuration = .ephemeral }
        else { configuration = .background(withIdentifier:key) }
        #else
        configuration = .background(withIdentifier:key)
        #endif
        if key == route.identifier {
            configuration.proxyConfigurations = route.proxy
        } else {
            configuration.proxyConfigurations = []
            configuration.connectionProxyDictionary = [:]
        }
        configuration.allowsCellularAccess = !route.isLocal
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 12 * 3600
        let session = URLSession(configuration:configuration,delegate:self,delegateQueue:.main)
        sessions[key] = session
        var saved = UserDefaults.standard.stringArray(forKey:"phone-disk-transfer-routes") ?? []
        if !saved.contains(key) {
            saved.append(key)
            UserDefaults.standard.set(saved,forKey:"phone-disk-transfer-routes")
        }
        return session
    }

    private func route(for session: URLSession) -> DiskRoute? {
        let identifier = session.configuration.identifier ?? sessions.first(where:{$0.value === session})?.key
        return identifier.flatMap(DiskRoute.restore)
    }

    private func isObsolete(_ session: URLSession) -> Bool {
        guard let identifier = session.configuration.identifier, let route = DiskRoute.restore(identifier) else { return false }
        return route.companionID != PairedComputer.load()?.id ||
            identifier == route.identifier || (route == .internet && Transfers.base.host != "127.0.0.1")
    }

    @MainActor func recover() async -> Set<String> {
        if let restoring { return await restoring.value }
        let snapshot = Task { @MainActor in await self.restoreSystemTasks() }
        restoring = snapshot
        let result = await snapshot.value
        restoring = nil
        return result
    }

    @MainActor private func restoreSystemTasks() async -> Set<String> {
        for identifier in UserDefaults.standard.stringArray(forKey:"phone-disk-transfer-routes") ?? [] {
            guard let route = DiskRoute.restore(identifier) else { continue }
            let session = background(route,identifier:identifier)
            let tasks = await session.allTasks
            if isObsolete(session) {
                // The previous session could keep a retired transfer queued across an app update.
                tasks.forEach { $0.cancel() }
                continue
            }
            let pending = tasks.filter { task in
                guard let slice = Slice(task), isRunnable?(slice.id) != false else {
                    task.cancel()
                    return false
                }
                return task.state == .running || task.state == .suspended
            }
            for task in pending {
                guard let slice = Slice(task),let description = task.taskDescription else { continue }
                if task is URLSessionDownloadTask,
                   let registered = tasksByJob[slice.id], !registered.isEmpty, !registered.contains(description) {
                    // A previous daemon session can still have a retired GET.
                    // Only one writer may own a download's staging file.
                    task.taskDescription = nil
                    task.cancel()
                    continue
                }
                tasksByJob[slice.id,default:[]].insert(description)
                if task.state == .suspended { task.resume() }
            }
        }
        return Set(tasksByJob.keys).union(reconciling)
    }

    func handleEvents(_ identifier: String, _ completion: @escaping () -> Void) -> Bool {
        guard let route = DiskRoute.restore(identifier) else { return false }
        completions[identifier] = completion
        _ = background(route,identifier:identifier)
        finishEvents(identifier)
        return true
    }

    private func finishEvents(_ identifier: String) {
        if ended.contains(identifier),work[identifier,default:0] == 0,let completion = completions.removeValue(forKey:identifier) {
            ended.remove(identifier)
            completion()
        }
    }

    // Keep an active range on its original route while it is still flowing. A
    // background URLSession can otherwise wait for the old Wi-Fi for hours.
    @MainActor func checkStalledRoutes() {
        handover?.cancel()
        guard let next = routes.selected, next.address != nil else { return }
        let older = Array(sessions.values).filter { session in
            guard let from = route(for: session), !isObsolete(session) else { return false }
            return from != next && from.companionID == next.companionID
        }
        guard !older.isEmpty else { return }
        handover = Task { @MainActor [weak self] in
            guard let self else { return }
            var watching = [(URLSessionTask,String,Int64,Int64)]()
            for session in older {
                for task in await session.allTasks {
                    guard !Task.isCancelled, task.state == .running,
                          let key = task.taskDescription, let slice = Slice(task),
                          self.tasksByJob[slice.id]?.contains(key) == true else { continue }
                    watching.append((task,key,task.countOfBytesSent,task.countOfBytesReceived))
                }
            }
            while !watching.isEmpty {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard !Task.isCancelled, self.routes.selected == next,
                      next.companionID == PairedComputer.load()?.id else { return }
                var flowing = [(URLSessionTask,String,Int64,Int64)]()
                for (task, key, sent, received) in watching {
                    guard task.state == .running, let slice = Slice(task),
                          self.isRunnable?(slice.id) == true,
                          self.tasksByJob[slice.id]?.contains(key) == true else { continue }
                    let newSent = task.countOfBytesSent
                    let newReceived = task.countOfBytesReceived
                    if sent != newSent || received != newReceived {
                        flowing.append((task,key,newSent,newReceived))
                        continue
                    }
                    // Resume via normal completion handling after reconciling the
                    // daemon and checking the server's confirmed parts.
                    if self.movingTasks.insert(key).inserted { task.cancel() }
                }
                watching = flowing
            }
        }
    }

    // An explicit stop still preserves the system's same-origin resume data.
    @MainActor func cancel(_ id: String) async {
        downloadTimings.removeValue(forKey:id)
        for (key, pending) in downloadWrites where key.hasPrefix(id + ":") { pending.operation.cancel() }
        for session in Array(sessions.values) {
            for task in await session.allTasks where Slice(task)?.id == id {
                if let download = task as? URLSessionDownloadTask {
                    let data: Data? = await withCheckedContinuation { continuation in
                        download.cancel(byProducingResumeData: { continuation.resume(returning:$0) })
                    }
                    if let data, let slice = Slice(task), let route = route(for:session) {
                        saveResume(data,task,slice,route:route)
                    }
                } else { task.cancel() }
            }
        }
    }

    func discard(_ id:String) {
        downloadTimings.removeValue(forKey:id)
        speeds.removeValue(forKey:id)
        try? ledger?.remove(id)
        try? FileManager.default.removeItem(at:incoming(id))
        try? FileManager.default.removeItem(at:stagedRange(id))
        try? FileManager.default.removeItem(at:part(id))
        try? FileManager.default.removeItem(at:resumeFile(id))
    }

    @MainActor private func deviceKey(_ route: DiskRoute) async throws -> DiskDeviceKey {
        if let id = route.companionID {
            guard let computer = PairedComputer.load(), computer.id == id,
                  computer.credential.expires > Date().timeIntervalSince1970 else { throw DiskFailure.signIn }
            return computer.credential
        }
        guard PairedComputer.load() == nil else { throw DiskFailure.signIn }
        if let key = DiskDeviceKey.load(), key.expires > Date().timeIntervalSince1970 + 300 { return key }
        if let connectingKey { return try await connectingKey.value }
        let task = Task { @MainActor in
            guard let cookieRequest else { throw DiskFailure.signIn }
            var request = try await cookieRequest(Transfers.address("/api/v2/device"),"POST")
            request.setValue(Transfers.base.deletingLastPathComponent().absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                             forHTTPHeaderField:"Origin")
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            let defaults = UserDefaults.standard
            let device = defaults.string(forKey:"phone-disk-device") ?? UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            defaults.set(device,forKey:"phone-disk-device")
            request.httpBody = try JSONEncoder().encode(["deviceId":device])
            let (body,reply) = try await routes.data(request,route:route)
            guard reply.statusCode == 200 else { throw DiskFailure.response(reply.statusCode) }
            let result = try JSONDecoder().decode(DiskDeviceKey.self,from:body)
            try result.store()
            return result
        }
        connectingKey = task
        defer { connectingKey = nil }
        return try await task.value
    }

    @MainActor private func request(_ url: URL, _ verb: String, route: DiskRoute, body: Data? = nil) async throws -> URLRequest {
        let key = try await deviceKey(route)
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:45)
        request.httpMethod = verb
        request.setValue("Bearer " + key.token,forHTTPHeaderField:"Authorization")
        if let body {
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = body
        }
        return request
    }

    @MainActor private func control(_ path: String, _ verb: String, route: DiskRoute,
                                    body: Data? = nil, query: [String:String] = [:],
                                    preparingDownload: Bool = false) async throws -> (Data,HTTPURLResponse) {
        var request = try await self.request(Transfers.address(path,query),verb,route:route,body:body)
        if preparingDownload {
            request.setValue("1", forHTTPHeaderField: "X-PhoneDisk-Prepare")
            request.timeoutInterval = 180
        }
        let (data,reply) = try await routes.data(request,route:route)
        if reply.statusCode == 401, route.companionID == nil {
            DiskDeviceKey.clear(request.value(forHTTPHeaderField:"Authorization").map { String($0.dropFirst(7)) })
        }
        if reply.statusCode == 409 && preparingDownload { throw DiskFailure.response(412) }
        guard (200..<300).contains(reply.statusCode) else { throw TransferBusy.failure(reply) }
        return (data,reply)
    }

    @MainActor func revoke() async {
        guard let key = DiskDeviceKey.load() else { return }
        DiskDeviceKey.clear(key.token)
        var request = URLRequest(url:Transfers.address("/api/v2/device"),timeoutInterval:5)
        request.httpMethod="DELETE"
        request.setValue("Bearer " + key.token,forHTTPHeaderField:"Authorization")
        for session in Array(sessions.values) {
            session.getAllTasks { $0.forEach { $0.cancel() } }
        }
        _ = try? await routes.data(request)
    }

    @MainActor func sendDiagnostics(_ payload: Data, route: DiskRoute) async throws {
        guard route.isLocal || route.isTailnet,
              route.companionID == PairedComputer.load()?.id else { throw DiskFailure.rejected }
        _ = try await control("/api/v2/uploads/diagnostics", "POST", route: route, body: payload)
    }

    @MainActor func backupSettings(_ route: DiskRoute) async throws -> Data {
        let (data,_) = try await control("/api/v2/backup-settings","GET",route:route)
        return data
    }

    @MainActor func uploadAlreadyFinished(_ job: DiskJob,route: DiskRoute) async throws -> Bool {
        guard let receipt = try ledger?.read(job.id), let upload = receipt.upload else { return false }
        let (data,_) = try await control("/api/v2/uploads/" + upload,"GET",route:route)
        let manifest = try JSONDecoder().decode(UploadManifest.self,from:data)
        return manifest.id == upload && manifest.size == receipt.size && manifest.received == receipt.size && manifest.complete
    }

    private static func readFile(_ input: URL, start: Int64 = 0, length: Int64? = nil, output: URL? = nil) throws -> (Int64,String) {
        let reader = try FileHandle(forReadingFrom:input)
        defer { try? reader.close() }
        try reader.seek(toOffset:UInt64(start))
        let writer: FileHandle?
        if let output {
            if FileManager.default.fileExists(atPath:output.path) { try FileManager.default.removeItem(at:output) }
            guard FileManager.default.createFile(atPath:output.path,contents:nil,
                attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication]) else { throw DiskFailure.rejected }
            writer = try FileHandle(forWritingTo:output)
        } else { writer = nil }
        defer { try? writer?.close() }
        var digest = SHA256()
        var read: Int64 = 0
        while read < (length ?? Int64.max) {
            try Task.checkCancellation()
            let count = Int(min(1024 * 1024,(length ?? Int64.max) - read))
            let consumed = try autoreleasepool {
                guard let data = try reader.read(upToCount:count), !data.isEmpty else { return 0 }
                digest.update(data:data)
                try writer?.write(contentsOf:data)
                return data.count
            }
            guard consumed > 0 else { break }
            read += Int64(consumed)
        }
        if let length, read != length { throw DiskFailure.rejected }
        try writer?.synchronize()
        return (read,digest.finalize().map { String(format:"%02x",Int($0)) }.joined())
    }

    // True means that no more network tasks are needed for this job.
    @MainActor func advance(_ job: DiskJob, route: DiskRoute) async throws -> Bool {
        guard tasksByJob[job.id] == nil, !reconciling.contains(job.id) else { return false }
        guard let ledger else { throw DiskFailure.rejected }
        if let destination = job.destination { return try await upload(job,destination,route,ledger) }
        if let url = job.downloadURL { return try await download(job,url,route,ledger) }
        throw DiskFailure.rejected
    }

    @MainActor private func upload(_ job: DiskJob,_ destination: Destination,_ route: DiskRoute,_ ledger: TransferLedger) async throws -> Bool {
        let input = stage(job.id)
        var receipt: TransferReceipt
        if let stored = try ledger.read(job.id) { receipt = stored }
        else {
            let (size,hash) = try await Task.detached(priority:.utility) { try Self.readFile(input) }.value
            let chunk = max(route.isLocal ? 16 * 1024 * 1024 : 4 * 1024 * 1024, (size + 32767) / 32768)
            receipt = TransferReceipt(size:size,sha256:hash,partSize:chunk)
            try ledger.write(job.id,receipt)
        }
        let manifest: UploadManifest
        if let upload = receipt.upload {
            let (data,_) = try await control("/api/v2/uploads/" + upload,"GET",route:route)
            manifest = try JSONDecoder().decode(UploadManifest.self,from:data)
        } else {
            var values: [String:Any] = ["requestId":job.id,"source":destination.source,"folder":destination.path,
                "name":job.name,"size":receipt.size,"sha256":receipt.sha256,"partSize":receipt.partSize,"automatic":job.asset != nil]
            if (try? await routes.capabilities(route))?.autoFinishUploads == true {
                values["autoFinish"] = true
            }
            let (data,_) = try await control("/api/v2/uploads","POST",route:route,body:try JSONSerialization.data(withJSONObject:values))
            manifest = try JSONDecoder().decode(UploadManifest.self,from:data)
        }
        guard UUID(uuidString:Self.uuidForm(manifest.id)) != nil,
              receipt.upload == nil || receipt.upload == manifest.id,
              manifest.size == receipt.size, !manifest.complete || manifest.received == receipt.size,
              (1_048_576...67_108_864).contains(manifest.partSize),
              manifest.received >= 0, manifest.received <= manifest.size
        else { throw DiskFailure.rejected }
        let count = (receipt.size + manifest.partSize - 1) / manifest.partSize
        let known = Set(manifest.parts)
        guard manifest.parts.count == known.count, known.allSatisfy({ (0..<count).contains($0) })
        else { throw DiskFailure.rejected }
        receipt.upload = manifest.id
        receipt.partSize = manifest.partSize
        receipt.confirmed = manifest.received
        try ledger.write(job.id,receipt)
        report(job.id,receipt,route)
        if manifest.complete { return true }
        guard let number = (0..<count).first(where:{ !known.contains($0) }) else {
            onChecking?(job.id)
            let (data,_) = try await control("/api/v2/uploads/\(manifest.id)/finish","POST",route:route)
            let finished = try JSONDecoder().decode(UploadManifest.self,from:data)
            guard finished.complete, finished.id == manifest.id, finished.size == receipt.size,
                  finished.received == receipt.size else { throw DiskFailure.rejected }
            return true
        }
        if job.asset != nil && shouldDeferBackup?() == true { throw BackupDeferred() }
        let probe = try await self.request(Transfers.address("/api/v2/uploads/" + manifest.id),"PUT",route:route)
        let volume = try? directory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey])
        let spare = max(0,(volume?.volumeAvailableCapacityForImportantUsage ?? 0) - 32 * 1024 * 1024)
        let batchSize = Int(min(8,max(1,min(64 * 1024 * 1024,spare) / receipt.partSize)))
        let pending = Array((number..<count).lazy.filter { !known.contains($0) }.prefix(batchSize))
        let attempt = UUID().uuidString
        let chunk = receipt.partSize
        let total = receipt.size
        let files = try await Task.detached(priority:.utility) {
            var files: [PartFile] = []
            var prepared: [URL] = []
            do {
                for index in pending {
                    let target = input.deletingLastPathComponent().appendingPathComponent("v2-part-\(job.id)-\(attempt)-\(index)")
                    prepared.append(target)
                    let offset = index * chunk
                    let (_,hash) = try Self.readFile(input,start:offset,length:min(chunk,total-offset),output:target)
                    files.append(PartFile(number:index,url:target,checksum:hash))
                }
                return files
            } catch {
                for url in prepared { try? FileManager.default.removeItem(at:url) }
                throw error
            }
        }.value
        let transferRoute: DiskRoute
        do {
            transferRoute = try await routes.resolve()
            guard transferRoute.companionID == route.companionID, isRunnable?(job.id) != false else { throw CancellationError() }
            if job.asset != nil && shouldDeferBackup?() == true { throw BackupDeferred() }
        } catch {
            for file in files { try? FileManager.default.removeItem(at:file.url) }
            throw error
        }
        let session = background(transferRoute)
        for file in files {
            var request = probe
            request.url = transferRoute.backgroundURL(Transfers.address("/api/v2/uploads/\(manifest.id)/parts/\(file.number)"))
            request.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
            request.setValue(file.checksum,forHTTPHeaderField:"X-Part-SHA256")
            let task = session.uploadTask(with:request,fromFile:file.url)
            if job.asset != nil { task.priority = URLSessionTask.lowPriority }
            startTask(task,job.id,file.number,attempt:attempt)
        }
        report(job.id,receipt,transferRoute)
        return false
    }

    private static func uuidForm(_ text: String) -> String {
        guard text.count == 32 else { return "" }
        let c = Array(text)
        return [0..<8,8..<12,12..<16,16..<20,20..<32].map { String(c[$0]) }.joined(separator:"-")
    }

    @MainActor func clearVerification(_ id: String) throws {
        guard let ledger, var receipt = try ledger.read(id), receipt.verificationInProgress == true else { return }
        receipt.verificationInProgress = nil
        try ledger.write(id, receipt)
    }

    @MainActor func finishLocalDownload(_ job: DiskJob) async throws -> Bool {
        guard job.downloadURL != nil, let ledger, var receipt = try ledger.read(job.id),
              receipt.etag != nil, receipt.confirmed == receipt.size else { return false }
        let progress = incoming(job.id)
        let published = Transfers.documents.appendingPathComponent(String(job.id.prefix(8)) + "-" + job.name)
        let alreadyPublished = FileManager.default.fileExists(atPath:published.path)
        let file = alreadyPublished ? published : progress
        guard FileManager.default.fileExists(atPath:file.path) else { return false }
        try? FileManager.default.removeItem(at:stagedRange(job.id))
        guard receipt.verificationInProgress != true, job.phase != "Проверка файла" else {
            DiskDiagnostics.shared.record(.verificationInterrupted, bytes: receipt.size, jobID: job.id,
                                          computerID: job.computerID ?? "legacy")
            throw DiskFailure.verificationInterrupted
        }
        receipt.verificationInProgress = true
        try ledger.write(job.id, receipt)
        defer { try? clearVerification(job.id) }
        let verifyingSince = ProcessInfo.processInfo.systemUptime
        DiskDiagnostics.shared.record(.verificationStarted, bytes: receipt.size, jobID: job.id,
                                      computerID: job.computerID ?? "legacy")
        onChecking?(job.id)
        let verification = Task.detached(priority: .utility) { try Self.readFile(file) }
        let actual = try await withTaskCancellationHandler {
            try await verification.value
        } onCancel: {
            verification.cancel()
        }
        guard isRunnable?(job.id) == true else { throw CancellationError() }
        guard actual.0 == receipt.size, actual.1 == receipt.sha256 else {
            if !alreadyPublished {
                try FileManager.default.removeItem(at:progress)
                receipt.confirmed = 0
                try ledger.write(job.id,receipt)
            }
            throw DiskFailure.rejected
        }
        if !alreadyPublished { try FileManager.default.moveItem(at:progress,to:published) }
        downloadTimings.removeValue(forKey:job.id)
        speeds.removeValue(forKey:job.id)
        DiskDiagnostics.shared.record(.verificationFinished, bytes: receipt.size, jobID: job.id,
                                      durationMs: DownloadTiming.elapsed(since: verifyingSince),
                                      confirmedBytes: receipt.size, computerID: job.computerID ?? "legacy")
        Transfers.shared.syncDiagnostics()
        return true
    }

    @MainActor private func preparedDownload(_ id: String, query: [String: String], route: DiskRoute) async throws -> (HTTPURLResponse, DiskRoute) {
        var current = route
        while isRunnable?(id) != false {
            try Task.checkCancellation()
            let (_, response) = try await control("/api/v2/file", "HEAD", route: current, query: query, preparingDownload: true)
            if response.statusCode == 200 { return (response, current) }
            guard response.statusCode == 202 else { throw DiskFailure.rejected }
            let seconds = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
            try await Task.sleep(for: .seconds(max(1, min(seconds, 10))))
            // Hashing a large original can outlive the Wi-Fi connection. Use
            // the new verified address even while still polling for its ETag.
            guard isRunnable?(id) != false else { throw CancellationError() }
            current = try await routes.resolve()
            guard current.companionID == route.companionID else { throw CancellationError() }
        }
        throw CancellationError()
    }

    @MainActor private func download(_ job: DiskJob,_ url: URL,_ initialRoute: DiskRoute,_ ledger: TransferLedger) async throws -> Bool {
        guard let location = Transfers.downloadLocation(url) else { throw DiskFailure.rejected }
        let query = ["source":location.source,"path":location.path]
        let progress = incoming(job.id)
        let preparingSince = ProcessInfo.processInfo.systemUptime
        if downloadTimings[job.id] == nil {
            DiskDiagnostics.shared.record(.downloadPreparationStarted, jobID: job.id, route: initialRoute)
        }
        let (header, route) = try await preparedDownload(job.id, query: query, route: initialRoute)
        guard isRunnable?(job.id) != false else { throw CancellationError() }
        guard let etag = header.value(forHTTPHeaderField:"ETag"),let hash = header.value(forHTTPHeaderField:"X-File-SHA256"),
              etag == "\"" + hash + "\"", let value = header.value(forHTTPHeaderField:"X-File-Size"),
              let size = Int64(value),size >= 0 else { throw DiskFailure.rejected }
        let old = try ledger.read(job.id)
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DiskFailure.rejected
        }
        let block = Self.downloadBlockSize(tailnet: route.isTailnet)
        var receipt = TransferReceipt(size:size,sha256:hash,partSize:block,etag:etag)
        if let old, old.matchesDownload(receipt), old.confirmed >= 0, old.confirmed <= size, old.partSize > 0 {
            receipt = old
        } else { try? FileManager.default.removeItem(at:resumeFile(job.id)) }
        try? FileManager.default.removeItem(at:stagedRange(job.id))
        try Self.recoverDownloadProgress(&receipt, at: progress)
        try ledger.write(job.id,receipt)
        if downloadTimings[job.id] == nil || old?.matchesDownload(receipt) != true {
            downloadTimings[job.id] = DownloadTiming()
            DiskDiagnostics.shared.record(.downloadReady, bytes: size, jobID: job.id, route: route,
                durationMs: DownloadTiming.elapsed(since: preparingSince), confirmedBytes: receipt.confirmed)
        }
        report(job.id,receipt,route)
        if receipt.confirmed == size { return try await finishLocalDownload(job) }
        let fileURL = Transfers.address("/api/v2/file",query)
        var request = try await self.request(fileURL,"GET",route:route)
        let transferRoute = try await routes.resolve()
        guard transferRoute.companionID == route.companionID, isRunnable?(job.id) != false else { throw CancellationError() }
        request.url = transferRoute.backgroundURL(fileURL)
        let savedResume = (try? Data(contentsOf:resumeFile(job.id))).flatMap {
            try? PropertyListDecoder().decode(DownloadResume.self,from:$0)
        }
        // Resume data is opaque to us and bound to the exact URL and credential.
        // Never feed the system a resume blob belonging to a different route.
        let resume = savedResume.flatMap { $0.matches(request, receipt: receipt, tailnet: transferRoute.isTailnet) ? $0 : nil }
        // Keep an existing system task's boundaries. Only new requests adopt
        // the current policy, including when continuing a build 76 transfer.
        if resume == nil {
            Self.planDownload(&receipt, tailnet: transferRoute.isTailnet)
            try ledger.write(job.id, receipt)
        } else if transferRoute.isTailnet, receipt.needsBoundedRetry == true {
            receipt.needsBoundedRetry = nil
            try ledger.write(job.id, receipt)
        }
        request.setValue(Self.downloadRange(receipt, tailnet: transferRoute.isTailnet),forHTTPHeaderField:"Range")
        request.setValue(etag,forHTTPHeaderField:"If-Range")
        let session = background(transferRoute)
        let routeKey = transferRoute.backgroundIdentifier
        if downloadTimings[job.id]?.beginRequest(routeKey: routeKey, offset: receipt.confirmed) == true {
            DiskDiagnostics.shared.record(.downloadStarted, bytes: size, jobID: job.id, route: transferRoute,
                                          confirmedBytes: receipt.confirmed)
        }
        let task: URLSessionDownloadTask
        if let resume {
            task = session.downloadTask(withResumeData:resume.data)
        } else {
            task = session.downloadTask(with:request)
        }
        task.priority = URLSessionTask.highPriority
        try? FileManager.default.removeItem(at:resumeFile(job.id))
        let end = Self.downloadEnd(receipt, tailnet: transferRoute.isTailnet)
        startTask(task,job.id,receipt.confirmed,attempt:UUID().uuidString,downloadEnd:end,resumed:resume != nil)
        report(job.id,receipt,transferRoute)
        return false
    }

    static func planDownload(_ receipt: inout TransferReceipt, tailnet: Bool) {
        // Successive background tasks can be delayed. Checkpoint LAN only
        // after a failed request that the daemon cannot resume.
        if tailnet { receipt.needsBoundedRetry = nil }
        receipt.partSize = downloadBlockSize(tailnet: tailnet)
        receipt.boundedDownload = tailnet || receipt.needsBoundedRetry == true
        if receipt.needsBoundedRetry == true, receipt.size > 2 * 1024 * 1024 * 1024 {
            receipt.partSize = 512 * 1024 * 1024
        }
    }

    static func confirmDownloadProgress(_ receipt: inout TransferReceipt, end: Int64) {
        receipt.confirmed = end
        receipt.needsBoundedRetry = nil
    }

    static func downloadEnd(_ receipt: TransferReceipt, tailnet: Bool, legacy: Bool = false) -> Int64 {
        guard legacy || tailnet || receipt.boundedDownload == true else { return receipt.size }
        return receipt.confirmed + min(receipt.size - receipt.confirmed, receipt.partSize)
    }

    static func downloadRange(_ receipt: TransferReceipt, tailnet: Bool) -> String {
        let bounded = tailnet || receipt.boundedDownload == true
        let end = bounded ? String(downloadEnd(receipt, tailnet: tailnet) - 1) : ""
        return "bytes=\(receipt.confirmed)-\(end)"
    }

    static func downloadBlockSize(tailnet: Bool) -> Int64 {
        // More frequent checkpoints over a potentially metered remote link.
        (tailnet ? 16 : 64) * 1024 * 1024
    }

    enum DownloadPayloadError: Error {
        case invalidResume
    }

    static func recoverDownloadProgress(_ receipt: inout TransferReceipt, at partial: URL) throws {
        if !FileManager.default.fileExists(atPath:partial.path) {
            guard FileManager.default.createFile(atPath:partial.path,contents:nil,
                attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
            else { throw DiskFailure.rejected }
        }
        let file = try FileHandle(forWritingTo:partial)
        defer { try? file.close() }
        let physical = try file.seekToEnd()
        // A short file has lost committed bytes. An extra tail was never committed.
        if physical < UInt64(receipt.confirmed) { receipt.confirmed = 0 }
        if physical != UInt64(receipt.confirmed) {
            try file.truncate(atOffset:UInt64(receipt.confirmed))
            try file.synchronize()
        }
    }

    static func validateDownloadResponse(_ reply: HTTPURLResponse, receipt: TransferReceipt,
                                         end: Int64, resumed: Bool) throws {
        guard reply.statusCode == 206 || reply.statusCode == 200 else { throw DiskFailure.response(reply.statusCode) }
        let start = receipt.confirmed
        guard start >= 0, end > start, end <= receipt.size else { throw DiskFailure.rejected }
        guard let tag = receipt.etag, reply.value(forHTTPHeaderField:"ETag") == tag,
              reply.value(forHTTPHeaderField:"X-File-SHA256").map({ $0 == receipt.sha256 }) != false,
              reply.value(forHTTPHeaderField:"X-File-Size").map({ Int64($0) == receipt.size }) != false
        else { throw DiskFailure.response(412) }
        if reply.statusCode == 200 {
            guard start == 0, end == receipt.size else {
                if resumed { throw DownloadPayloadError.invalidResume }
                throw DiskFailure.response(412)
            }
            return
        }
        let replyRange = reply.value(forHTTPHeaderField:"Content-Range") ?? ""
        let prefix = "bytes "
        let suffix = "-\(end-1)/\(receipt.size)"
        if replyRange == prefix + String(start) + suffix { return }
        // A resumed task can report the last segment's range while delivering
        // the whole requested interval. The staged file must still have its full length.
        guard resumed else { throw DiskFailure.rejected }
        guard replyRange.hasPrefix(prefix), replyRange.hasSuffix(suffix),
              let resumedStart = Int64(replyRange.dropFirst(prefix.count).dropLast(suffix.count)),
              resumedStart >= start, resumedStart < end else { throw DownloadPayloadError.invalidResume }
    }

    static func prepareDownloadWrite(from range: URL, to partial: URL, start: Int64, end: Int64, resumed: Bool = false) throws {
        try Task.checkCancellation()
        let lengthError: Error = resumed ? DownloadPayloadError.invalidResume : DiskFailure.rejected
        if start == 0 {
            let file = try FileHandle(forWritingTo:range)
            defer { try? file.close() }
            guard try file.seekToEnd() == UInt64(end) else { throw lengthError }
            try file.synchronize()
            return
        }
        let input = try FileHandle(forReadingFrom:range)
        defer { try? input.close() }
        guard try input.seekToEnd() == UInt64(end - start) else { throw lengthError }
        try input.seek(toOffset:0)
        let output = try FileHandle(forWritingTo:partial)
        defer { try? output.close() }
        guard try output.seekToEnd() == UInt64(start) else { throw DiskFailure.rejected }
        var remaining = end - start
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, 1024 * 1024))
            let written = try autoreleasepool {
                guard let bytes = try input.read(upToCount:count), !bytes.isEmpty else { throw lengthError }
                try output.write(contentsOf:bytes)
                return bytes.count
            }
            remaining -= Int64(written)
        }
        try output.synchronize()
    }

    struct DownloadResume: Codable {
        let url: URL
        let etag: String
        let start: Int64
        let range: String?
        let authorization: String?
        let data: Data

        func matches(_ request: URLRequest, receipt: TransferReceipt, tailnet: Bool) -> Bool {
            guard url == request.url, etag == receipt.etag, start == receipt.confirmed, !data.isEmpty,
                  authorization == request.value(forHTTPHeaderField:"Authorization").map(ResumableTransfers.authorizationFingerprint)
            else { return false }
            let expected = ResumableTransfers.downloadRange(receipt, tailnet: tailnet)
            return range == expected || (range == nil && !tailnet && receipt.boundedDownload != true)
        }
    }

    private static func authorizationFingerprint(_ value: String) -> String {
        SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",Int($0)) }.joined()
    }

    private func startTask(_ task: URLSessionTask,_ id: String,_ start: Int64,attempt: String,
                           downloadEnd: Int64? = nil, resumed: Bool = false) {
        var description = "\(id):\(start):\(attempt)"
        if let downloadEnd { description += ":\(downloadEnd)" }
        if resumed { description += ":resume" }
        let firstTask = tasksByJob[id] == nil
        if firstTask {
            let now = ProcessInfo.processInfo.systemUptime
            let previous = speeds[id]
            speeds[id] = (now,0,previous.map { now - $0.0 < 8 ? $0.2 : 0 } ?? 0)
        }
        tasksByJob[id,default:[]].insert(description)
        task.taskDescription = description
        task.resume()
        if firstTask { onTaskStarted?(id,task is URLSessionDownloadTask) }
    }

    private func report(_ id: String,_ receipt: TransferReceipt,_ route: DiskRoute) {
        let speed = speeds[id].map { ProcessInfo.processInfo.systemUptime - $0.0 < 8 ? $0.2 : 0 } ?? 0
        onReading?(id,TransferReading(confirmed:receipt.confirmed,total:receipt.size,bytesPerSecond:speed,
                                     inFlight:bytesInFlight[id]?.values.reduce(0,+) ?? 0,
                                     connection:route.label,activeRequests:tasksByJob[id]?.count ?? 0))
    }

    private func speed(_ session: URLSession,_ task: URLSessionTask,_ bytes: Int64) {
        guard let slice = Slice(task), let key = task.taskDescription,
              tasksByJob[slice.id]?.contains(key) == true else { return }
        bytesInFlight[slice.id,default:[:]][key] = max(0,bytes)
        let now = ProcessInfo.processInfo.systemUptime
        let value = speeds[slice.id] ?? (now,0,0)
        if speeds[slice.id] == nil { speeds[slice.id] = value }
        let elapsed = now - value.0
        // Limit Keychain/SQLite reads as well as UI updates on the main
        // delegate queue. Record only the first observable body callback.
        let firstByte = bytes > 0 && downloadTimings[slice.id]?.awaitingFirstByte == true
        guard elapsed >= 0.4 || firstByte else { return }
        guard !isObsolete(session), isRunnable?(slice.id) != false,
              let receipt = try? ledger?.read(slice.id), let route = route(for:session) else { return }
        if firstByte, let reply = task.response as? HTTPURLResponse, [200,206].contains(reply.statusCode),
           route.acceptsBackgroundURL(reply.url),
           let delay = downloadTimings[slice.id]?.firstByte(now: now) {
            let confirmed = receipt.confirmed
            Task { @MainActor in
                DiskDiagnostics.shared.record(.downloadFirstByte, jobID: slice.id, route: route,
                                              durationMs: delay, confirmedBytes: confirmed)
            }
        }
        if elapsed < 0.4 { return }
        let total = bytesInFlight[slice.id]?.values.reduce(0,+) ?? 0
        let measured = Double(max(0,total - value.1)) / elapsed
        let smoothed = value.2 > 0 ? value.2 * 0.65 + measured * 0.35 : measured
        speeds[slice.id] = (now,total,smoothed)
        report(slice.id,receipt,route)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64,totalBytesExpectedToSend: Int64) { speed(session,task,totalBytesSent) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,totalBytesExpectedToWrite: Int64) { speed(session,downloadTask,totalBytesWritten) }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard !isObsolete(session), let route = route(for:session) else {
            completionHandler(.cancelAuthenticationChallenge,nil)
            return
        }
        let (disposition, credential) = route.evaluate(challenge)
        completionHandler(disposition,credential)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !isObsolete(session), let route = route(for:session),
              let slice = Slice(downloadTask), let key = downloadTask.taskDescription,
              acceptsCallback(slice,key), isRunnable?(slice.id) != false, downloadWrites[key] == nil else { return }
        do {
            guard let receipt = try ledger?.read(slice.id), receipt.confirmed == slice.start,
                  let reply = downloadTask.response as? HTTPURLResponse, route.acceptsBackgroundURL(reply.url)
            else { throw DiskFailure.rejected }
            let end = slice.downloadEnd ?? Self.downloadEnd(receipt, tailnet: route.isTailnet, legacy: slice.attempt == nil)
            try Self.validateDownloadResponse(reply, receipt:receipt, end:end, resumed:slice.resumed)
            let staged = stagedRange(slice.id)
            let partial = incoming(slice.id)
            try? FileManager.default.removeItem(at:staged)
            // Take ownership before the daemon removes its temporary file.
            try FileManager.default.moveItem(at:location,to:staged)
            try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath:staged.path)
            let operation = Task.detached(priority:.utility) {
                try Self.prepareDownloadWrite(from:staged,to:partial,start:slice.start,end:end,resumed:slice.resumed)
            }
            downloadWrites[key] = DownloadWrite(receipt:receipt,end:end,operation:operation)
        } catch { downloadErrors[key] = error }
    }

    @MainActor private func confirmDownloadWrite(_ pending: DownloadWrite, slice: Slice, route: DiskRoute) throws -> TransferReceipt {
        guard let ledger, var receipt = try ledger.read(slice.id), receipt.matchesDownload(pending.receipt),
              receipt.confirmed == slice.start else { throw DiskFailure.rejected }
        if slice.start == 0 {
            _ = try FileManager.default.replaceItemAt(incoming(slice.id),withItemAt:stagedRange(slice.id),
                                                      backupItemName:nil,options:.usingNewMetadataOnly)
        }
        Self.confirmDownloadProgress(&receipt, end:pending.end)
        try ledger.write(slice.id,receipt)
        if pending.end == receipt.size {
            let timing = downloadTimings.removeValue(forKey:slice.id)
            DiskDiagnostics.shared.record(.downloadReceived, bytes: receipt.size, jobID: slice.id, route: route,
                durationMs: timing?.transferDuration, confirmedBytes: receipt.confirmed)
        }
        return receipt
    }

    private func acceptsCallback(_ slice: Slice,_ key: String) -> Bool {
        if let current = tasksByJob[slice.id] { return current.contains(key) }
        guard isRunnable?(slice.id) == true else { return false }
        // iOS can replay completed system events before the new process calls allTasks.
        tasksByJob[slice.id] = [key]
        return true
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let slice = Slice(task), let key = task.taskDescription, let pending = downloadWrites[key] else {
            completeTask(session,task,error:error)
            return
        }
        if error != nil { pending.operation.cancel() }
        let identifier = session.configuration.identifier
        if let identifier { work[identifier,default:0] += 1 }
        Task { @MainActor in
            do {
                try await pending.operation.value
                if error == nil, !isObsolete(session), let route = route(for:session), tasksByJob[slice.id]?.contains(key) == true,
                   isRunnable?(slice.id) != false {
                    let receipt = try confirmDownloadWrite(pending,slice:slice,route:route)
                    bytesInFlight[slice.id]?.removeValue(forKey:key)
                    report(slice.id,receipt,route)
                }
            } catch { downloadErrors[key] = error }
            downloadWrites.removeValue(forKey:key)
            try? FileManager.default.removeItem(at:stagedRange(slice.id))
            completeTask(session,task,error:error)
            if let identifier {
                work[identifier,default:0] -= 1
                finishEvents(identifier)
            }
        }
    }

    private func completeTask(_ session: URLSession,_ task: URLSessionTask,error: Error?) {
        guard !isObsolete(session), let route = route(for:session), let slice = Slice(task) else { return }
        guard let key = task.taskDescription else { return }
        let identifier = session.configuration.identifier
        let moving = movingTasks.remove(key) != nil
        if task is URLSessionUploadTask {
            let uploadPart = slice.attempt.map { directory.appendingPathComponent("v2-part-\(slice.id)-\($0)-\(slice.start)") }
            if let uploadPart { try? FileManager.default.removeItem(at:uploadPart) }
        }
        guard acceptsCallback(slice,key), tasksByJob[slice.id]?.remove(key) != nil else { return }
        let stagedError = downloadErrors.removeValue(forKey:key)
        let routeCancellation = moving && (error as? URLError)?.code == .cancelled
        var result: Error? = routeCancellation ? nil : (error ?? stagedError)
        if task is URLSessionDownloadTask {
            // The daemon may deliver a completion after a process restart.
            // Only a durable receipt, never HTTP 2xx alone, advances our queue.
            let confirmed = (try? ledger?.read(slice.id))?.confirmed ?? 0
            let committed = slice.downloadEnd.map { confirmed >= $0 } ?? (confirmed > slice.start)
            let networkError = error as? URLError
            if TransferRecovery.interruptedDownload(stillRunning: isRunnable?(slice.id) == true,
                handover: routeCancellation, committed: committed,
                error: networkError?.code, hasOtherError: (stagedError != nil && !(stagedError is CancellationError))
                    || (error != nil && networkError == nil)) {
                result = URLError(.networkConnectionLost)
            }
        }
        if let reply = task.response as? HTTPURLResponse {
            if !route.acceptsBackgroundURL(reply.url) { result = DiskFailure.rejected }
            else if !(200..<300).contains(reply.statusCode) {
                if reply.statusCode == 401 { DiskDeviceKey.clear(task.originalRequest?.value(forHTTPHeaderField:"Authorization").map { String($0.dropFirst(7)) }) }
                if task is URLSessionDownloadTask && reply.statusCode == 409 {
                    result = DiskFailure.response(412)
                } else { result = TransferBusy.failure(reply) }
            } else if task is URLSessionUploadTask && result == nil,
                      let ledger, let receipt = try? ledger.read(slice.id) {
                // Keep this part visible until the next manifest replaces local estimates.
                bytesInFlight[slice.id,default:[:]][key] = min(receipt.partSize,receipt.size-slice.start*receipt.partSize)
                report(slice.id,receipt,route)
            }
        }
        if !routeCancellation, task is URLSessionDownloadTask, isRunnable?(slice.id) == true {
            if error == nil, slice.resumed, result is DownloadPayloadError {
                // The same blob cannot safely reconstruct this range. Retry one
                // fresh request from the committed offset via the normal backoff.
                try? FileManager.default.removeItem(at:resumeFile(slice.id))
                result = URLError(.networkConnectionLost)
            }
            if let failure = result as? URLError, failure.code != .cancelled {
                let blob = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                let saved = !slice.resumed && (blob.map { saveResume($0,task,slice,route:route) } ?? false)
                if route.isLocal, !saved, let ledger, var receipt = try? ledger.read(slice.id),
                   receipt.confirmed == slice.start {
                    receipt.needsBoundedRetry = true
                    try? ledger.write(slice.id,receipt)
                }
            }
        }
        if let error = error as? URLError, error.code != .cancelled, isRunnable?(slice.id) != false {
            log.notice("Network transfer ended with code \(error.code.rawValue) and background cancellation \(String(describing:error.backgroundTaskCancelledReason),privacy:.public)")
        }
        if let result {
            bytesInFlight[slice.id]?.removeValue(forKey:key)
            batchErrors[slice.id] = result
        }
        guard tasksByJob[slice.id]?.isEmpty == true else { return }
        tasksByJob.removeValue(forKey:slice.id)
        guard reconciling.insert(slice.id).inserted else { return }
        if let identifier { work[identifier,default:0] += 1 }
        Task { @MainActor in
            if error is URLError, (error as? URLError)?.code != .cancelled { routes.failed(route) }
            // The first callback after a cold wake may not represent the only task.
            // Reconcile the daemon before asking the server to plan another batch.
            _ = await recover()
            reconciling.remove(slice.id)
            if tasksByJob[slice.id] == nil {
                bytesInFlight.removeValue(forKey:slice.id)
                let outcome = batchErrors.removeValue(forKey:slice.id)
                await resume?(slice.id,outcome)
            }
            if let identifier {
                work[identifier,default:0] -= 1
                finishEvents(identifier)
            }
        }
    }

    @discardableResult
    private func saveResume(_ blob: Data,_ task: URLSessionTask,_ slice: Slice,route: DiskRoute) -> Bool {
        guard let request = task.originalRequest, let url = request.url,
              let receipt = try? ledger?.read(slice.id), let etag = receipt.etag,
              receipt.confirmed == slice.start,
              route.acceptsBackgroundURL(url),
              request.value(forHTTPHeaderField:"If-Range") == etag,
              let authorization = request.value(forHTTPHeaderField:"Authorization") else { return false }
        let value = DownloadResume(url:url,etag:etag,start:slice.start,range:request.value(forHTTPHeaderField:"Range"),
            authorization:Self.authorizationFingerprint(authorization),data:blob)
        guard value.matches(request, receipt:receipt, tailnet:route.isTailnet) else { return false }
        do {
            try PropertyListEncoder().encode(value).write(to:resumeFile(slice.id),
                options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let identifier = session.configuration.identifier { ended.insert(identifier); finishEvents(identifier) }
    }
}
