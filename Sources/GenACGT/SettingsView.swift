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
        case .genomes:
            Form { ReferencesSettings() }.formStyle(.grouped).fitsContent(max: 720).frame(width: 600)
        default:
            form(tab)
        }
    }

    @ViewBuilder
    private func form(_ tab: SettingsTab) -> some View {
        Form {
            switch tab {
            // The accent colour joined General (21 December 2026, C3: eight tabs became five).
            case .general: GeneralSettings(); AppearanceSettings(); UpdateSettings()
            case .folders: FoldersSettings()
            case .health: HealthSettings()
            case .advanced: StorageSettings()
            case .genomes: EmptyView()
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .frame(width: 600)
    }
}

/// The Settings tabs (21 December 2026, the person's plan C3: eight became five; Hardware and the bundled tools went to
/// the Developer window, ⌥⌘,). Snapshot mode walks through every case. The raw values stay the old ones where a tab only
/// changed its name, so a remembered tab still opens.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, folders
    case genomes = "references"
    case health
    case advanced = "storage"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .folders: "Folders"
        case .genomes: "Genomes"
        case .health: "Health"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .folders: "folder"
        case .genomes: "books.vertical"
        case .health: "heart.text.square"
        case .advanced: "gearshape.2"
        }
    }
}

/// The Developer window (⌥⌘,): this Mac's hardware and the bundled tools, technical details out of Settings.
struct DeveloperWindow: View {
    static let id = "developer"
    enum Page: String, CaseIterable, Identifiable {
        case hardware = "Hardware", tools = "Bundled Tools"
        var id: String { rawValue }
    }
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.developerPage) {
            HardwareView().fitsContent(max: 960).frame(width: 600)
                .tabItem { Label("Hardware", systemImage: "cpu") }.tag(Page.hardware)
            Form { ToolsSettings() }.formStyle(.grouped).fitsContent(max: 640).frame(width: 600)
                .tabItem { Label("Bundled Tools", systemImage: "shippingbox") }.tag(Page.tools)
        }
        .noInitialFocus()
    }
}

struct GeneralSettings: View {
    @AppStorage("confirmDelete") private var confirmDelete = true
    @AppStorage(PhoneNotifier.enabledKey) private var phoneOn = false
    @AppStorage(PhoneNotifier.recipientKey) private var phoneTo = ""
    @AppStorage(WorkLiveActivity.enabledKey) private var liveActivityOn = true
    @AppStorage(LiveActivityState.alsoInWindowKey) private var activeAlsoInWindow = false
    @State private var phoneResult: String?

    var body: some View {
        Section(own: "Sessions") {
            Toggle("Ask before forgetting sessions", isOn: $confirmDelete)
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
            if let phoneResult { Text(phoneResult).font(.own(.callout)).foregroundStyle(.secondary) }
        } header: {
            Heading("Phone")
        } note: {
            MoreText("GenACGT writes to you in Messages when a run starts, at each quarter, and when it ends or fails.",
                     more: "When a run starts, at each quarter, when it ends or fails, and when it stands still for half an hour, GenACGT writes to you in Messages. It goes through your Apple ID to the address above and nowhere else. The first message asks macOS to let GenACGT control Messages.")
        }
        Section {
            // Named as macOS names them (System Settings › Menu Bar › Live Activities; 16 December 2026, the person's rule).
            Toggle("Live Activities", isOn: $liveActivityOn)
            Toggle("Show Active in the window too", isOn: $activeAlsoInWindow)
                .disabled(!liveActivityOn)
                .help("With Live Activities on, the work's progress is in the menu bar and the title bar leaves it out; turn this on to see it in the title bar as well. Window › Activity (⌥⌘A) shows every tool at work.")
        } header: {
            Heading("Live Activities")
        } note: {
            MoreText("Work, progress, and time left in the Menu Bar. Needs macOS 27.3 or later.",
                     more: "Follow GenACGT's builds, exports, downloads, and readings in the Menu Bar, with how far they are and the time left. Needs macOS 27.3 or later. Also in Window › Live Activities, and in System Settings › Menu Bar › Live Activities.")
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
                Text(cacheSize == 0 ? "None" : "\(cacheSize.formatted(.byteCount(style: .file))) in \(cache.count) \(cache.count == 1 ? "item" : "items")")
                    .foregroundStyle(.secondary)
            }
            Button("Clear Cache") {
                Housekeeping.clear(cache)
                refresh()
            }
            .disabled(cache.isEmpty || model.runs.isRunning)
            .help(model.runs.isRunning ? "Wait for the run to finish" : "Delete leftovers of cancelled runs and the app’s caches")
        } header: {
            Heading("Cache")
        } note: {
            MoreText("What runs left behind, and the app’s caches. Kits, results, and downloads stay.",
                     more: "The app’s caches (indexes of lab files in read-only folders are built again when needed), temporary work, and what cancelled or interrupted runs left. Kits, results, and downloaded data stay.")
        }
        Section {
            Button("Uninstall GenACGT…", role: .destructive) { uninstalling = true }
                .disabled(model.runs.isRunning)
                .help("Remove GenACGT from this Mac, keeping references, tools, or results if you like")
        } header: {
            Heading("Uninstall")
        } note: {
            Text("Removes the app, its database, settings, and caches. You choose whether the kits database, reference genomes, and the files GenACGT made stay.")
        }
        .onAppear(perform: refresh)
        .sheet(isPresented: $uninstalling) {
            UninstallSheet().environment(model).themed()
        }
    }

    private func refresh() {
        cache = Housekeeping.cacheItems(sessions: model.sessions, referenceFolder: model.sharedFolder(.reference), indexDownloadGoing: model.indexDownloads.isWorking,
                                        referenceDownloadGoing: model.referenceDownloads.isWorking)
        cacheSize = Housekeeping.size(of: cache)
    }
}
