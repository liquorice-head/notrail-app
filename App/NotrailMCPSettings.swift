#if os(macOS)
import AppKit
import NotesCore
import SwiftUI

struct NotrailMCPSettings: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    @State private var allowsWriteAccess = false
    @State private var showingClients = false
    @State private var setupInProgress = false
    @State private var connectionStatus: LocalizedStringKey?
    @State private var copiedPrompt = false
    @State private var showingFailure = false
    @State private var failureMessage: LocalizedStringKey = "The setup could not be completed. Try again."

    private var examplePrompt: String {
        locale.localized("Find my Notrail notes about [topic]. Summarize the main points and tell me which notes you used.")
    }

    var body: some View {
        Section {
            Toggle("Allow Write Access", isOn: Binding(get: { allowsWriteAccess }, set: setWriteAccess))
                .toggleStyle(.switch)
                .accessibilityIdentifier("notrail-mcp-write-access")
            DisclosureGroup("Connect…", isExpanded: $showingClients) {
                clientRow("Codex", actionTitle: "Connect", identifier: "notrail-mcp-codex") {
                    connect(.codex, status: "Notrail Added to Codex", unavailable: "Install the Codex CLI, then try again.")
                }
                clientRow("Claude Code", actionTitle: "Connect", identifier: "notrail-mcp-claude-code") {
                    connect(.claudeCode, status: "Notrail Added to Claude Code", unavailable: "Install Claude Code, then try again.")
                }
                clientRow("Claude Desktop", actionTitle: "Install…", identifier: "notrail-mcp-claude-desktop",
                          action: connectClaudeDesktop)
                clientRow("Other MCP Client", actionTitle: "Copy Configuration", identifier: "notrail-mcp-configuration",
                          action: copyConfiguration)
            }
            .disabled(setupInProgress)
            .accessibilityIdentifier("notrail-mcp-connect")
            if let connectionStatus {
                VStack(alignment: .leading, spacing: 8) {
                    Text(connectionStatus)
                    Text(examplePrompt)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy Example Prompt") {
                        if copy(examplePrompt) { copiedPrompt = true }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("notrail-mcp-example-prompt")
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(verbatim: "Notrail MCP")
        } footer: {
            Text(copiedPrompt ? "Example prompt copied." : accessDescription)
        }
        .onAppear { allowsWriteAccess = library.disk.allowsMCPWrites() }
        .alert("Notrail MCP", isPresented: $showingFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failureMessage)
        }
    }

    private var accessDescription: LocalizedStringKey {
        allowsWriteAccess
            ? "MCP clients on this Mac can create and edit unprotected notes and manage folders."
            : "MCP clients on this Mac can search and read your unprotected notes."
    }

    private func clientRow(_ title: LocalizedStringKey, actionTitle: LocalizedStringKey, identifier: String,
                           action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("\(Text(title)), \(Text(actionTitle))"))
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 2)
    }

    private func setWriteAccess(_ allowed: Bool) {
        do {
            try library.disk.setMCPWriteAccess(allowed)
            allowsWriteAccess = allowed
        } catch {
            allowsWriteAccess = library.disk.allowsMCPWrites()
            showFailure("Write access could not be changed. Try again.")
        }
        copiedPrompt = false
    }

    private func connect(_ client: NotrailMCPSetup.Client, status: LocalizedStringKey, unavailable: LocalizedStringKey) {
        guard let executable = NotrailMCPSetup.executable else {
            showFailure()
            return
        }
        setupInProgress = true
        Task { @MainActor in
            defer { setupInProgress = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NotrailMCPSetup.register(client, executable: executable)
                }.value
                finishSetup(status)
            } catch NotrailMCPSetup.RegistrationFailure.clientUnavailable {
                showFailure(unavailable)
            } catch NotrailMCPSetup.RegistrationFailure.existingRegistration {
                showFailure("This client already has a different Notrail connection. Review it in the client’s settings.")
            } catch {
                showFailure()
            }
        }
    }

    private func connectClaudeDesktop() {
        let workspace = NSWorkspace.shared
        guard let claude = workspace.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
            showFailure("Install Claude Desktop, then return here to connect Notrail MCP.")
            return
        }
        guard let executable = NotrailMCPSetup.executable else {
            showFailure()
            return
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        setupInProgress = true
        Task { @MainActor in
            defer { setupInProgress = false }
            do {
                let extensionBundle = try await Task.detached(priority: .userInitiated) {
                    let cache = URL.cachesDirectory.appending(path: "com.liquorice.notesprototype/MCP")
                    return try NotrailMCPSetup.package(executable: executable, version: version, in: cache)
                }.value
                _ = try await workspace.open([extensionBundle], withApplicationAt: claude, configuration: .init())
                finishSetup("Confirm installation in Claude Desktop.")
            } catch {
                showFailure()
            }
        }
    }

    private func copyConfiguration() {
        guard let executable = NotrailMCPSetup.executable,
              let configuration = try? NotrailMCPSetup.configuration(executable: executable) else {
            showFailure()
            return
        }
        if copy(configuration) {
            finishSetup("Configuration copied. Paste it into your MCP client’s settings.")
        }
    }

    private func finishSetup(_ status: LocalizedStringKey) {
        connectionStatus = status
        showingClients = false
        copiedPrompt = false
    }

    private func copy(_ value: String) -> Bool {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(value, forType: .string) else {
            showFailure()
            return false
        }
        return true
    }

    private func showFailure(_ message: LocalizedStringKey = "The setup could not be completed. Try again.") {
        failureMessage = message
        showingFailure = true
    }
}
#endif
