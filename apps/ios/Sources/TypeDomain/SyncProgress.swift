import Foundation

/// The steps of one sync, as the status names them.
public enum SyncStage: Int, CaseIterable, Comparable, Sendable {
    case connecting, gettingChanges, sendingChanges, recordings

    public var label: String {
        switch self {
        case .connecting: "Connecting"
        case .gettingChanges: "Getting changes"
        case .sendingChanges: "Sending changes"
        case .recordings: "Recordings"
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Core's live Git transfer progress (`getGitSyncProgress`).
public struct TransferProgress: Decodable, Equatable, Sendable {
    /// "idle", "receiving", "indexing" or "pushing".
    public var phase: String
    public var objects_done: Int
    public var objects_total: Int
    public var bytes: Int
    public var remote_text: String

    public init(phase: String, objects_done: Int = 0, objects_total: Int = 0, bytes: Int = 0, remote_text: String = "") {
        self.phase = phase; self.objects_done = objects_done; self.objects_total = objects_total
        self.bytes = bytes; self.remote_text = remote_text
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(phase: try values.decode(String.self, forKey: .phase),
                  objects_done: try values.decodeIfPresent(Int.self, forKey: .objects_done) ?? 0,
                  objects_total: try values.decodeIfPresent(Int.self, forKey: .objects_total) ?? 0,
                  bytes: try values.decodeIfPresent(Int.self, forKey: .bytes) ?? 0,
                  remote_text: try values.decodeIfPresent(String.self, forKey: .remote_text) ?? "")
    }

    private enum CodingKeys: String, CodingKey { case phase, objects_done, objects_total, bytes, remote_text }

    /// The step this shows. Core marks a fetch "receiving" before the tunnel
    /// and SSH are up, so until the desktop answers (objects, bytes or its
    /// progress text) the phone is still connecting.
    var stage: SyncStage? {
        switch phase {
        case "receiving":
            objects_total > 0 || objects_done > 0 || bytes > 0 || !remote_text.isEmpty ? .gettingChanges : nil
        case "indexing": .gettingChanges
        case "pushing": .sendingChanges
        default: nil
        }
    }

    var fraction: Double? {
        objects_total > 0 ? min(1, Double(objects_done) / Double(objects_total)) : nil
    }
}

/// What the status shows of a running sync: the steps and where it is.
public struct SyncActivity: Equatable, Sendable {
    public let stages: [SyncStage]
    public let current: SyncStage
    /// How far the current step is, 0…1; nil when that cannot be told.
    public let fraction: Double?

    /// The whole sync, 0…1, for a system progress display.
    public var overall: Double {
        let index = stages.firstIndex(of: current) ?? 0
        return (Double(index) + (fraction ?? 0)) / Double(max(1, stages.count))
    }
}

/// One sync's steps over time: Connecting, Getting changes, Sending changes,
/// then Recordings. Derived from core's transfer phases, without counts as
/// text. Each step stays up a moment so a quick sync does not flash; a step
/// that passed too fast to be seen still shows, briefly, as done.
public struct SyncProgress: Equatable, Sendable {
    /// The least time each step is shown.
    public static let hold: TimeInterval = 0.4

    public let stages: [SyncStage]
    /// When each step really began, in order; a skipped one began with the next.
    private var began: [Date]
    private var fractions: [Double?]
    private var notesDone = false
    private var ended: Date?

    /// `recordings`: the audio pass follows the notes (not in the background).
    public init(at start: Date, recordings: Bool) {
        stages = recordings ? SyncStage.allCases : [.connecting, .gettingChanges, .sendingChanges]
        began = [start]
        fractions = [nil]
    }

    /// Core's transfer progress, read while the Git cycle runs.
    public mutating func observe(_ transfer: TransferProgress, at time: Date) {
        guard !notesDone, let stage = transfer.stage else { return }
        reach(stage, at: time)
        guard let index = stages.firstIndex(of: stage), index == began.count - 1,
              let fraction = transfer.fraction else { return }
        // A bar only moves forward (indexing restarts the count after receiving).
        fractions[index] = max(fractions[index] ?? 0, fraction)
    }

    /// The Git cycle succeeded: the notes are synced.
    public mutating func notesSynced(at time: Date) {
        notesDone = true
        reach(.sendingChanges, at: time)
        fractions[began.count - 1] = 1
        if !stages.contains(.recordings) { ended = time }
    }

    /// The recordings pass runs (or was already running) after the notes.
    public mutating func recordingsBegan(at time: Date) {
        guard notesDone else { return }
        reach(.recordings, at: time)
    }

    public mutating func recordingsEnded(at time: Date) {
        guard ended == nil, began.count == stages.count, stages.last == .recordings else { return }
        ended = time
    }

    /// What shows at `now`, or nil once every step has been shown.
    public func activity(at now: Date) -> SyncActivity? {
        // A step shows from when it began, but not before the one before it
        // has had its moment.
        var starts: [Date] = []
        for (index, time) in began.enumerated() {
            starts.append(index == 0 ? time : max(time, starts[index - 1].addingTimeInterval(Self.hold)))
        }
        if let ended, let last = starts.last, now >= max(ended, last.addingTimeInterval(Self.hold)) { return nil }
        let shown = starts.lastIndex { $0 <= now } ?? 0
        let live = shown == began.count - 1 && ended == nil
        return SyncActivity(stages: stages, current: stages[shown], fraction: live ? fractions[shown] : 1)
    }

    /// Where the sync really is, without holding: nil once it has ended.
    public var latest: SyncActivity? {
        guard ended == nil else { return nil }
        return SyncActivity(stages: stages, current: stages[began.count - 1], fraction: fractions[began.count - 1])
    }

    private mutating func reach(_ stage: SyncStage, at time: Date) {
        guard let index = stages.firstIndex(of: stage) else { return }
        while began.count <= index {
            began.append(time)
            fractions.append(nil)
        }
    }
}
