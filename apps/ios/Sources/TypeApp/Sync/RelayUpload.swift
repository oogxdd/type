import Foundation
import TypeDomain

/// Relay uploads that go on after Type is suspended: a bundle core prepared
/// (`RelayMailbox.exchange`) is POSTed over HTTPS by a background URLSession.
/// The transfer is owned by iOS once resumed. Beside each bundle in
/// Application Support/TypeSwift/Relay uploads a receipt file (`Pending`)
/// survives both loss of the response and a process restart; both go when
/// the relay confirms the revision, and its recordings leave `RecordingOutbox`.
@MainActor final class RelayUpload: NSObject, URLSessionTaskDelegate {
    /// Core's `prepared_upload`: the bundle's file name and where to send it.
    struct Prepared: Codable, Sendable {
        let filename: String
        let url: URL
        let token: String
        let manifest: String
        let revision: UInt64
        let recordings: [String]
    }

    private struct Pending: Codable {
        let upload: Prepared
        let profileID: String
        let localRoot: String
        var nextAttempt: Date
    }

    static let shared = RelayUpload()
    private static var folder: URL { Library.root.appendingPathComponent("Relay uploads", isDirectory: true) }
    private static var identifier: String {
        (Bundle.main.bundleIdentifier ?? "com.digital.type.swift.dev") + ".relay-upload"
    }
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    private var completion: (() -> Void)?
    private var reconnecting = false

    /// False for a day after the relay or core refused an HTTPS upload
    /// (`deferHTTPS`): deliveries then use the relay connection alone.
    var canPrepare: Bool {
        let retry = UserDefaults.standard.object(forKey: "relayHTTPSRetryAfter") as? Date
        return retry.map { $0 <= .now } ?? true
    }

    func deferHTTPS() {
        UserDefaults.standard.set(Date(timeIntervalSinceNow: 24 * 60 * 60), forKey: "relayHTTPSRetryAfter")
    }

    func enqueue(_ upload: Prepared, scope: RecordingOutbox.Scope) throws {
        let file = Self.folder.appendingPathComponent(upload.filename)
        try (file as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
        let pending = Pending(upload: upload, profileID: scope.profileID, localRoot: scope.localRoot, nextAttempt: .now)
        try save(pending)
        start(pending)
    }

    /// Recover suspended tasks and an enqueue interrupted after saving its
    /// receipt file but before calling resume().
    func restore(scope: RecordingOutbox.Scope) async -> Bool {
        guard !reconnecting else { return true }
        reconnecting = true
        defer { reconnecting = false }

        removeAbandonedFiles()
        let pending = items().filter { $0.profileID == scope.profileID && $0.localRoot == scope.localRoot }
        guard !pending.isEmpty else { return false }
        let tasks = await session.allTasks
        for item in pending {
            let filename = item.upload.filename
            // A delegate event may have completed the job during the await.
            guard load(filename) != nil else { continue }
            if let task = tasks.first(where: { $0.taskDescription == filename }) {
                if task.state == .suspended { task.resume() }
            } else if item.nextAttempt <= .now {
                start(item)
            }
        }
        return items().contains { $0.profileID == scope.profileID && $0.localRoot == scope.localRoot }
    }

    func cancel(scope: RecordingOutbox.Scope) async {
        let pending = items().filter { $0.profileID == scope.profileID && $0.localRoot == scope.localRoot }
        guard !pending.isEmpty else { return }
        let names = Set(pending.map { $0.upload.filename })
        for task in await session.allTasks {
            if let filename = task.taskDescription, names.contains(filename) { task.cancel() }
        }
        pending.forEach(discard)
    }

    /// iOS launched Type because the session's transfers ended.
    func wake(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.identifier else { completionHandler(); return }
        completion = completionHandler
        _ = session
    }

    private func start(_ pending: Pending) {
        let upload = pending.upload
        let file = Self.folder.appendingPathComponent(upload.filename)
        do { _ = try FileManager.default.attributesOfItem(atPath: file.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            discard(pending)
            return
        } catch { return }
        var request = URLRequest(url: upload.url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(upload.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let task = session.uploadTask(with: request, fromFile: file)
        task.taskDescription = upload.filename
        task.resume()
        QuickRecordingLog.add("Queued background HTTPS publication (\(upload.recordings.count) recordings)")
    }

    private func items() -> [Pending] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []
        return names.filter { $0.hasPrefix("relay-") && $0.hasSuffix(".bundle.json") }
            .compactMap { load(String($0.dropLast(5))) }
    }

    private func load(_ filename: String) -> Pending? {
        guard filename.hasPrefix("relay-"), filename.hasSuffix(".bundle"), !filename.contains("/") else { return nil }
        let metadata = Self.folder.appendingPathComponent(filename + ".json")
        guard let data = try? Data(contentsOf: metadata) else { return nil }
        return try? JSONDecoder().decode(Pending.self, from: data)
    }

    private func save(_ pending: Pending) throws {
        let metadata = Self.folder.appendingPathComponent(pending.upload.filename + ".json")
        try JSONEncoder().encode(pending).write(
            to: metadata, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Bundles core wrote that never got a receipt file, after two days.
    private func removeAbandonedFiles() {
        let files = FileManager.default
        let cutoff = Date(timeIntervalSinceNow: -48 * 60 * 60)
        let names = (try? files.contentsOfDirectory(atPath: Self.folder.path)) ?? []
        for name in names where name.hasPrefix("relay-") && name.hasSuffix(".bundle") {
            guard !names.contains(name + ".json") else { continue }
            let file = Self.folder.appendingPathComponent(name)
            guard let attributes = try? files.attributesOfItem(atPath: file.path),
                  let modified = attributes[.modificationDate] as? Date,
                  modified < cutoff else { continue }
            try? files.removeItem(at: file)
        }
    }

    private func discard(_ pending: Pending) {
        let filename = pending.upload.filename
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(filename + ".json"))
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(filename))
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let filename = task.taskDescription else { return }
        let response = task.response as? HTTPURLResponse
        let status = error == nil ? response?.statusCode : nil
        let origin = response?.url
        let revision = response?.value(forHTTPHeaderField: "Type-Relay-Revision").flatMap(UInt64.init)
        let manifest = response?.value(forHTTPHeaderField: "Type-Relay-Manifest")
        // URLSession delivers completion and then didFinishEvents on the same
        // delegate queue. Dispatch both to the serial main queue in that order.
        DispatchQueue.main.async { [self] in
            finished(filename: filename, status: status, origin: origin, revision: revision, manifest: manifest)
        }
    }

    private func finished(filename: String, status: Int?, origin: URL?, revision: UInt64?, manifest: String?) {
        defer { SyncWake.ensureRecordingWake() }
        guard var pending = load(filename) else { return }
        let upload = pending.upload
        if status == 204, origin == upload.url, revision == upload.revision, manifest == upload.manifest {
            do {
                try RecordingOutbox.finish(Set(upload.recordings), profileID: pending.profileID, localRoot: pending.localRoot)
                discard(pending)
                for id in upload.recordings {
                    QuickRecordingLog.add("Relay confirmed HTTPS revision \(upload.revision) (\(id))")
                }
                return
            } catch {
                // Replaying the same immutable publication retrieves the receipt.
            }
        }
        if let status, [400, 401, 403, 404, 409, 413, 422].contains(status) {
            // The next exchange checks the authenticated head and can repack
            // against it. A conflict can also mean an earlier receipt was lost.
            discard(pending)
            if status != 409 { deferHTTPS() }
            QuickRecordingLog.add("Relay HTTPS publication needs a new attempt (HTTP \(status))")
            return
        }
        pending.nextAttempt = Date(timeIntervalSinceNow: BackgroundRefresh.delay)
        try? save(pending)
        QuickRecordingLog.add("Relay HTTPS publication pending")
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [self] in
            let handler = completion
            completion = nil
            handler?()
        }
    }
}
