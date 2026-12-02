#if os(macOS)
import AppKit
import SwiftUI

struct NotrailMCPSettings: View {
    @State private var showingClients = false
    @State private var openingClaude = false
    @State private var claudeUnavailable = false
    @State private var setupFailed = false
    @State private var status: LocalizedStringKey?

    var body: some View {
        Section {
            DisclosureGroup("Connect…", isExpanded: $showingClients) {
                clientRow("Claude Desktop", actionTitle: "Open…", action: connectClaude)
                    .disabled(openingClaude)
                clientRow("Codex", actionTitle: "Copy Command") {
                    copyCommand("codex mcp add notrail -- ")
                }
                clientRow("Claude Code", actionTitle: "Copy Command") {
                    copyCommand("claude mcp add --transport stdio --scope user notrail -- ")
                }
                clientRow("Other MCP Client", actionTitle: "Copy Configuration", action: copyConfiguration)
            }
        } header: {
            Text(verbatim: "Notrail MCP")
        } footer: {
            Text(status ?? "MCP clients on this Mac can search and read your unprotected notes.")
        }
        .alert("Claude Desktop Required", isPresented: $claudeUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Install Claude Desktop, then return here to connect Notrail MCP.")
        }
        .alert("Notrail MCP Setup Failed", isPresented: $setupFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The setup could not be completed. Try again.")
        }
    }

    private func clientRow(_ title: LocalizedStringKey, actionTitle: LocalizedStringKey,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Text(actionTitle)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func connectClaude() {
        let workspace = NSWorkspace.shared
        status = nil
        guard let claude = workspace.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
            claudeUnavailable = true
            return
        }
        guard let executable = NotrailMCPSetup.executable else {
            setupFailed = true
            return
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        openingClaude = true
        Task { @MainActor in
            defer { openingClaude = false }
            do {
                let extensionBundle = try await Task.detached(priority: .userInitiated) {
                    let cache = URL.cachesDirectory.appending(path: "com.liquorice.notesprototype/MCP")
                    return try NotrailMCPSetup.package(executable: executable, version: version, in: cache)
                }.value
                _ = try await workspace.open([extensionBundle], withApplicationAt: claude, configuration: .init())
                status = "Confirm installation in Claude Desktop."
            } catch {
                setupFailed = true
            }
        }
    }

    private func copyCommand(_ prefix: String) {
        guard let executable = NotrailMCPSetup.executable else {
            setupFailed = true
            return
        }
        copy(prefix + NotrailMCPSetup.shellQuoted(executable.path), status: "Command copied. Run it in Terminal.")
    }

    private func copyConfiguration() {
        guard let executable = NotrailMCPSetup.executable,
              let configuration = try? NotrailMCPSetup.configuration(executable: executable) else {
            setupFailed = true
            return
        }
        copy(configuration, status: "Configuration copied. Paste it into your MCP client’s settings.")
    }

    private func copy(_ value: String, status: LocalizedStringKey) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(value, forType: .string) {
            self.status = status
        } else {
            setupFailed = true
        }
    }
}
#endif
