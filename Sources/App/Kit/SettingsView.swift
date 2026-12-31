import GTCore
import SwiftUI

/// What fills in the forms, a page for each tool, and one with every license.
public struct SettingsView: View {
    static let general = "general", iPhone = "iphone"
    let phones: PhoneHost?
    let registry: CommandRegistry
    let tools: [ModuleDescriptor]
    /// A tool's id, `general` or `iPhone`; nil shows the licenses.
    @State private var page: String? = SettingsView.general
    public init(registry: CommandRegistry, phones: PhoneHost? = nil) {
        self.phones = phones
        self.registry = registry
        tools = registry.modules.map { $0.descriptor }.filter { $0.id != "project" }
    }

    public var body: some View {
        // Every tool has a page, more than fit in a row of tabs.
        NavigationSplitView {
            SettingsPages(tools: tools, hasPhones: phones != nil, page: $page).toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: 230, ideal: 230, max: 260)
        } detail: {
            if page == Self.general {
                GeneralPage().navigationTitle("General")
            } else if page == Self.iPhone, let phones {
                PhonePage(host: phones).navigationTitle(Text(verbatim: "iPhone"))
            } else if let tool = tools.first(where: { $0.id == page }) {
                ToolPage(tool: tool, registry: registry).navigationTitle(tool.name)
            } else {
                LicensesPage(tools: tools).navigationTitle("Licenses")
            }
        }
        .frame(width: 780, height: 520)
    }
}

struct SettingsPages: View {
    let tools: [ModuleDescriptor]
    var hasPhones = false
    @Binding var page: String?
    var body: some View {
        List(selection: Binding(get: { page ?? "" }, set: { page = $0.isEmpty ? nil : $0 })) {
            Section {
                Label("General", systemImage: "gearshape").tag(SettingsView.general)
                if hasPhones { Label { Text(verbatim: "iPhone") } icon: { Image(systemName: "iphone") }.tag(SettingsView.iPhone) }
            }
            Section { ForEach(tools, id: \.id) { Label($0.name, systemImage: $0.symbol).tag($0.id) } }
            Section { Label("Licenses", systemImage: "doc.text").tag("") }
        }
        .listStyle(.sidebar)
    }
}

/// Settings for the whole app. They fill in forms; commands don't read them, see FormDefaults.
struct GeneralPage: View {
    @AppStorage(FormDefaults.Key.engine) private var engine = ""
    @AppStorage(FormDefaults.Key.minutes) private var minutes = 0.0
    @AppStorage(FormDefaults.Key.hints) private var hints = true
    @AppStorage(FormDefaults.Key.metrics) private var metrics = true
    @State private var engines: [String] = []
    static let limits: [Double] = [15, 30, 60, 120, 240, 480]

    var body: some View {
        Form {
            Section {
                Picker("Engine profile", selection: $engine) {
                    Text("None").tag("")
                    ForEach(engines, id: \.self) { Text(verbatim: $0).tag($0) }
                    if !engine.isEmpty, !engines.contains(engine) { Text("\(engine) (not found)").tag(engine) }
                }
                Picker("Time limit on the GPU", selection: $minutes) {
                    Text("As the form suggests").tag(0.0)
                    ForEach(Self.limits, id: \.self) { Text(verbatim: Duration.seconds($0 * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))).tag($0) }
                    // Whoever wrote another number sees it.
                    if minutes != 0, !Self.limits.contains(minutes) { Text(verbatim: Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))).tag(minutes) }
                }
            } header: { Text("Fill in forms") } footer: {
                Text("The time limit is for forms that ask for one, such as cloth training. It never starts or approves a run. Agents and the command line don't use these settings.")
            }
            Section("Studios") {
                Toggle(isOn: Binding(get: { hints && metrics }, set: { hints = $0; metrics = $0 })) {
                    Text("Show hints and measurements")
                    Text("The tips and numbers beside the pictures, in the studios that have them.")
                }
            }
        }
        .formStyle(.grouped)
        .task { engines = await Task.detached { EngineProfile.namesForEveryProject() }.value }
    }
}

struct MaterialSettings: View {
    let presets: [String]
    @AppStorage(FormDefaults.Key.materialPreset) private var preset = ""
    @AppStorage(FormDefaults.Key.green) private var green = ""
    @AppStorage(FormDefaults.Key.advanced) private var advanced = false

    var body: some View {
        Section {
            Picker("Preset for new materials", selection: $preset) {
                Text("None").tag("")
                ForEach(presets, id: \.self) { Text(verbatim: CommandFormModel.shown($0)).tag($0) }
            }
            Picker("Normal maps", selection: $green) {
                Text("As the engine expects").tag("")
                Text(verbatim: "OpenGL (+Y)").tag("up")
                Text(verbatim: "DirectX (−Y)").tag("down")
            }
        } header: { Text("Fill in forms") } footer: {
            Text("For making a material from a picture and for exporting one material. A dropped picture gets no preset, and a project's export follows its engine profile.")
        }
        Section("Editor") { Toggle("Open the advanced controls with a material", isOn: $advanced) }
    }
}

struct ToolPage: View {
    let tool: ModuleDescriptor
    let registry: CommandRegistry
    private var presets: [String] {
        guard case .choice(let all)? = registry.command("material.import")?.input.fields.first(where: { $0.name == "preset" })?.kind else { return [] }
        return all
    }
    var body: some View {
        Form {
            if tool.id == "material" { MaterialSettings(presets: presets) }
            Section {
                LabeledContent("Version") { Text(verbatim: tool.toolVersion).textSelection(.enabled) }
                LabeledContent("License") { Text(verbatim: tool.license) }
            }
            if !tool.licenseNotes.isEmpty {
                Section("License notes") { ForEach(tool.licenseNotes, id: \.self) { Text(withLinks(tr($0))) } }
            }
        }
        .formStyle(.grouped)
    }
}

/// Web addresses in a text can be clicked.
func withLinks(_ text: String) -> AttributedString {
    var shown = AttributedString(text)
    let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    for match in finder?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
        if let url = match.url, url.scheme == "https", let range = Range(match.range, in: text), let part = Range(range, in: shown) { shown[part].link = url }
    }
    return shown
}

/// A file such as NOTICE from a tool's own folder. The build puts them in Notices.json, by the tool's id.
struct Notice: Decodable, Equatable {
    let name, text: String

    static func all(in resources: URL) -> [String: [Notice]] {
        guard let data = try? Data(contentsOf: resources.appending(path: "Notices.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: [Notice]].self, from: data)) ?? [:]
    }
}

struct LicensesPage: View {
    let tools: [ModuleDescriptor]
    @State private var text = ""
    @State private var notices: [String: [Notice]] = [:]
    var body: some View {
        Form {
            Section("Game Tools and its tools") {
                LabeledContent("Game Tools") { Text(verbatim: "Apache-2.0") }
                ForEach(tools, id: \.id) { tool in
                    LabeledContent(tool.name) { Text(verbatim: tool.license) }
                    ForEach(tool.licenseNotes, id: \.self) { Text(withLinks(tr($0))).font(.callout).foregroundStyle(.secondary) }
                    if let own = notices[tool.id] {
                        DisclosureGroup("Notices") {
                            ForEach(own, id: \.name) { Text(verbatim: $0.text).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                        .accessibilityLabel("Notices of \(tool.name)")
                    }
                }
            }
            if !text.isEmpty {
                Section("Apache License 2.0") {
                    ScrollView { Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled) }.frame(height: 180).accessibilityLabel("License text")
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if let resources = Bundle.main.resourceURL { notices = Notice.all(in: resources) }
            guard let file = Bundle.main.url(forResource: "LICENSE", withExtension: nil) else { return }
            text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }
    }
}
