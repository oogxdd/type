import MobileWorkspace
import SwiftUI
import UIKit

/// The app's icons: the raw values are the asset names project.yml lists.
private enum AppIconChoice: String, CaseIterable, Identifiable {
    case paper = "AppIcon"
    case letterpress = "AppIconLetterpress"
    case frostedGlass = "AppIconFrostedGlass"

    var id: String { rawValue }
    var previewName: String { "\(rawValue)Preview" }
    var alternateName: String? { self == .paper ? nil : rawValue }

    @MainActor static var current: Self {
        UIApplication.shared.alternateIconName.flatMap(Self.init(rawValue:)) ?? .paper
    }

    var title: String {
        switch self {
        case .paper: "Paper"
        case .letterpress: "Letterpress"
        case .frostedGlass: "Frosted Glass"
        }
    }
}

/// Settings → App Icon.
struct AppIconSettingsSection: View {
    @State private var selection = AppIconChoice.current

    var body: some View {
        if UIApplication.shared.supportsAlternateIcons {
            Section {
                NavigationLink {
                    AppIconSettingsView(selection: $selection)
                } label: {
                    SettingsRow("App Icon", icon: "app", tint: .indigo, value: selection.title)
                }
            }
            .onAppear { selection = AppIconChoice.current }
        }
    }
}

private struct AppIconSettingsView: View {
    @Binding var selection: AppIconChoice
    @State private var isChanging = false
    @State private var errorMessage = ""
    @State private var showingError = false

    var body: some View {
        List(AppIconChoice.allCases) { option in
            Button {
                changeIcon(to: option)
            } label: {
                HStack(spacing: 12) {
                    Image(option.previewName)
                        .resizable()
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                    Text(option.title)
                        .foregroundStyle(.primary)
                    Spacer()
                    if option == selection {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(isChanging)
            .accessibilityAddTraits(option == selection ? .isSelected : [])
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t Change App Icon", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func changeIcon(to option: AppIconChoice) {
        guard option != selection, !isChanging else { return }
        isChanging = true
        Task {
            defer { isChanging = false }
            do {
                try await UIApplication.shared.setAlternateIconName(option.alternateName)
                selection = AppIconChoice.current
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }
}
