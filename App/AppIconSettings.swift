import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum AppIconFamily: String, CaseIterable, Identifiable {
    case original, paper, dracula, ink

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .original: "Original"
        case .paper: "Paper"
        case .dracula: "Dracula"
        case .ink: "Ink"
        }
    }

    func previewName(isDark: Bool) -> String {
        #if os(macOS)
        let prefix = "Dock"
        #else
        let prefix = "Preview"
        #endif
        return prefix + rawValue.capitalized + (isDark ? "Dark" : "Light")
    }

    #if os(macOS)
    static let dockPreference = "preferredIconFamily"
    #else
    var alternateName: String? { self == .original ? nil : "Icon" + rawValue.capitalized }

    @MainActor static var active: Self? {
        let currentName = UIApplication.shared.alternateIconName
        return allCases.first { $0.alternateName == currentName }
    }
    #endif
}

struct AppIconSettingsLink: View {
    #if os(macOS)
    @State private var showingPicker = false
    #endif

    var body: some View {
        #if os(macOS)
        SettingsActionRow("Dock Icon") { showingPicker = true }
            .accessibilityIdentifier("app-icon-settings")
            .sheet(isPresented: $showingPicker) {
                AppIconPicker()
                    .safeAreaInset(edge: .bottom) {
                        HStack {
                            Spacer()
                            Button("Done") { showingPicker = false }
                                .keyboardShortcut(.defaultAction)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.bar)
                    }
                    .frame(width: 535, height: 435)
            }
        #else
        if UIApplication.shared.supportsAlternateIcons {
            NavigationLink("App Icon") { AppIconPicker() }
                .accessibilityIdentifier("app-icon-settings")
        }
        #endif
    }
}

struct AppIconPicker: View {
    @ScaledMetric(relativeTo: .body) private var scaledIconSize = 52.0

    #if os(macOS)
    @AppStorage(AppIconFamily.dockPreference) private var dockFamily: AppIconFamily = .original
    private var selected: AppIconFamily? { dockFamily }
    #else
    @Environment(\.scenePhase) private var scenePhase
    @State private var selected = AppIconFamily.active
    @State private var changingIcon = false
    @State private var iconError = false
    #endif

    private var iconSize: CGFloat { min(scaledIconSize, 70) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                columns
                rows
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 18)
            .padding(.horizontal, 20)
            .frame(maxWidth: 585)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("app-icon-picker")
        #if os(macOS)
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.large)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active, !changingIcon { selected = AppIconFamily.active }
        }
        .alert("Unable to Change App Icon", isPresented: $iconError) {
            Button("OK", role: .cancel) {}
        }
        #endif
    }

    private var footnote: LocalizedStringKey {
        #if os(macOS)
        "The selected icon appears in the Dock while Notrail is open."
        #else
        "Choose Auto in Home Screen customization to switch between the light and dark versions automatically."
        #endif
    }

    private var columns: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            Text(LocalizedStringResource("app-icon-light", defaultValue: "Light")).frame(width: iconSize)
            Text(LocalizedStringResource("app-icon-dark", defaultValue: "Dark")).frame(width: iconSize)
            Color.clear.frame(width: 18, height: 1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .accessibilityHidden(true)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(AppIconFamily.allCases) { family in
                if family != .original { Divider().padding(.leading, 16) }
                familyRow(family)
            }
        }
        .background(rowBackground, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    private var rowBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    private func familyRow(_ family: AppIconFamily) -> some View {
        Button { select(family) } label: {
            HStack(spacing: 12) {
                Text(family.title).font(.body.weight(.medium))
                Spacer(minLength: 6)
                thumbnail(for: family, isDark: false)
                thumbnail(for: family, isDark: true)
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(selected == family ? 1 : 0)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("icon-family-" + family.rawValue)
        .accessibilityAddTraits(selected == family ? .isSelected : [])
        #if os(iOS)
        .disabled(changingIcon)
        #endif
    }

    private func thumbnail(for family: AppIconFamily, isDark: Bool) -> some View {
        let image = Image(family.previewName(isDark: isDark)).resizable()
        #if os(macOS)
        let thumbnail = image.padding(-3)
        #else
        // Match the system app-icon silhouette shown on the Home Screen.
        let mask = RoundedRectangle(cornerRadius: iconSize * 0.225, style: .continuous)
        let thumbnail = image.clipShape(mask)
            .overlay { mask.strokeBorder(.primary.opacity(0.11), lineWidth: 0.5) }
        #endif
        return thumbnail.frame(width: iconSize, height: iconSize).accessibilityHidden(true)
    }

    private func select(_ family: AppIconFamily) {
        guard selected != family else { return }
        #if os(macOS)
        dockFamily = family
        MacDockIcon.refresh()
        #else
        guard !changingIcon, UIApplication.shared.supportsAlternateIcons else { return }
        changingIcon = true
        Task {
            defer {
                selected = AppIconFamily.active
                changingIcon = false
            }
            do {
                try await UIApplication.shared.setAlternateIconName(family.alternateName)
            } catch {
                iconError = true
            }
        }
        #endif
    }
}

#if os(macOS)
@MainActor
enum MacDockIcon {
    private static var appliedAsset: String?

    static func refresh() {
        let application = NSApplication.shared
        let storedFamily = UserDefaults.standard.string(forKey: AppIconFamily.dockPreference)
        let family = storedFamily.flatMap(AppIconFamily.init(rawValue:)) ?? .original
        let isDark = application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let asset = family.previewName(isDark: isDark)
        guard appliedAsset != asset, let image = NSImage(named: asset) else { return }
        application.applicationIconImage = image
        appliedAsset = asset
    }
}
#endif
