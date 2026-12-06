import SwiftUI

/// The Settings window (Command-Comma). One tab per topic, at most about
/// six. Each tab is a grouped Form that sizes to its content, so the
/// window grows to fit and shows no scroll bar it does not need.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .noInitialFocus()
    }

    @ViewBuilder
    private func page(_ tab: SettingsTab) -> some View {
        switch tab {
        case .performance:
            HardwareView().fitsContent(max: 960).frame(width: 600)
        case .tools:
            Form { ToolsSettings() }.formStyle(.grouped).fitsContent(max: 640).frame(width: 600)
        case .references:
            Form { ReferencesSettings() }.formStyle(.grouped).fitsContent(max: 720).frame(width: 600)
        default:
            form(tab)
        }
    }

    @ViewBuilder
    private func form(_ tab: SettingsTab) -> some View {
        Form {
            switch tab {
            case .general: GeneralSettings(); UpdateSettings()
            case .folders: FoldersSettings()
            case .appearance: AppearanceSettings()
            case .storage: StorageSettings()
            case .health: HealthSettings()
            case .performance, .tools, .references: EmptyView()
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        // Eight tabs fit the toolbar from 600 points; narrower, the last goes under ».
        .frame(width: 600)
    }
}

/// The Settings tabs. Snapshot mode walks through every case.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, folders, performance, tools, references, health, appearance, storage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .folders: "Folders"
        case .references: "References"
        case .health: "Health"
        case .performance: "Performance"
        case .tools: "Tools"
        case .appearance: "Appearance"
        case .storage: "Storage"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .folders: "folder"
        case .references: "books.vertical"
        case .health: "heart.text.square"
        case .performance: "cpu"
        case .tools: "shippingbox"
        case .appearance: "paintpalette"
        case .storage: "internaldrive"
        }
    }
}

struct GeneralSettings: View {
    @AppStorage("confirmDelete") private var confirmDelete = true
    @AppStorage(PhoneNotifier.enabledKey) private var phoneOn = false
    @AppStorage(PhoneNotifier.recipientKey) private var phoneTo = ""
    @State private var phoneResult: String?

    var body: some View {
        Section("Sessions") {
            Toggle("Ask before deleting sessions", isOn: $confirmDelete)
        }
        Section {
            Toggle("Message my phone about runs", isOn: $phoneOn)
            TextField("Number or Apple ID", text: $phoneTo, prompt: Text("+44… or name@icloud.com"))
                .disabled(!phoneOn)
            Button("Send a Test Message") {
                phoneResult = "Sending…"
                Task { phoneResult = await PhoneNotifier.send("GenACGT test message", to: phoneTo.trimmingCharacters(in: .whitespaces)) ?? "Sent. Look at your phone." }
            }
            .disabled(!phoneOn || phoneTo.trimmingCharacters(in: .whitespaces).isEmpty)
            if let phoneResult { Text(phoneResult).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Phone")
        } footer: {
            Text("When a run starts, at each quarter, when it ends or fails, and when it stands still for half an hour, GenACGT writes to you in Messages. It goes through your Apple ID to the address above and nowhere else. The first message asks macOS to let GenACGT control Messages.")
        }
    }
}

/// Cache cleanup and Self-Destruct.
struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var cache: [URL] = []
    @State private var cacheSize: Int64 = 0
    @State private var uninstalling = false

    var body: some View {
        Section {
            LabeledContent("Temporary files") {
                Text(cache.isEmpty ? "None" : "\(cacheSize.formatted(.byteCount(style: .file))) in \(cache.count) \(cache.count == 1 ? "item" : "items")")
                    .foregroundStyle(.secondary)
            }
            Button("Clear Cache") {
                Housekeeping.clear(cache)
                refresh()
            }
            .disabled(cache.isEmpty || model.runs.isRunning)
            .help(model.runs.isRunning ? "Wait for the run to finish" : "Delete leftovers of cancelled runs and the app’s caches")
        } header: {
            Text("Cache")
        } footer: {
            Text("The app’s caches (indexes of lab files in read-only folders are built again when needed), temporary work, and what cancelled or interrupted runs left. Kits, results, and downloaded data stay.")
        }
        Section {
            Button("Uninstall GenACGT…", role: .destructive) { uninstalling = true }
                .disabled(model.runs.isRunning)
                .help("Remove GenACGT from this Mac, keeping references, tools, or results if you like")
        } header: {
            Text("Uninstall")
        } footer: {
            Text("Removes the app, its database, settings, and caches. You choose whether the kits database, reference genomes, and the files GenACGT made stay.")
        }
        .onAppear(perform: refresh)
        .sheet(isPresented: $uninstalling) {
            UninstallSheet().environment(model)
        }
    }

    private func refresh() {
        cache = Housekeeping.cacheItems(sessions: model.sessions, referenceFolder: model.sharedFolder(.reference), indexDownloadGoing: model.indexDownloads.isWorking,
                                        referenceDownloadGoing: model.referenceDownloads.isWorking)
        cacheSize = Housekeeping.size(of: cache)
    }
}
