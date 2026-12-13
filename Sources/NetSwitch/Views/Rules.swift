import SwiftUI
import UniformTypeIdentifiers
import NetSwitchCore

struct RuleEditorRequest: Identifiable {
    let id = UUID()
    var existing: Rule?
    var initialSSID = ""
    var initialTarget: UUID?
}

struct RulesView: View {
    @ObservedObject var model: Controller
    @State private var selected: UUID?
    @State private var previewSSID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { model.ruleRequest = RuleEditorRequest() } label: { Label(L("Add Rule"), systemImage: "plus") }
                Button(L("Edit…")) { model.ruleRequest = RuleEditorRequest(existing: rule) }.disabled(rule == nil)
                Button(L("Remove"), role: .destructive) {
                    var backup = model.backup; backup.rules.removeAll { $0.id == selected }; model.replace(backup); selected = nil
                }.disabled(rule == nil)
                if !UnboundLocation.entries(backup: model.backup, locations: model.locations).isEmpty {
                    Button(L("Rebind Locations…")) { model.showRebind = true }
                }
                Spacer()
                Button(L("Import…"), action: importBackup)
                Button(L("Export…"), action: exportBackup)
            }.padding([.top, .horizontal], 10)
            List(selection: $selected) {
                ForEach(model.backup.rules) { rule in
                    let target = model.locations.first { $0.id == rule.locationID }
                    HStack {
                        Text(rule.ssid)
                        if !rule.enabled { Text(L("Disabled")).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if let target { Text(target.name).foregroundStyle(.secondary) }
                        else { Label(rule.locationName, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        Toggle(L("Enable Rule"), isOn: Binding(get: { rule.enabled }, set: { enabled in
                            var backup = model.backup
                            guard let index = backup.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                            backup.rules[index].enabled = enabled
                            model.replace(backup)
                        })).toggleStyle(.switch).controlSize(.small).labelsHidden()
                            .accessibilityLabel(Text(L("Enable Rule") + " · " + rule.ssid))
                    }.tag(rule.id)
                }
            }.overlay { if model.backup.rules.isEmpty { Text(L("Add a Wi-Fi rule to choose a location automatically.")).foregroundStyle(.secondary) } }
            Form {
                Section(L("Rule Preview · No Changes")) {
                    TextField(L("SSID to preview (blank uses current Wi-Fi)"), text: $previewSSID)
                    let ssid = trimmed(previewSSID).isEmpty ? model.network.ssid : previewSSID
                    LabeledContent(L("Target Location"), value: model.previewTarget(for: ssid) ?? "—")
                    LabeledContent(L("Result")) {
                        Text(model.preview(for: ssid))
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker(L("Unmatched Wi-Fi"), selection: unmatchedChoice) {
                        Text(L("Keep Current Location")).tag(UnmatchedChoice.keep)
                        Text(L("Switch to Default Location")).tag(UnmatchedChoice.useDefault)
                        ForEach(model.locations) { location in
                            Text(F("Switch to %@", location.name)).tag(UnmatchedChoice.location(location.id))
                        }
                        if let reference = missing(model.backup.preferences.fallbackLocation) {
                            Text(F("Location unavailable: %@", reference.name)).tag(UnmatchedChoice.location(reference.id))
                        }
                    }
                    Picker(L("Default Location"), selection: defaultChoice) {
                        Text(L("System Automatic Location")).tag(nil as UUID?)
                        ForEach(model.locations) { Text($0.name).tag(Optional($0.id)) }
                        if let reference = missing(model.backup.preferences.defaultLocation) {
                            Text(F("Location unavailable: %@", reference.name)).tag(Optional(reference.id))
                        }
                    }
                }
                LabeledContent(L("Debounce Delay")) {
                    Stepper(F("%@ seconds", model.backup.preferences.debounce.formatted(.number.precision(.fractionLength(0...1)))),
                            value: Binding(get: { model.backup.preferences.debounce }, set: {
                        var backup = model.backup; backup.preferences.debounce = $0; model.replace(backup)
                    }), in: 0...30, step: 0.5)
                }
            }.formStyle(.grouped).frame(height: 324)
        }
    }

    private enum UnmatchedChoice: Hashable { case keep, useDefault, location(UUID) }

    private var unmatchedChoice: Binding<UnmatchedChoice> {
        Binding(get: {
            let preferences = model.backup.preferences
            guard preferences.fallback else { return .keep }
            return preferences.fallbackLocation.map { .location($0.id) } ?? .useDefault
        }, set: { choice in
            var backup = model.backup
            switch choice {
            case .keep:
                backup.preferences.fallback = false
                backup.preferences.fallbackLocation = nil
            case .useDefault:
                backup.preferences.fallback = true
                backup.preferences.fallbackLocation = nil
            case .location(let id):
                guard let location = model.locations.first(where: { $0.id == id }) else { return }
                backup.preferences.fallback = true
                backup.preferences.fallbackLocation = LocationReference(location)
            }
            model.replace(backup)
        })
    }

    private var defaultChoice: Binding<UUID?> {
        Binding(get: { model.backup.preferences.defaultLocation?.id }, set: { id in
            var backup = model.backup
            if let id {
                guard let location = model.locations.first(where: { $0.id == id }) else { return }
                backup.preferences.defaultLocation = LocationReference(location)
            } else {
                backup.preferences.defaultLocation = nil
            }
            model.replace(backup)
        })
    }

    private func missing(_ reference: LocationReference?) -> LocationReference? {
        guard let reference, !model.locations.contains(where: { $0.id == reference.id }) else { return nil }
        return reference
    }

    private var rule: Rule? { model.backup.rules.first { $0.id == selected } }
    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = L("Import replaces all rules and preferences. Network locations are not changed.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try Backup.read(Data(contentsOf: url))
            model.replace(imported)
            selected = nil
            if !UnboundLocation.entries(backup: imported, locations: model.locations).isEmpty {
                model.showRebind = true
            }
        }
        catch { model.problem = F("Could not import backup: %@", error.localizedDescription) }
    }
    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "NetSwitch.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.backup.encoded().write(to: url, options: .atomic) }
        catch { model.problem = error.localizedDescription }
    }
}

struct RuleEditor: View {
    @ObservedObject var model: Controller
    let request: RuleEditorRequest
    private var existing: Rule? { request.existing }
    @Environment(\.dismiss) private var dismiss
    @State private var ssid = ""
    @State private var target: UUID?
    @State private var enabled = true
    @State private var results: [String] = []
    @State private var scanning = false
    @State private var scanMessage: String?

    private var duplicate: Bool { model.backup.rules.contains { $0.id != existing?.id && $0.ssid == trimmed(ssid) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L(existing == nil ? "Add Rule" : "Edit Rule")).font(.title2.weight(.semibold))
            TextField(L("Wi-Fi Name (SSID)"), text: $ssid)
            HStack {
                Button(L("Use Current Wi-Fi")) { ssid = model.network.ssid ?? "" }.disabled(model.network.ssid == nil)
                Button(L("Scan Nearby Wi-Fi")) { scan() }.disabled(scanning)
                if scanning { ProgressView().controlSize(.small) }
                if !results.isEmpty {
                    Menu(L("Choose Wi-Fi…")) {
                        ForEach(results, id: \.self) { name in Button(name) { ssid = name } }
                    }
                }
            }
            if let scanMessage { Text(scanMessage).font(.callout).foregroundStyle(.secondary) }
            Picker(L("Target Location"), selection: $target) {
                Text(L("Choose a location")).tag(nil as UUID?)
                ForEach(model.locations) { Text($0.name).tag(Optional($0.id)) }
            }
            Toggle(L("Enable Rule"), isOn: $enabled)
            if duplicate { Text(L("A rule already exists for this Wi-Fi name.")).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save Rule")) {
                    guard let location = model.locations.first(where: { $0.id == target }) else { return }
                    var backup = model.backup
                    var rule = Rule(ssid: ssid, locationID: location.id, locationName: location.name)
                    rule.enabled = enabled
                    if let existing { rule.id = existing.id; backup.rules.removeAll { $0.id == existing.id } }
                    backup.rules.append(rule)
                    model.replace(backup); dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(trimmed(ssid).isEmpty || duplicate || !model.locations.contains { $0.id == target })
            }
        }.padding(22).frame(width: 490)
            .onAppear {
                enabled = existing?.enabled ?? true
                ssid = existing?.ssid ?? request.initialSSID
                let desired = existing?.locationID ?? request.initialTarget
                target = model.locations.first { $0.id == desired }?.id
            }
    }
    private func scan() {
        scanning = true; scanMessage = nil; results = []
        Task {
            defer { scanning = false }
            do {
                results = try await model.scan()
                if results.isEmpty { scanMessage = L("No Wi-Fi names returned. Check Location Services or enter a name manually.") }
            } catch { scanMessage = error.localizedDescription }
        }
    }
}
