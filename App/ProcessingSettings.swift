import NotesCore
import SwiftUI

@MainActor @Observable
final class ProcessingSettingsState {
    var showDetail = false
    var previewKey = true
    private var previewMode = AIEngine.openAI
    private var previewFeatures: [AIFeature: AIEngine] = [:]
    private var previewModel = LocalModel.defaultModel
    private var previewDownloads: Set<LocalModel> = [.defaultModel]
    let preview: Bool

    init() {
        preview = false
    }

    var mode: AIEngine { preview ? previewMode : AISettings.mode }
    var model: LocalModel { preview ? previewModel : AISettings.model }

    func installed(_ model: LocalModel) -> Bool {
        preview ? previewDownloads.contains(model) : LocalModels.shared.installed(model)
    }

    func engine(_ feature: AIFeature) -> AIEngine {
        preview ? previewFeatures[feature] ?? previewMode : AISettings.engine(feature)
    }

    func uses(_ engine: AIEngine) -> Bool {
        AIFeature.allCases.contains { self.engine($0) == engine }
    }

    func select(_ value: AIEngine, for feature: AIFeature? = nil) {
        if let feature {
            if preview { previewFeatures[feature] = value }
            else { AISettings.set(value, for: feature) }
        } else if preview {
            previewFeatures.removeAll()
            previewMode = value
        } else {
            AISettings.select(value)
        }
        if value == .local, !installed(model) {
            if let existing = LocalModel.catalog.first(where: { $0.supported && installed($0) }) {
                choose(existing)
            } else {
                showDetail = true
            }
        }
        if value == .openAI, !(preview ? previewKey : VoiceKey.load() != nil) {
            showDetail = true
        }
    }

    func choose(_ model: LocalModel) {
        guard !model.retired else { return }
        if preview { previewModel = model }
        else { AISettings.model = model }
    }

    func download(_ model: LocalModel) {
        guard !model.retired else { return }
        if preview {
            previewDownloads.insert(model)
            choose(model)
        } else {
            LocalModels.shared.download(model)
        }
    }

    func remove(_ model: LocalModel) {
        if preview { previewDownloads.remove(model) }
        else { LocalModels.shared.remove(model) }
    }

    func disconnect() {
        let previous = AIFeature.allCases.map { ($0, engine($0)) }
        if mode == .openAI { select(.system) }
        for (feature, value) in previous {
            let replacement: AIEngine = value == .openAI ? .system : value
            if engine(feature) != replacement { select(replacement, for: feature) }
        }
    }
}

struct ProcessingSettings: View {
    let state: ProcessingSettingsState
    @AppStorage(AISettings.revisionKey) private var revision = 0
    @AppStorage("voiceModel") private var apiModel = "gpt-5.4-mini"
    @State private var confirmCloud = false

    private var selection: Binding<AIEngine> {
        Binding(get: { state.mode }, set: { next in
            if next == .openAI { confirmCloud = true }
            else { state.select(next) }
        })
    }

    var body: some View {
        let _ = revision
        Section {
            Picker("Processing", selection: selection) {
                Text("System processing").tag(AIEngine.system)
                #if os(iOS)
                Text("Local AI").tag(AIEngine.local)
                #else
                Text("Local model").tag(AIEngine.local)
                #endif
                Text("OpenAI").tag(AIEngine.openAI)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.vertical, 4)
            .accessibilityIdentifier("processing-mode")
            .alert("Use OpenAI for all features?", isPresented: $confirmCloud) {
                Button("Cancel", role: .cancel) {}
                Button("Use OpenAI") { state.select(.openAI) }
            } message: {
                Text("Audio and text will be sent to OpenAI. API charges apply. This replaces individual feature settings.")
            }
            Button { state.showDetail = true } label: {
                HStack {
                    Label("Model and features", systemImage: "slider.horizontal.3")
                        .layoutPriority(1)
                    Spacer()
                    modelName.foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-settings")
        } header: {
            Text("Speech and text processing")
        } footer: {
            if state.uses(.openAI) {
                Text("Features set to OpenAI send audio or text to OpenAI.")
            } else {
                Text("Speech and text processing runs on this device.")
            }
        }
    }

    private var modelName: Text {
        switch state.mode {
        case .local:
            return state.installed(state.model) ? Text(verbatim: state.model.title) : Text("Download required")
        case .openAI:
            return Text(verbatim: apiModel.replacingOccurrences(of: "gpt-", with: "GPT-")
                .replacingOccurrences(of: "-mini", with: " mini"))
        case .system: return Text(verbatim: "Apple")
        case .off: return Text("Off")
        }
    }
}

struct ModelSettings: View {
    let state: ProcessingSettingsState
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AISettings.revisionKey) private var revision = 0
    @State private var pendingCloud: AIFeature?
    @State private var pendingDownload: LocalModel?
    @State private var pendingRemoval: LocalModel?
    private let store = LocalModels.shared

    var body: some View {
        let _ = revision
        NavigationStack {
            Form {
                Section {
                    ForEach(LocalModel.catalog, id: \.self) { model in
                        modelRow(model)
                    }
                    if state.installed(.qwen8) { modelRow(.qwen8) }
                    if !state.preview, let error = store.error {
                        Text(error).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } header: {
                    Text("Local models")
                } footer: {
                    if state.uses(.local), !state.installed(state.model) {
                        Text("Download a model to process text locally. Speech can still be transcribed on this device.")
                    }
                }
                Section {
                    feature(.meetings, "Meeting summaries", "person.2")
                    feature(.voice, "Voice notes", "waveform")
                    feature(.formatting, "Text formatting", "text.alignleft")
                    feature(.proofreading, "Proofreading", "text.badge.checkmark")
                    feature(.tripDirections, "Getting There", "tram.fill")
                } header: {
                    Text("Features")
                } footer: {
                    Text("Changing the main mode resets individual choices. In OpenAI mode, this device separates speakers and sends speech clips to OpenAI.")
                }
                VoiceAPISettings(state: state)
            }
            .formStyle(.grouped)
            .navigationTitle("Model and features")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            #else
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20).padding(.bottom, 15)
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 540, minHeight: 390, idealHeight: 565)
        #else
        .presentationDetents([.height(590), .large])
        .presentationContentInteraction(.scrolls)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        #endif
        .alert("Use OpenAI for this feature?", isPresented: presented($pendingCloud), presenting: pendingCloud) { feature in
            Button("Cancel", role: .cancel) {}
            Button("Use OpenAI") { state.select(.openAI, for: feature) }
        } message: { feature in
            if feature == .tripDirections {
                Text("OpenAI will receive the start, destination and arrival time only after you confirm.")
            } else {
                Text("This feature will send audio or text to OpenAI. API charges apply.")
            }
        }
        .alert("Download model?", isPresented: presented($pendingDownload), presenting: pendingDownload) { model in
            Button("Cancel", role: .cancel) {}
            Button("Download") { state.download(model) }
        } message: { model in
            let bytes = ByteCountFormatStyle(style: .file, allowedUnits: [.gb]).locale(AppLocalization.locale)
            Text(verbatim: model.title + " · " + bytes.format(model.size))
        }
        .alert("Remove downloaded model?", isPresented: presented($pendingRemoval), presenting: pendingRemoval) { model in
            Button("Cancel", role: .cancel) {}
            Button("Remove Download", role: .destructive) { state.remove(model) }
        } message: { model in
            Text(verbatim: model.title)
        }
    }

    private func presented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func feature(_ feature: AIFeature, _ title: LocalizedStringKey, _ icon: String) -> some View {
        Picker(selection: Binding(get: { state.engine(feature) }, set: { next in
            if next == .openAI { pendingCloud = feature }
            else { state.select(next, for: feature) }
        })) {
            Text("System processing").tag(AIEngine.system)
            Text("Local AI").tag(AIEngine.local)
            Text("OpenAI").tag(AIEngine.openAI)
            Text("Off").tag(AIEngine.off)
        } label: {
            Label(title, systemImage: icon)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("processing-feature-\(feature.rawValue)")
    }

    private func modelRow(_ model: LocalModel) -> some View {
        let installed = state.installed(model)
        let supported = state.preview || model.supported
        let selected = installed && supported && state.model == model
        let details = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: model.title).font(.body.weight(.medium))
            Text(model.size, format: .byteCount(style: .file, allowedUnits: [.gb]))
                .font(.caption).foregroundStyle(.secondary)
            if !model.retired && !supported {
                Text("Insufficient device memory").font(.caption).foregroundStyle(.secondary)
            }
        }
        return HStack(spacing: 12) {
            if model.retired {
                details.padding(.leading, 34)
            } else {
                Button { state.choose(model) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                            .font(.title3).frame(width: 24).accessibilityHidden(true)
                        details
                    }
                }
                .buttonStyle(.plain)
                .disabled(!installed || !supported)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("choose-\(model.rawValue)")
            }
            Spacer()
            if installed {
                Menu {
                    Button("Remove Download", systemImage: "trash", role: .destructive) {
                        pendingRemoval = model
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Model Actions")
                .accessibilityIdentifier("manage-\(model.rawValue)")
            } else if !state.preview, let fraction = store.progress[model] {
                ProgressView(value: fraction).frame(maxWidth: 110)
                    .accessibilityLabel("Download")
                    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
                Button("Cancel", systemImage: "xmark.circle") { store.cancel(model) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            } else if supported && !model.retired {
                Button { pendingDownload = model } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("download-\(model.rawValue)")
            }
        }.padding(.vertical, 2)
    }
}
