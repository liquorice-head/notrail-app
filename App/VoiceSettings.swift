import NotesCore
import SwiftUI

struct VoiceSettings: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage("showVoiceCapture") private var showCapture = true
    @AppStorage("voiceLanguage") private var language = VoiceLanguage.russian
    @AppStorage("voiceAutoFormat") private var automatic = false
    @AppStorage("meetingCloudTranscription") private var meetingCloud = false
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
            Toggle(isOn: $meetingCloud) {
                Text("Process meetings with OpenAI")
                Text("OpenAI receives meeting audio and text for speaker identification and summaries. Without an API key, transcription runs on this device.")
            }
            .accessibilityIdentifier("meeting-cloud-transcription")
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
    @AppStorage("voiceTranscriptionSource") private var transcriptionSource = "onDevice"
    @AppStorage("voiceOfflineFallback") private var offlineFallback = true
    @AppStorage("voiceModel") private var apiModel = "gpt-5.4-mini"
    @AppStorage("voiceEffort") private var effort = "low"
    @State private var previewSource = VoiceTranscriptionSource.openAI.rawValue
    @State private var previewOfflineFallback = true
    @State private var previewModel = "gpt-5.4-mini"
    @State private var previewEffort = "low"
    @State private var keyInput = ""
    @State private var keySaved = false
    @State private var editingKey = false
    @State private var message: String?

    private var previewMode: Bool {
        false
    }

    private var source: Binding<String> {
        Binding(get: {
            if previewMode { return previewSource }
            let stored = UserDefaults.standard.object(forKey: VoicePreferences.sourceKey) == nil ? nil : transcriptionSource
            return VoiceTranscriptionSource.select(storedValue: stored, hasAPIKey: keySaved).rawValue
        }, set: {
            if previewMode { previewSource = $0 }
            else { transcriptionSource = $0 }
        })
    }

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
        Section {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.title2.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Voice Notes")
                            .font(.title2.weight(.bold))
                        Text("Choose where to transcribe speech")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
                HStack(spacing: 10) {
                    sourceCard(VoiceTranscriptionSource.onDevice.rawValue, title: "On Device", subtitle: "Offline", icon: "iphone")
                    sourceCard(VoiceTranscriptionSource.openAI.rawValue, title: "OpenAI", subtitle: "In the Cloud", icon: "sparkles")
                }
                if source.wrappedValue == VoiceTranscriptionSource.openAI.rawValue {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.slash")
                            .font(.title3)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Offline — On Device")
                                .font(.subheadline.weight(.semibold))
                            Text("Try the on-device model automatically")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer(minLength: 4)
                        Toggle("Offline — On Device", isOn: offlineFallbackSelection)
                            .labelsHidden()
                            .tint(Color(red: 0.55, green: 0.88, blue: 1))
                            .accessibilityIdentifier("voice-offline-fallback")
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color(red: 0.18, green: 0.18, blue: 0.47),
                                               Color(red: 0.17, green: 0.42, blue: 0.70)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            #if os(macOS)
            .padding(-20)
            #endif
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                let available = VoiceKey.load() != nil
                if available && !keySaved { resumeProcessing() }
                keySaved = available
                do { try await Task.sleep(for: .seconds(3)) }
                catch { break }
            }
        }
        if source.wrappedValue == VoiceTranscriptionSource.openAI.rawValue || keySaved {
            Section {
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
            } header: {
                Text("OpenAI")
            } footer: {
                Text("Model and reasoning effort apply when text is processed with an OpenAI API key.")
            }
        }
    }

    private func resumeProcessing() {
        Task { await library.resumeVoiceProcessing() }
    }

    private func sourceCard(_ value: String, title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String) -> some View {
        let selected = source.wrappedValue == value
        return Button {
            source.wrappedValue = value
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.title3)
                Spacer(minLength: 3)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(subtitle).font(.caption).opacity(selected ? 0.7 : 0.8)
            }
            .foregroundStyle(selected ? Color(red: 0.16, green: 0.21, blue: 0.45) : .white)
            .frame(maxWidth: .infinity, minHeight: 85, alignment: .leading)
            .padding(14)
            .background(selected ? Color.white : Color.white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice-source-\(value)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func saveKey(_ value: String) {
        if previewMode {
            keySaved = !value.isEmpty
            keyInput = ""
            editingKey = false
            return
        }
        do {
            try VoiceKey.save(value)
            keyInput = ""
            keySaved = !value.isEmpty
            editingKey = false
            if value.isEmpty { source.wrappedValue = VoiceTranscriptionSource.onDevice.rawValue }
            if keySaved { resumeProcessing() }
            message = keySaved ? AppLocalization.text("Key saved.") : nil
        } catch { message = AppLocalization.message(for: error) }
    }
}
