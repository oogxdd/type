// Type's Home Screen widget: one Record button. It opens the app, so a locked
// phone asks to unlock (`RecordLockScreen.swift` has the ones that do not).

import SwiftUI
import WidgetKit

struct RecordHomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TypeStartRecording", provider: Provider()) { _ in
            Button(intent: StartRecordingIntent()) {
                VStack(spacing: 10) {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 44, weight: .medium))
                        .foregroundStyle(.red)
                        .widgetAccentable()
                    Text("Record")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start recording")
            .containerBackground(Color(uiColor: .systemBackground), for: .widget)
        }
        .configurationDisplayName("Record")
        .description("Start an audio note in Type Swift.")
        .supportedFamilies([.systemSmall])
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
