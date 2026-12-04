import AppIntents
import SwiftUI
import WidgetKit

// Start an audio note on a locked phone (`RecordAudioNoteIntent`): neither
// opens Type, so iOS does not ask for Face ID or the passcode. The take shows
// on the Lock Screen as the recording Live Activity, whose Stop files it.

/// iOS 18 control: in place of the flashlight or camera at the bottom of the
/// Lock Screen, in Control Center, or on the Action Button.
struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "TypeRecordControl") {
            ControlWidgetButton(action: RecordAudioNoteIntent()) {
                Label("Record", systemImage: "mic.fill")
            }
        }
        .displayName("Record audio note")
        .description("Records into Type Swift without unlocking; press again to stop.")
    }
}

/// The same, as a round widget under the Lock Screen clock.
struct RecordLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TypeRecordLockScreen", provider: Provider()) { _ in
            Button(intent: RecordAudioNoteIntent()) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record audio note")
            .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        }
        .configurationDisplayName("Record")
        .description("Records into Type Swift without unlocking; press again to stop.")
        .supportedFamilies([.accessoryCircular])
    }

    private struct Entry: TimelineEntry {
        let date: Date
    }

    private struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }

        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            completion(placeholder(in: context))
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never))
        }
    }
}
