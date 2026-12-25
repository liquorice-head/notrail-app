import SwiftUI

// The navigation stack owns the transition. Each trip owns its own selection and actions.
@MainActor @Observable
final class TripDockHost {
    var active: TripDockState?
}

@MainActor @Observable
final class TripDockState {
    var preparing = false
    var tab = TripTab.itinerary
    enum Request: Equatable { case select(TripTab), item, manual, photo, file }
    var request: Request?
    var canAdd = true
    var hidden = false
    var accent = Color.accentColor
}

struct TripScrollDirection {
    private var extreme: CGFloat = 0
    mutating func update(_ y: CGFloat, hidden: Bool) -> Bool {
        if y <= 1 {
            extreme = 0
            return false
        }
        extreme = hidden ? max(y, extreme) : min(y, extreme)
        if hidden ? extreme - y > 9 : y - extreme > 22 {
            extreme = y
            return !hidden
        }
        return hidden
    }
}

#if os(iOS)
// UIKit supplies the native glass bar and selection animation. The trip keeps a
// single SwiftUI scroll view so its pinned date strip and editors share navigation.
private struct PhoneTripTabs: UIViewControllerRepresentable {
    static let sections: [TripTab] = [.itinerary, .bookings, .bookmarks]
    let state: TripDockState
    @Environment(\.locale) private var locale
    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var state: TripDockState

        init(_ state: TripDockState) { self.state = state }
        func tabBarController(_ controller: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            if let index = controller.viewControllers?.firstIndex(of: viewController) {
                state.request = .select(PhoneTripTabs.sections[index])
            }
            return true
        }
        func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            if let index = controller.tabs.firstIndex(of: tab) {
                state.request = .select(PhoneTripTabs.sections[index])
            }
            return true
        }
    }
    private func title(for tab: TripTab) -> String {
        switch tab {
        case .itinerary: locale.localized("Itinerary")
        case .bookings: locale.localized("Bookings")
        case .bookmarks: locale.localized("Bookmarks")
        case .preparation: locale.localized("Prepare")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(state) }
    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.mode = .tabBar
        controller.viewControllers = Self.sections.map { tab in
            let page = UIViewController()
            page.view.backgroundColor = .clear
            page.tabBarItem = UITabBarItem(title: title(for: tab), image: UIImage(systemName: tab.icon),
                                           selectedImage: UIImage(systemName: tab.icon + ".fill"))
            page.tabBarItem.accessibilityIdentifier = "trip-tab-" + tab.rawValue
            return page
        }
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear
        return controller
    }
    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.state = state
        controller.tabBar.tintColor = UIColor(state.accent)
        for (tab, page) in zip(Self.sections, controller.viewControllers ?? []) {
            let title = title(for: tab)
            if page.tabBarItem.title != title { page.tabBarItem.title = title }
        }
        if let index = Self.sections.firstIndex(of: state.tab), controller.selectedIndex != index {
            controller.selectedIndex = index
        }
    }
}

struct PhoneTripDock<Voice: View, Compose: View>: View {
    let state: TripDockState?
    private var trip: Bool { state != nil }
    @State private var librarySurfaceVisible = true
    @Binding var query: String
    @FocusState.Binding var focused: Bool
    let showsVoice: Bool
    @ViewBuilder let voice: () -> Voice
    @ViewBuilder let compose: () -> Compose
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var compactHeight: Bool { verticalSizeClass == .compact }
    private var addDiameter: CGFloat { compactHeight ? 44 : 60 }

    private var plus: some View {
        Image(systemName: "plus")
            .font(.system(size: compactHeight ? 21 : 25, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: addDiameter, height: addDiameter)
            .contentShape(.circle)
    }

    private var actionTransition: AnyTransition {
        if reduce { return .identity }
        let change = AnyTransition.opacity.combined(with: .scale(scale: 0.55))
        return .asymmetric(insertion: change.animation(.smooth(duration: 0.17).delay(0.13)),
                           removal: change.animation(.easeOut(duration: 0.11)))
    }

    private var tabsTransition: AnyTransition {
        if reduce { return .identity }
        let change = AnyTransition.opacity.combined(with: .scale(scale: 0.965, anchor: .bottom))
        return .asymmetric(insertion: change.animation(.easeOut(duration: 0.2).delay(0.17)),
                           removal: change.animation(.easeIn(duration: 0.15)))
    }

    @ViewBuilder private func addAction(_ state: TripDockState) -> some View {
        if state.tab == .bookings {
            Menu {
                Button("Enter Manually", systemImage: "square.and.pencil") { state.request = .manual }
                Button("Photo Library", systemImage: "photo.on.rectangle") { state.request = .photo }
                Button("Files", systemImage: "folder") { state.request = .file }
            } label: { plus }
            .accessibilityLabel("Add Booking")
            .accessibilityIdentifier("trip-add-booking")
        } else {
            Button { state.request = .item } label: { plus }
                .accessibilityLabel(state.tab == .bookmarks ? Text("Add Place") : Text("Add Item"))
                .accessibilityIdentifier(state.tab == .itinerary && !state.preparing ? "trip-add-day-item" :
                                         state.tab == .bookmarks ? "trip-add-bookmark" : "trip-add-preparation-item")
        }
    }

    private var search: some View {
        TextField("Search Notes", text: $query)
            .textFieldStyle(.plain)
            .focused($focused)
            .submitLabel(.search)
            .accessibilityAddTraits(.isSearchField)
            .accessibilityIdentifier("library-search")
            .padding(.leading, 42)
            .padding(.trailing, !query.isEmpty || focused ? 44 : 16)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(.capsule)
            .onTapGesture { focused = true }
            .overlay(alignment: .leading) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .trailing) {
                if !query.isEmpty || focused {
                    Button {
                        query = ""
                        focused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .accessibilityLabel("Close Search")
                    .accessibilityIdentifier("close-library-search")
                }
            }
    }

    private var libraryControls: some View {
        // After a sustained visit the empty glass container has been removed.
        // Mount it in its merged geometry before animating back to the library.
        let merged = trip || (!librarySurfaceVisible && !reduce)
        let fade = reduce ? nil : Animation.easeOut(duration: 0.10).delay(merged ? 0 : 0.15)
        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: merged ? -14 : 15) {
                // Keep the glass surfaces alive for the morph, but remove the underlying
                // UIKit microphone and search field from hit testing and accessibility.
                ZStack {
                    if !merged { search.transition(.opacity) }
                }
                .animation(fade, value: merged)
                .frame(maxWidth: .infinity, minHeight: merged ? 62 : 50)
                .glassEffect(.regular, in: .capsule)
                if showsVoice {
                    ZStack {
                        if !merged { voice().transition(.opacity) }
                    }
                    .animation(fade, value: merged)
                    .frame(width: merged ? 60 : 50, height: merged ? 62 : 50)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .padding(.leading, merged ? 21 : 20)
            .padding(.trailing, merged ? 21 : 0)
            .padding(.bottom, merged ? 21 : 22)
        }
        .animation(reduce ? nil : .smooth(duration: 0.36), value: merged)
        .opacity(merged ? 0 : 1)
        .animation(reduce ? nil : .easeInOut(duration: 0.12).delay(merged ? 0.24 : 0), value: merged)
        .allowsHitTesting(!merged)
        .accessibilityHidden(merged)
    }

    var body: some View {
        let hidden = state?.hidden == true
        HStack(alignment: .bottom, spacing: trip ? -10 : 15) {
            ZStack(alignment: .bottom) {
                if !trip || librarySurfaceVisible {
                    libraryControls.transition(.identity)
                }
                if let state {
                    PhoneTripTabs(state: state)
                        .frame(maxWidth: .infinity)
                        .frame(height: 85)
                        .contentShape(.rect)
                        .zIndex(1)
                        .transition(tabsTransition)
                }
            }
            if state?.canAdd != false {
                ZStack {
                    if let state {
                        addAction(state).transition(actionTransition)
                    } else {
                        compose()
                            .labelStyle(.iconOnly)
                            .font(.system(size: 21, weight: .medium))
                            .transition(actionTransition)
                    }
                }
                .buttonStyle(DockButtonStyle())
                .frame(width: trip ? addDiameter : 50, height: trip ? addDiameter : 50)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.bottom, 22)
                .padding(.trailing, 20)
            }
        }
        .frame(maxWidth: compactHeight ? 430 : .infinity)
        .animation(reduce ? nil : .smooth(duration: 0.32), value: trip)
        .offset(y: hidden && !reduce ? 130 : 0)
        .opacity(hidden ? 0 : 1)
        .animation(reduce ? nil : .smooth(duration: 0.26), value: hidden)
        // Remove the entire outgoing effect container once its glass has merged.
        // A transparent UIKit effect view can intercept taps on the native tab bar.
        .task(id: trip) {
            if trip && !reduce {
                do { try await Task.sleep(for: .milliseconds(380)) }
                catch { return }
            } else if !trip && !librarySurfaceVisible && !reduce {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            librarySurfaceVisible = !trip
        }
        .allowsHitTesting(!hidden)
        .accessibilityHidden(hidden)
    }

    private struct DockButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.circle)
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}
#endif
