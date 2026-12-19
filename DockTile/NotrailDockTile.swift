import AppKit

/// The Dock loads this bundle in a separate process while the app is closed.
@objc(NotrailDockTile)
@MainActor final class NotrailDockTile: NSObject, @preconcurrency NSDockTilePlugIn {
    private weak var tile: NSDockTile?
    private var appearance: NSKeyValueObservation?
    private lazy var app = Bundle(url: Bundle(for: Self.self).bundleURL
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())

    func setDockTile(_ dockTile: NSDockTile?) {
        appearance = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        tile = dockTile
        guard dockTile != nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appDidQuit(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil
        )
        appearance = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    @objc private func appDidQuit(_ notification: Notification) {
        let process = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if process?.bundleIdentifier == app?.bundleIdentifier { refresh() }
    }

    private func refresh() {
        guard let tile, let app, let identifier = app.bundleIdentifier else { return }
        let value = UserDefaults.standard.persistentDomain(forName: identifier)?[AppIconFamily.dockPreference] as? String
        let family = value.flatMap(AppIconFamily.init(rawValue:)) ?? .original
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let asset = family.previewName(isDark: dark)
        guard let image = app.image(forResource: asset) else { return }
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.autoresizingMask = [.width, .height]
        tile.contentView = view
        tile.display()
    }
}
