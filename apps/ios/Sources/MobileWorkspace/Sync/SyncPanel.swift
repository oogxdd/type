// Sync's place in the workspace: the panel under a left swipe from the page
// being written, and the Sync rows at the bottom of the menu. Pairing itself
// is a pushed page (`SyncSetupView`).

import SwiftUI

/// What the Sync rows and the panel show and do. `PaperWorkspace` makes it.
struct SyncControls {
    /// The app's sync state; nil in an app that has none (TypeCapture), where
    /// `configured`, `desktop` and `status` stand in for it.
    let source: (() -> SyncInfo?)?
    let configured: Bool
    let desktop: String?
    let status: String?
    let syncNow: () async -> Void
    /// Opens the pairing page, with the camera on when `scan` is true.
    let openSetup: (_ scan: Bool) -> Void

    /// Paired with a desktop, as the owner reports it when it does.
    func isPaired(_ info: SyncInfo?) -> Bool { info?.paired ?? configured }
    func desktopName(for info: SyncInfo?) -> String? { source == nil ? desktop : info?.desktop }
}

/// Reads the owner's sync state in its own body, so only what shows it
/// re-renders while a sync reports its steps.
struct SyncReader<Content: View>: View {
    let source: (() -> SyncInfo?)?
    @ViewBuilder let content: (SyncInfo?) -> Content
    var body: some View { content(source?()) }
}

/// Sync now, Sync settings and the status, as the menu shows them.
struct SyncMenuRows: View {
    let sync: SyncControls

    var body: some View {
        SyncReader(source: sync.source) { info in
            let paired = sync.isPaired(info)
            if paired {
                Button { Task { await sync.syncNow() } } label: {
                    PanelRowLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                }
            }
            Button { sync.openSetup(!paired) } label: {
                if paired { PanelRowLabel("Sync settings", icon: "slider.horizontal.3") }
                else { PanelRowLabel("Sync", icon: "arrow.triangle.2.circlepath") }
            }
            let detail = sync.status ?? sync.desktop
            if let info, info.hasStatus {
                SyncStatusLines(info: info)
            } else if info == nil, let detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Divider().padding(.top, paired || info?.hasStatus == true || detail != nil ? 12 : 0)
        }
    }
}

/// Swipe left from the paper: the desktop, the sync's steps and the queue.
struct SyncPanel: View {
    let sync: SyncControls
    /// Pages waiting to be sent; nil in an app without a queue.
    let pending: Int?
    let enabled: Bool
    let close: () -> Void

    var body: some View {
        SyncReader(source: sync.source) { info in
            let paired = sync.isPaired(info)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Sync").font(.title2.weight(.semibold))
                    Spacer()
                    PaperIconButton("Return to note", "xmark", action: close)
                }.padding(.bottom, 22)
                VStack(alignment: .leading, spacing: 6) {
                    desktop(info, paired: paired)
                    if let info, showsSteps(info) {
                        SyncStatusLines(info: info, font: .subheadline, detailed: true)
                    } else {
                        Text(sync.status ?? (paired ? "Notes sync with this desktop." : "Pair with Type on your Mac to send notes."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let pending {
                        Text(pending == 0 ? "Nothing queued" : "\(pending) queued")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Divider().padding(.top, 16)
                if paired {
                    Button { Task { await sync.syncNow() } } label: {
                        PanelRowLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                    }
                }
                Button { sync.openSetup(!paired) } label: {
                    if paired { PanelRowLabel("Sync settings", icon: "slider.horizontal.3") }
                    else { PanelRowLabel("Pair desktop", icon: "qrcode.viewfinder") }
                }
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .buttonStyle(.plain).disabled(!enabled)
        }
    }

    private func desktop(_ info: SyncInfo?, paired: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(paired ? sync.desktopName(for: info) ?? "Paired desktop" : "Not paired",
                  systemImage: paired ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                .font(.headline)
            // How the last sync reached it: "direct" or "via relay".
            if paired, let route = info?.route {
                Text(route).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Whether the state has more to say than the panel's fallback sentence.
    private func showsSteps(_ info: SyncInfo) -> Bool {
        info.pairing != nil || (!info.paired && info.problem != nil)
            || (info.paired && (info.state != nil || info.lastSynced != nil || info.steps != nil))
    }
}
