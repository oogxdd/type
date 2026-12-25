import SwiftUI
import UIKit

/// A device-local step log (`QuickRecordingLog`, `AICallLog`), newest first, with Copy.
struct DeviceLogView: View {
    let title: String
    let empty: String
    let read: @MainActor () -> [String]
    @State private var lines: [String] = []

    var body: some View {
        List {
            Section {
                if lines.isEmpty {
                    Text(empty).foregroundStyle(.secondary)
                }
                ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, line in
                    Text(line).font(.footnote.monospaced()).textSelection(.enabled)
                }
            } footer: {
                Text("Newest first. Kept on this phone only.")
            }
        }
        .navigationTitle(title)
        .toolbar {
            Button("Copy") { UIPasteboard.general.string = lines.joined(separator: "\n") }
                .disabled(lines.isEmpty)
        }
        .onAppear { lines = read() }
    }
}
