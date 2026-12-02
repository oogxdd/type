import AVFoundation
import SwiftUI
import VisionKit

/// Pairing, pushed from the menu or the Sync panel like Settings; swipe
/// back (or pair) to return. Leaving does not stop a pairing under way.
struct SyncSetupView: View {
    let connection: DesktopConnection
    let paired: Bool
    let desktop: String?
    @Binding var invitation: URL?
    let scanOnOpen: Bool
    /// The owner's pairing steps while one runs, also after coming back.
    var progress: SyncInfo.Steps? = nil
    let pair: (String) async throws -> Void

    private enum Mode { case setup, camera, paste, invitation }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var mode = Mode.setup
    @State private var link = ""
    @State private var notice: String?
    @State private var working = false
    @State private var denied = false
    @State private var shown = false

    private var busy: Bool { working || progress != nil }

    var body: some View {
            Form {
                if busy {
                    Section {
                        if let progress {
                            SyncStatusLines(info: SyncInfo(paired: false, pairing: progress), font: .body, detailed: true)
                        } else {
                            HStack(spacing: 12) { ProgressView(); Text("Pairing with desktop…") }
                        }
                    } footer: {
                        if progress != nil {
                            Text("The first pairing brings the desktop's notes to this phone. You can go back: pairing goes on, with its progress under Sync in the menu.")
                        }
                    }
                } else {
                    if mode == .camera {
                        Section {
                            QRScanner { value in
                                guard connection.invitation(from: value) != nil else {
                                    notice = "Point at the Type pairing code in desktop Settings → Sync."
                                    return false
                                }
                                submit(value)
                                return true
                            } unavailable: {
                                mode = .setup
                                notice = "Camera unavailable. Paste a pairing link to continue."
                            }
                            .frame(height: 260)
                            .listRowInsets(EdgeInsets())
                        } footer: { Text("Point at the QR code in desktop Settings → Sync.") }
                    } else if mode == .invitation, let target = connection.invitation(from: link) {
                        LabeledContent("Desktop", value: target.desktop)
                        Button("Pair desktop") { submit(link) }
                    } else {
                        if paired { LabeledContent("Paired desktop", value: desktop ?? "Desktop") }
                        Button { Task { await openCamera() } } label: { Label("Scan desktop QR", systemImage: "qrcode.viewfinder") }
                    }
                    if mode == .paste {
                        SecureField("Paste pairing link", text: $link)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Pair desktop") { submit(link) }.disabled(link.isEmpty)
                    } else if mode != .invitation {
                        Button("Paste pairing link") { mode = .paste; notice = nil }
                    }
                    if mode == .setup {
                        Button("Copy sync diagnostics") {
                            UIPasteboard.general.string = connection.syncDiagnostics
                            notice = "Sync diagnostics copied."
                        }
                    }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    if denied {
                        Button("Open iOS Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                    }
                }
            }
            .navigationTitle(paired ? "Sync settings" : "Sync").navigationBarTitleDisplayMode(.inline)
            // Returns on its own when pairing finishes, if still shown.
            .onAppear { shown = true }
            .onDisappear { shown = false }
        .onChange(of: invitation, initial: true) { _, url in
            guard let url, !busy else { return }
            link = url.absoluteString
            if connection.invitation(from: link) != nil { mode = .invitation; notice = nil }
            else { mode = .setup; notice = "This code is missing pairing details. Get a fresh code from the desktop." }
        }
        .task { if scanOnOpen && invitation == nil { await openCamera() } }
    }

    private func openCamera() async {
        notice = nil
        guard DataScannerViewController.isSupported else {
            notice = "This device has no supported camera. Paste the link from desktop Settings → Sync."
            return
        }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard !Task.isCancelled, !busy, mode != .invitation else { return }
        denied = !granted
        guard granted && DataScannerViewController.isAvailable else {
            notice = granted ? "Camera unavailable. Paste a pairing link to continue." : "Allow camera access to scan a QR code."
            return
        }
        mode = .camera
    }

    private func submit(_ value: String) {
        guard !busy else { return }
        working = true
        notice = nil
        Task {
            do {
                try await pair(value)
                working = false
                if shown { dismiss() }
            } catch {
                link = value
                mode = connection.invitation(from: value) == nil ? .paste : .invitation
                working = false
                notice = error.localizedDescription
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Bool
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.owner = self
        guard !scanner.isScanning, !context.coordinator.finished else { return }
        do { try scanner.startScanning() }
        catch {
            context.coordinator.finished = true
            Task { @MainActor in unavailable() }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var owner: QRScanner
        var finished = false
        init(_ owner: QRScanner) { self.owner = owner }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for case let .barcode(code) in items {
                if let value = code.payloadStringValue, owner.found(value) {
                    finished = true
                    scanner.stopScanning()
                    break
                }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !finished else { return }
            finished = true
            owner.unavailable()
        }
    }
}
