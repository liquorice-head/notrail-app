import CoreLocation
import MapKit
import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

private struct TripMapStop: Identifiable, Equatable {
    let id: UUID
    let title: String
    let point: Trip.Coordinate
    var coordinate: CLLocationCoordinate2D { .init(latitude: point.latitude, longitude: point.longitude) }

    init?(item: Trip.MarkdownChecklistItem) {
        guard let point = item.mapCoordinate else { return nil }
        id = item.id
        title = item.title
        self.point = point
    }
}

@MainActor @Observable
private final class TripDayMapState: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum LocationIssue {
        case authorization
        case unavailable
    }

    private(set) var stops: [TripMapStop]
    var position: MapCameraPosition
    var selected: UUID?
    var locationIssue: LocationIssue?
    private(set) var userLocation: CLLocation?

    private var isPresented = false
    private var isForeground = true
    private var isUpdating = false
    private var wantsCenter = false
    @ObservationIgnored private var firstFixTimeout: Task<Void, Never>?
    @ObservationIgnored private var lastCamera: MapCamera?
    @ObservationIgnored private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return manager
    }()

    init(stops: [TripMapStop]) {
        self.stops = stops
        position = Self.overview(for: stops)
        super.init()
    }

    func updateStops(_ updated: [TripMapStop]) {
        let routeChanged = !stops.elementsEqual(updated) { $0.id == $1.id && $0.point == $1.point }
        stops = updated
        if let selected, !updated.contains(where: { $0.id == selected }) { self.selected = nil }
        if routeChanged { showAll() }
    }

    func begin() {
        guard !isPresented else { return }
        isPresented = true
        manager.delegate = self
        updateLocation()
    }

    func end() {
        guard isPresented else { return }
        isPresented = false
        pauseLocation()
        cancelCentering()
        manager.delegate = nil
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        updateLocation()
    }

    func recordCamera(_ camera: MapCamera) {
        lastCamera = camera
    }

    func preserveCamera() {
        if position.positionedByUser, let lastCamera {
            position = .camera(lastCamera)
        }
    }

    func showAll() {
        cancelCentering()
        position = Self.overview(for: stops)
    }

    func showStop(_ stop: TripMapStop) {
        cancelCentering()
        selected = stop.id
        position = .region(.init(center: stop.coordinate, span: .init(latitudeDelta: 0.018, longitudeDelta: 0.018)))
    }

    func showLocation() {
        guard isPresented && isForeground else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if let userLocation, Self.isFresh(userLocation) {
                center(on: userLocation)
            } else {
                userLocation = nil
                wantsCenter = true
                updateLocation()
                startFixTimeout()
            }
        case .notDetermined:
            wantsCenter = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationIssue = .authorization
        @unknown default:
            locationIssue = .unavailable
        }
    }

    private func center(on location: CLLocation) {
        cancelCentering()
        let distance = max(900, location.horizontalAccuracy * 2.5)
        position = .region(.init(center: location.coordinate, latitudinalMeters: distance, longitudinalMeters: distance))
    }

    private func updateLocation() {
        guard isPresented && isForeground else {
            pauseLocation()
            return
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if !isUpdating {
                isUpdating = true
                manager.startUpdatingLocation()
            }
            if wantsCenter { startFixTimeout() }
        case .denied, .restricted:
            if wantsCenter { locationIssue = .authorization }
            pauseLocation()
            cancelCentering()
        case .notDetermined:
            pauseLocation()
        @unknown default:
            if wantsCenter { locationIssue = .unavailable }
            pauseLocation()
            cancelCentering()
        }
    }

    private func pauseLocation() {
        if isUpdating {
            isUpdating = false
            manager.stopUpdatingLocation()
        }
        firstFixTimeout?.cancel()
        firstFixTimeout = nil
        userLocation = nil
    }

    private func startFixTimeout() {
        guard firstFixTimeout == nil else { return }
        firstFixTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) }
            catch { return }
            guard let self, self.wantsCenter else { return }
            self.cancelCentering()
            self.locationIssue = .unavailable
        }
    }

    private func cancelCentering() {
        wantsCenter = false
        firstFixTimeout?.cancel()
        firstFixTimeout = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isUpdating, let location = locations.last(where: Self.isFresh) else { return }
        userLocation = location
    }

    func centerOnPendingLocation() {
        guard wantsCenter, let userLocation, Self.isFresh(userLocation) else { return }
        center(on: userLocation)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        if (error as? CLError)?.code == .denied {
            if wantsCenter { locationIssue = .authorization }
            pauseLocation()
            cancelCentering()
        } else if wantsCenter, (error as? CLError)?.code != .locationUnknown {
            cancelCentering()
            locationIssue = .unavailable
        }
    }

    private nonisolated static func isFresh(_ location: CLLocation) -> Bool {
        location.horizontalAccuracy >= 0
            && CLLocationCoordinate2DIsValid(location.coordinate)
            && abs(location.timestamp.timeIntervalSinceNow) <= 120
    }

    private static func overview(for stops: [TripMapStop]) -> MapCameraPosition {
        guard let first = stops.first?.coordinate else { return .automatic }
        let latitudes = stops.map(\.coordinate.latitude)
        let longitudes = stops.map { ($0.coordinate.longitude + 360).truncatingRemainder(dividingBy: 360) }.sorted()
        let wrapped = longitudes + [longitudes[0] + 360]
        let gap = zip(wrapped, wrapped.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 }
            ?? (longitudes[0], longitudes[0] + 360)
        // Removing the largest gap gives the shortest span across the date line.
        let longitudeSpan = 360 - (gap.1 - gap.0)
        let longitude = (gap.1 + longitudeSpan / 2 + 180).truncatingRemainder(dividingBy: 360) - 180
        let minLatitude = latitudes.min() ?? first.latitude
        let maxLatitude = latitudes.max() ?? first.latitude
        let center = CLLocationCoordinate2D(latitude: (maxLatitude + minLatitude) / 2, longitude: longitude)
        let span = MKCoordinateSpan(latitudeDelta: min(180, max(0.008, (maxLatitude - minLatitude) * 1.65)),
                                    longitudeDelta: min(360, max(0.008, longitudeSpan * 1.4)))
        return .region(.init(center: center, span: span))
    }
}

struct TripDayMap: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: TripDayMapState
    @State private var expanded = false
    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @State private var expandedWindow: TripMapExpandedWindow?
    #endif
    private let title: String
    private let stops: [TripMapStop]

    init(title: String, day: Trip.Day) {
        let stops = day.markdownChecklistItems.compactMap(TripMapStop.init(item:))
        self.title = title
        self.stops = stops
        _state = State(initialValue: TripDayMapState(stops: stops))
    }

    var body: some View {
        NavigationStack {
            Group {
                if stops.isEmpty {
                    ContentUnavailableView("No places on the map", systemImage: "map",
                                           description: Text("Add a map link or coordinates to a plan item."))
                } else {
                    VStack(spacing: 0) {
                        Group {
                            if expanded { Color.clear } else {
                                TripMapCanvas(state: state)
                            }
                        }
                        .frame(minHeight: 250, idealHeight: 340)
                        stopList
                    }
                }
            }
            .navigationTitle("Day Map")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !stops.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("trip-day-map-expand")
                            .help("Full Screen")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 650, height: 590)
        #else
        .fullScreenCover(isPresented: $expanded) {
            TripMapCanvas(state: state) {
                state.preserveCamera()
                expanded = false
            }
        }
        #endif
        .onChange(of: stops) { _, updated in
            state.updateStops(updated)
            if updated.isEmpty {
                #if os(macOS)
                expandedWindow?.close()
                #endif
                expanded = false
                state.end()
            } else {
                state.begin()
            }
        }
        .onAppear {
            if !stops.isEmpty {
                state.setForeground(scenePhase != .background)
                state.begin()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            state.setForeground(phase != .background)
        }
        .onDisappear {
            #if os(macOS)
            expandedWindow?.close()
            state.end()
            #else
            if !expanded { state.end() }
            #endif
        }
        .accessibilityIdentifier("trip-day-map-screen")
    }

    private var stopList: some View {
        List {
            if let date = Trip.calendarDate(title) {
                Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { state.showStop(stop) }
                } label: {
                    HStack(spacing: 10) {
                        TripMapNumber(index: index + 1, selected: state.selected == stop.id)
                        Text(stop.title).foregroundStyle(.primary)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trip-day-map-stop-\(index + 1)")
                .accessibilityAddTraits(state.selected == stop.id ? .isSelected : [])
            }
        }
        .listStyle(.plain)
    }

    private func expand() {
        state.preserveCamera()
        #if os(macOS)
        guard expandedWindow == nil, let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let window = TripMapExpandedWindow(contentRect: screen.frame, styleMask: [.borderless],
                                           backing: .buffered, defer: false)
        window.title = locale.localized("Day Map")
        window.isReleasedWhenClosed = false
        window.level = .modalPanel
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let close: () -> Void = { [weak window] in window?.close() }
        window.contentView = NSHostingView(rootView:
            TripMapCanvas(state: state, exitFullScreen: close)
                .environment(\.locale, locale)
                .preferredColorScheme(colorScheme)
                .onExitCommand(perform: close)
        )
        window.didClose = {
            state.preserveCamera()
            expandedWindow = nil
            expanded = false
        }
        window.delegate = window
        window.setFrame(screen.frame, display: true)
        expandedWindow = window
        expanded = true
        window.makeKeyAndOrderFront(nil)
        #else
        expanded = true
        #endif
    }
}

#if os(macOS)
private final class TripMapExpandedWindow: NSWindow, NSWindowDelegate {
    var didClose: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func windowWillClose(_ notification: Notification) {
        let completion = didClose
        didClose = nil
        completion?()
    }
}
#endif

private struct TripMapCanvas: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var state: TripDayMapState
    private var stops: [TripMapStop] { state.stops }
    var exitFullScreen: (() -> Void)?
    private var isFullScreen: Bool { exitFullScreen != nil }
    private let routeColor = Color(red: 0.13, green: 0.36, blue: 0.79)

    var body: some View {
        Map(position: $state.position, selection: $state.selected) {
            if stops.count > 1 {
                MapPolyline(coordinates: stops.map(\.coordinate))
                    .stroke(.white.opacity(0.88), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: stops.map(\.coordinate))
                    .stroke(routeColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                Annotation("", coordinate: stop.coordinate) {
                    Button {
                        state.selected = stop.id
                    } label: {
                        TripMapNumber(index: index + 1, selected: state.selected == stop.id, onMap: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(stop.title)
                    .accessibilityIdentifier("trip-map-pin-\(index + 1)")
                    .accessibilityAddTraits(state.selected == stop.id ? .isSelected : [])
                    .zIndex(state.selected == stop.id ? 1 : 0)
                }
                .tag(stop.id)
            }
            if let location = state.userLocation {
                Annotation("", coordinate: location.coordinate) {
                    Circle()
                        .fill(.blue.opacity(0.23))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Circle()
                                .fill(Color(red: 0.02, green: 0.49, blue: 0.98))
                                .frame(width: 17, height: 17)
                                .overlay { Circle().strokeBorder(.white, lineWidth: 2.5) }
                        }
                        .allowsHitTesting(false)
                        .accessibilityLabel("My Location")
                        .accessibilityIdentifier("trip-map-user-dot")
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onMapCameraChange { state.recordCamera($0.camera) }
        .onChange(of: state.userLocation, initial: true) { _, _ in
            state.centerOnPendingLocation()
        }
        .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 8) {
                control("Show All Stops", icon: "viewfinder", id: "trip-day-map-show-all") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { state.showAll() }
                }
                control("Center on My Location", icon: "location", id: "trip-day-map-locate") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { state.showLocation() }
                }
            }
            .padding(12)
        }
        .overlay(alignment: .topLeading) {
            if let exitFullScreen {
                control("Exit Full Screen", icon: "arrow.down.right.and.arrow.up.left", id: "trip-day-map-collapse",
                        action: exitFullScreen)
                    .keyboardShortcut(.cancelAction)
                    .padding(12)
            }
        }
        .overlay(alignment: .bottom) {
            if isFullScreen, let index = stops.firstIndex(where: { $0.id == state.selected }) {
                HStack(spacing: 10) {
                    TripMapNumber(index: index + 1, selected: true)
                    Text(stops[index].title)
                        .accessibilityIdentifier("trip-day-map-place-card-title")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Button {
                        state.selected = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Place")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .padding(.trailing, 2)
                .padding(.vertical, 2)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .padding(.horizontal, 16)
                .padding(.bottom, 22)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("trip-day-map-place-card")
            }
        }
        .alert("My Location", isPresented: Binding(
            get: { state.locationIssue != nil },
            set: { if !$0 { state.locationIssue = nil } }
        ), presenting: state.locationIssue) { _ in
            Button("OK", role: .cancel) {}
        } message: { issue in
            switch issue {
            case .authorization:
                Text("Allow location access for Notrail in Settings to see your position on the map.")
            case .unavailable:
                Text("Your current location is unavailable.")
            }
        }
    }

    private func control(_ title: LocalizedStringKey, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .contentShape(.circle)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityIdentifier(id)
        .help(Text(title))
    }
}

private struct TripMapNumber: View {
    let index: Int
    let selected: Bool
    var onMap = false
    private let selectedColor = Color(red: 0.35, green: 0.13, blue: 0.69)
    private let markerColor = Color(red: 0.17, green: 0.25, blue: 0.34)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        let size: CGFloat = onMap && selected ? 36 : 28
        Text(index, format: .number)
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .frame(minWidth: size, minHeight: size)
            .foregroundStyle(selected || onMap ? Color.white : Color.primary)
            .background(selected ? selectedColor : (onMap ? markerColor : .primary.opacity(0.08)), in: shape)
            .overlay {
                if onMap { shape.strokeBorder(.white, lineWidth: selected ? 3 : 1.5) }
            }
            .accessibilityHidden(true)
    }
}
