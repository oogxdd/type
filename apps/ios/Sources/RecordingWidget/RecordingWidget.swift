// The widget extension of both apps. Everyone gets the recording Live Activity;
// Type adds its Home Screen widget, Lock Screen widget and control.

import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct RecordingWidgets: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivityWidget()
        #if TYPE_HOME_SCREEN_WIDGET
        RecordHomeWidget()
        RecordLockScreenWidget()
        RecordControl()
        #endif
    }
}

/// Lock Screen banner and Dynamic Island while a take records.
struct RecordingLiveActivityWidget: Widget {
    private let tint = Color(uiColor: .systemRed)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            let call = context.attributes.call == true
            // The whole card is Stop: a tap anywhere on it ends the take on
            // a locked phone. A tap beside a button would open the app, and
            // opening an app asks to unlock.
            Button(intent: StopRecordingIntent()) {
                HStack(spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tint)
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(call ? "Talking to AI" : "Recording").font(.headline)
                        Text(call ? "Tap to hang up" : "Tap to stop").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    timer(context.state.started)
                        .font(.title2.monospacedDigit().weight(.medium))
                        .frame(maxWidth: 96, alignment: .trailing)
                    stopMark(size: 52)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(call ? "Hang up" : "Stop recording")
            .activitySystemActionForegroundColor(tint)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.call == true ? "AI call" : "Recording", systemImage: "waveform")
                        .font(.headline)
                        .foregroundStyle(tint)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    timer(context.state.started)
                        .font(.title3.monospacedDigit())
                        .frame(maxWidth: 90, alignment: .trailing)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.attributes.title).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        stop(size: 40)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(tint)
            } compactTrailing: {
                timer(context.state.started)
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .frame(maxWidth: 48, alignment: .trailing)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }

    private func timer(_ started: Date) -> some View {
        Text(started, style: .timer).multilineTextAlignment(.trailing)
    }

    private func stop(size: CGFloat) -> some View {
        Button(intent: StopRecordingIntent()) { stopMark(size: size) }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop recording")
    }

    private func stopMark(size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(tint)
            .frame(width: size * 0.36, height: size * 0.36)
            .frame(width: size, height: size)
            .background(Circle().fill(.quaternary))
    }
}
