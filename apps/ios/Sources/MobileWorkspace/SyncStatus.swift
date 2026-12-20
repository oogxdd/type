import SwiftUI

/// Where sync stands, as the owner reports it (the full app's auto-sync).
/// Without it the paper keeps its own "Syncing…"/"Synced" for Sync now.
public struct SyncInfo: Equatable, Sendable {
    /// A running sync's steps: which one it is on and how far.
    public struct Steps: Equatable, Sendable {
        /// "Connecting", "Getting changes", "Sending changes", "Recordings".
        public var titles: [String]
        public var current: Int
        /// The current step's share done, 0…1; nil when it cannot be told.
        public var fraction: Double?

        public init(titles: [String], current: Int, fraction: Double?) {
            self.titles = titles; self.current = current; self.fraction = fraction
        }
    }

    public var paired: Bool
    public var relay: Bool
    public var relayConfigured: Bool
    /// The relay holds the library's key (not end-to-end encrypted).
    public var relayTrusted: Bool
    public var desktopConfigured: Bool
    public var desktop: String?
    /// How the phone reached the desktop last: "direct" or "via relay".
    public var route: String?
    /// "Saved on phone", "Syncing…", "Waiting for computer", "Synced".
    public var state: String?
    /// While a sync runs (held a moment each, so a quick one does not flash).
    public var steps: Steps?
    /// While pairing runs: the first one brings the desktop's notes.
    public var pairing: Steps?
    /// Notes the last sync brought or removed.
    public var updated: Int
    public var lastSynced: Date?
    /// Why the last sync failed and what to do, while waiting.
    public var problem: String?
    public var hint: String?
    /// The recordings line ("Recordings transferred").
    public var recordings: String?

    public init(paired: Bool, relay: Bool = false, relayConfigured: Bool = false, relayTrusted: Bool = false,
                desktopConfigured: Bool = false, desktop: String? = nil, route: String? = nil, state: String? = nil,
                steps: Steps? = nil, pairing: Steps? = nil, updated: Int = 0, lastSynced: Date? = nil,
                problem: String? = nil, hint: String? = nil, recordings: String? = nil) {
        self.relay = relay
        self.relayConfigured = relayConfigured
        self.relayTrusted = relayTrusted
        self.desktopConfigured = desktopConfigured
        self.paired = paired; self.desktop = desktop; self.route = route; self.state = state
        self.steps = steps; self.pairing = pairing; self.updated = updated; self.lastSynced = lastSynced
        self.problem = problem; self.hint = hint; self.recordings = recordings
    }

    /// Anything to say under the Sync rows: paired, pairing, or why
    /// pairing did not finish.
    public var hasStatus: Bool { paired || pairing != nil || problem != nil }
}

/// The quiet status under the Sync rows: while syncing, the current step
/// with a thin bar (the Sync panel lists every step); otherwise the state
/// (and when it last synced), what to do when waiting, and the recordings line.
struct SyncStatusLines: View {
    let info: SyncInfo
    var font: Font = .footnote
    /// The Sync panel: all steps, done, current and to come.
    var detailed = false

    var body: some View {
        // Relative times refresh on their own, a minute at a time.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 3) {
                if let steps = info.pairing ?? (info.paired ? info.steps : nil) {
                    if detailed { StepList(steps: steps).padding(.vertical, 2) }
                    else { CurrentStep(steps: steps) }
                } else if let headline = headline(context.date) {
                    Text(headline)
                }
                if let problem = info.problem {
                    Text(info.hint ?? problem).foregroundStyle(.tertiary)
                        .accessibilityHint(problem)
                }
                if let recordings = info.recordings { Text(recordings) }
            }
            .font(font).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headline(_ now: Date) -> String? {
        guard info.paired else { return nil }
        var parts: [String] = []
        if let state = info.state { parts.append(state) }
        if info.state != "Syncing…", let last = info.lastSynced {
            let ago = now.timeIntervalSince(last) < 60 ? "just now"
                : last.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
            parts.append(info.state == "Synced" ? ago : "last synced \(ago)")
        }
        if info.state == "Synced", info.updated > 0 {
            parts.append(info.updated == 1 ? "1 note updated" : "\(info.updated) notes updated")
        }
        if parts.isEmpty { return info.desktop }
        return parts.joined(separator: " · ")
    }
}

/// The menu: a thin bar and the step it is on.
private struct CurrentStep: View {
    let steps: SyncInfo.Steps

    var body: some View {
        HStack(spacing: 10) {
            SyncBar(fraction: steps.fraction).frame(width: 56)
            Text(steps.titles[steps.current])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Syncing: \(steps.titles[steps.current])")
        .accessibilityValue(steps.fraction.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}

/// The Sync panel: done ✓, the current one with its bar, the rest to come.
private struct StepList: View {
    let steps: SyncInfo.Steps

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.titles.enumerated()), id: \.offset) { index, title in
                HStack(spacing: 8) {
                    Image(systemName: index < steps.current ? "checkmark" : index == steps.current ? "circle.fill" : "circle")
                        .font(.system(size: index == steps.current ? 7 : 9, weight: .semibold))
                        .frame(width: 14)
                    Text(title)
                    if index == steps.current {
                        Spacer(minLength: 12)
                        SyncBar(fraction: steps.fraction).frame(maxWidth: 96)
                    }
                }
                .foregroundStyle(index < steps.current ? AnyShapeStyle(.secondary)
                                 : index == steps.current ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Syncing: \(steps.titles[steps.current]), step \(steps.current + 1) of \(steps.titles.count)")
        .accessibilityValue(steps.fraction.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}

/// A thin progress bar: filled to `fraction`, or a sliding segment when
/// the share cannot be told.
private struct SyncBar: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let fraction {
                    Capsule().fill(.secondary)
                        .frame(width: max(3, width * fraction))
                        .animation(.easeOut(duration: 0.25), value: fraction)
                } else if reduceMotion {
                    Capsule().fill(.tertiary)
                } else {
                    TimelineView(.animation) { context in
                        let period = 1.4
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        let segment = width * 0.35
                        Capsule().fill(.secondary)
                            .frame(width: segment)
                            .offset(x: -segment + (width + segment) * phase)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
