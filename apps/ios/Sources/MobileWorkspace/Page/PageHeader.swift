// The top of a saved note: its date on the menu button's line and, for an
// audio note, the player under it.

import SwiftUI

/// Experiment: the size of the date at the top of a saved note.
enum DateSize: String, CaseIterable, Identifiable {
    /// Subheadline, about 15 pt.
    case standard
    /// Footnote, about 13 pt.
    case small
    /// 12 pt, the pull hints' size.
    case hint
    static let storageKey = "dateSize"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .small: "Small"
        case .hint: "Hint"
        }
    }
    var font: Font {
        switch self {
        case .standard: .subheadline
        case .small: .footnote
        case .hint: .system(size: 12)
        }
    }
}

/// Text scrolling up passes under this paper-colored band.
struct PageHeader: View {
    let page: PageContent
    let playback: AudioPlayback
    let theme: PaperTheme
    let insets: EdgeInsets
    let scrollTop: CGFloat
    /// The date hides with the menu button while writing.
    let showsDate: Bool
    @AppStorage(DateSize.storageKey) private var dateSize = DateSize.small

    /// Room the text leaves under the date line for the player's row.
    static func drop(for page: PageContent) -> CGFloat {
        page.viewing && (page.audio != nil || page.audioUnavailable != nil) ? 64 : 0
    }

    var body: some View {
        let title = page.date.map(Self.title)
        VStack(spacing: 4) {
            // Quieter than the other secondary text. It scrolls up with the
            // first line and fades over its first 28 pt, like an iOS title.
            Text(title ?? "")
                .font(dateSize.font).foregroundStyle(Color(uiColor: theme.text).opacity(0.42))
                .offset(y: -scrollTop)
                .opacity(max(0, 1 - scrollTop / 28))
                .opacity(showsDate ? 1 : 0)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 72) // Clear of the menu button.
                .accessibilityHidden(title == nil)
            if page.audio != nil {
                AudioPlayerRow(playback: playback)
                    .padding(.horizontal, 20)
            } else if let unavailable = page.audioUnavailable {
                Text(unavailable)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.top, insets.top + 8)
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .padding(.bottom, 8)
        .background {
            if Self.drop(for: page) > 0 {
                theme.background
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private static func title(for date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        let day = calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(day), \(time)"
    }
}
