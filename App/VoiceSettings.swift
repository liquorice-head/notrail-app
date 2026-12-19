import NotesCore
import SwiftUI

struct VoiceSettings: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage("showVoiceCapture") private var showCapture = true
    @AppStorage("voiceLanguage") private var language = VoiceLanguage.russian
    @AppStorage("voiceAutoFormat") private var automatic = false
    @AppStorage(AISettings.revisionKey) private var processingRevision = 0
    @State private var installingLanguage = false
    @State private var checkingLanguage = true
    @State private var offlineReady = false
    @State private var installationProgress: Progress?
    @State private var installationMessage: String?
    #if os(macOS)
    @State private var callNotifications = MacCallNotifications.shared
    #endif

    var body: some View {
        Section("Voice Recording Section") {
            Toggle("Voice Note Button", isOn: $showCapture)
                .accessibilityIdentifier("show-voice-capture")
            #if os(macOS)
            Toggle("Suggest Call Recording", isOn: Binding(
                get: { callNotifications.enabled },
                set: { enabled in Task { await callNotifications.setEnabled(enabled) } }
            ))
            .disabled(callNotifications.requestingAuthorization)
            .accessibilityIdentifier("suggest-call-recording")
            if callNotifications.authorizationUnavailable {
                Text("Allow Notrail notifications in System Settings to receive call suggestions.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            #endif
            Picker("Speech Language", selection: $language) {
                ForEach(VoiceLanguage.allCases) { item in Text(item.title).tag(item) }
            }
            .disabled(installingLanguage)
            VStack(alignment: .leading, spacing: 8) {
                if checkingLanguage {
                    ProgressView("Checking the offline language pack…")
                } else if installingLanguage {
                    Text("Downloading the offline language pack…").font(.footnote)
                    if let installationProgress { ProgressView(installationProgress) }
                    else { ProgressView().controlSize(.small) }
                } else if offlineReady {
                    Label(AppLocalization.text("\(language.title) is ready for offline use."), systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("offline-language-ready")
                } else {
                    Button("Download Offline Model", systemImage: "arrow.down.circle", action: installLanguage)
                        .accessibilityIdentifier("install-offline-language")
                }
                if let installationMessage {
                    Text(installationMessage).font(.footnote).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("offline-language-error")
                }
            }
            Toggle("Format Automatically", isOn: $automatic)
                .disabled(AISettings.engine(.voice) == .off)
                .onChange(of: automatic) { _, enabled in
                    if enabled { resumeProcessing() }
                }
        }
        .task(id: language) { await checkLanguage() }
    }

    private func installLanguage() {
        let locale = language
        installingLanguage = true
        installationMessage = nil
        installationProgress = nil
        Task {
            defer { installingLanguage = false; installationProgress = nil }
            do {
                try await VoiceTranscriber.install(locale.rawValue) { installationProgress = $0 }
                offlineReady = true
                resumeProcessing()
            } catch {
                installationMessage = error is VoiceFailure
                    ? AppLocalization.message(for: error)
                    : AppLocalization.text("Couldn’t download the offline language pack.")
            }
        }
    }

    private func checkLanguage() async {
        checkingLanguage = true
        offlineReady = false
        installationMessage = nil
        let locale = language
        do {
            let installed = try await VoiceTranscriber.isInstalled(locale.rawValue)
            guard !Task.isCancelled, locale == language else { return }
            offlineReady = installed
        } catch {
            guard !Task.isCancelled, locale == language else { return }
            installationMessage = error is VoiceFailure
                ? AppLocalization.message(for: error)
                : AppLocalization.text("Couldn’t check the offline language pack.")
        }
        checkingLanguage = false
    }

    private func resumeProcessing() {
        Task { await library.resumeVoiceProcessing() }
    }
}

struct VoiceAPISettings: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let state: ProcessingSettingsState
    @AppStorage("voiceOfflineFallback") private var offlineFallback = true
    @AppStorage("voiceModel") private var apiModel = "gpt-5.4-mini"
    @AppStorage("voiceEffort") private var effort = "low"
    @State private var previewOfflineFallback = true
    @State private var previewModel = "gpt-5.4-mini"
    @State private var previewEffort = "low"
    @State private var keyInput = ""
    @State private var keySaved: Bool
    @State private var editingKey = false
    @State private var message: String?

    init(state: ProcessingSettingsState) {
        self.state = state
        _keySaved = State(initialValue: state.preview ? state.previewKey : VoiceKey.load() != nil)
    }

    private var previewMode: Bool { state.preview }

    private var modelSelection: Binding<String> {
        Binding(get: { previewMode ? previewModel : apiModel },
                set: { if previewMode { previewModel = $0 } else { apiModel = $0 } })
    }

    private var offlineFallbackSelection: Binding<Bool> {
        Binding(get: { previewMode ? previewOfflineFallback : offlineFallback },
                set: { if previewMode { previewOfflineFallback = $0 } else { offlineFallback = $0 } })
    }

    private var effortSelection: Binding<String> {
        Binding(get: { previewMode ? previewEffort : effort },
                set: { if previewMode { previewEffort = $0 } else { effort = $0 } })
    }

    var body: some View {
        Group {
            if state.uses(.openAI) || keySaved || editingKey {
                Section {
                    if state.uses(.openAI) {
                        Toggle("Offline — On Device", isOn: offlineFallbackSelection)
                            .accessibilityIdentifier("voice-offline-fallback")
                    }
                    keyControls
                } header: {
                    Text("OpenAI")
                } footer: {
                    Text("Model and reasoning effort apply when text is processed with an OpenAI API key.")
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                let available = VoiceKey.load() != nil
                if available && !keySaved && state.uses(.openAI) { resumeProcessing() }
                keySaved = available
                do { try await Task.sleep(for: .seconds(3)) }
                catch { break }
            }
        }
    }

    @ViewBuilder
    private var keyControls: some View {
        if keySaved && !editingKey {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connected").fontWeight(.semibold)
                    Text("Key Saved in Keychain")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Replace Key") { editingKey = true }
                    Button("Delete Key", role: .destructive) { saveKey("") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .menuIndicator(.hidden)
                .accessibilityIdentifier("manage-openai-api-key")
            }
        } else {
            SecureField("OpenAI API Key", text: $keyInput)
                .accessibilityIdentifier("openai-api-key")
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button(keySaved ? "Save New Key" : "Connect OpenAI") {
                saveKey(keyInput.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("save-openai-api-key")
        }
        if keySaved {
            Picker("Model for Notes", selection: modelSelection) {
                Text("GPT-5.4 mini").tag("gpt-5.4-mini")
                Text("GPT-6 Luna").tag("gpt-6-luna")
                Text("GPT-6.1 Sol").tag("gpt-6.1-sol")
                if !["gpt-5.4-mini", "gpt-6-luna", "gpt-6.1-sol"].contains(modelSelection.wrappedValue) {
                    Text(modelSelection.wrappedValue).tag(modelSelection.wrappedValue)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("voice-text-model")
            VStack(alignment: .leading, spacing: 10) {
                Text("Reasoning Effort")
                Picker("Reasoning Effort", selection: effortSelection) {
                    Text("Fast").tag("low")
                    Text("Balanced").tag("medium")
                    Text("Thorough").tag("high")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("voice-text-effort")
            }
        }
        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
    }

    private func resumeProcessing() {
        Task { await library.resumeVoiceProcessing() }
    }

    private func saveKey(_ value: String) {
        if previewMode {
            keySaved = !value.isEmpty
            state.previewKey = keySaved
            if value.isEmpty { state.disconnect() }
            keyInput = ""
            editingKey = false
            return
        }
        do {
            try VoiceKey.save(value)
            keyInput = ""
            keySaved = !value.isEmpty
            editingKey = false
            if value.isEmpty { state.disconnect() }
            if keySaved && state.uses(.openAI) { resumeProcessing() }
            message = keySaved ? AppLocalization.text("Key saved.") : nil
        } catch { message = AppLocalization.message(for: error) }
    }
}
