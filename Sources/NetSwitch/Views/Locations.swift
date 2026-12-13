import SwiftUI
import NetSwitchCore

struct LocationsView: View {
    @ObservedObject var model: Controller
    @State private var selected: UUID?
    @State private var draft: NetworkDraft?
    @State private var create = false
    @State private var deleting = false
    @State private var name = ""
    @State private var editing = false

    private var location: Location? { model.locations.first { $0.id == selected } }
    private var canDelete: Bool {
        guard let location else { return false }
        return !location.current && !location.isDefault && model.locations.count > 1 && !model.busy
    }

    var body: some View {
        VStack(spacing: 0) {
            quickControls
            Divider()
            locationBrowser
        }
    }

    private var quickControls: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.current?.name ?? "—").font(.headline)
                    .accessibilityLabel(F("Location: %@", model.current?.name ?? "—"))
                Text(F("Wi-Fi: %@", model.network.ssid ?? "—")).font(.callout).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer()
            NetworkQuickControls(model: model)
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }

    private var locationBrowser: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(model.locations) { location in
                        HStack {
                            Text(location.name)
                            Spacer()
                            if location.current { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                .accessibilityLabel(L("Active Location")) }
                        }.tag(location.id)
                    }
                }
                Divider()
                HStack {
                    Button { name = ""; create = true } label: { Label(L("New Location"), systemImage: "plus") }.disabled(model.busy)
                    Spacer()
                    Button(role: .destructive) { deleting = true } label: { Image(systemName: "trash") }
                        .disabled(!canDelete).help(L("Delete Location")).accessibilityLabel(L("Delete Location"))
                }.padding(8)
            }.frame(minWidth: 190, idealWidth: 220)
            Group {
                if let location {
                    if editing, let draft {
                        VStack(spacing: 0) {
                            HStack {
                                Button { editing = false; reload() } label: {
                                    Label(L("Back to Location"), systemImage: "chevron.left")
                                }.disabled(model.busy)
                                Spacer()
                            }.padding(10)
                            Divider()
                            editor(location, draft: draft)
                        }
                    } else {
                        summary(location)
                    }
                } else {
                    Text(L("Select a network location.")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(minWidth: 440)
        }
        .onAppear { selectInitial(); reload() }
        .onChange(of: selected) { _ in editing = false; reload() }
        .onChange(of: model.locations.map(\.id)) { _ in selectInitial() }
        .onChange(of: model.network.interface) { _ in reload() }
        .onChange(of: model.configRevision) { _ in selectInitial(); reload() }
        .sheet(isPresented: $create) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("New Location")).font(.title2.weight(.semibold))
                TextField(L("Location Name"), text: $name)
                HStack {
                    Spacer()
                    Button(L("Cancel")) { create = false }.keyboardShortcut(.cancelAction)
                    Button(L("Save & Apply")) { create = false; model.submit(.create(trimmed(name))) }
                        .keyboardShortcut(.defaultAction).disabled(!validName)
                }
            }.padding(22).frame(width: 390)
        }
        .confirmationDialog(L("Delete Location"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L("Save & Apply"), role: .destructive) { if let location { model.submit(.delete(location)) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(F("Delete “%@” and its network settings? Rules that refer to this location will need a new target.", location?.name ?? ""))
        }
    }

    private func summary(_ location: Location) -> some View {
        Form {
            Section(location.name) {
                LabeledContent(L("Network Location")) {
                    if location.current {
                        Label(L("Active Location"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Button(L("Switch to This Location")) { model.manual(location) }
                            .buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                }
            }
            Section(L("IP & DNS")) {
                if let draft {
                    LabeledContent(L("Wi-Fi Service"), value: draft.service)
                    LabeledContent(L("Configure IPv4"), value: L(draft.manual ? "Manual" : "Using DHCP"))
                    if draft.manual { LabeledContent(L("IPv4 Address"), value: draft.ip) }
                    LabeledContent(L("DNS Servers"), value: draft.dns.isEmpty
                                   ? L("Automatic DNS") : draft.dns.replacingOccurrences(of: "\n", with: ", "))
                    Button(L("Edit IP & DNS…")) { reload(); editing = true }.disabled(model.busy)
                } else {
                    Text(L("No unique Wi-Fi service was found for this location.")).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped)
    }

    private var validName: Bool {
        let name = trimmed(name)
        return !name.isEmpty && !name.hasPrefix("-") && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && !model.locations.contains { $0.name == name }
    }

    private func selectInitial() {
        if location == nil { selected = model.current?.id ?? model.locations.first?.id }
    }
    private func reload() {
        draft = location.flatMap { NetworkDraft.read($0, device: model.network.interface) }
    }
    private func field<T>(_ key: WritableKeyPath<NetworkDraft, T>, _ defaultValue: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: key] ?? defaultValue }, set: { draft?[keyPath: key] = $0 })
    }
    @ViewBuilder private func issue(_ issue: NetworkInputIssue?, warning: Bool = false) -> some View {
        if let issue {
            Label(L(issue.rawValue), systemImage: warning ? "exclamationmark.triangle" : "exclamationmark.circle")
                .font(.callout).foregroundStyle(warning ? Color.orange : Color.red)
        }
    }

    private func editor(_ location: Location, draft: NetworkDraft) -> some View {
        Form {
            Section(location.name) {
                LabeledContent(L("Wi-Fi Service"), value: draft.service)
                if !draft.editable {
                    Text(L("This IPv4 mode is not supported by the editor. Its settings have been left unchanged."))
                        .foregroundStyle(.secondary)
                }
                Picker(L("Configure IPv4"), selection: field(\.manual, false)) {
                    Text(L("Using DHCP")).tag(false)
                    Text(L("Manual")).tag(true)
                }
                if draft.manual {
                    TextField(L("IPv4 Address"), text: field(\.ip, ""))
                    issue(draft.validation.ip)
                    TextField(L("Subnet Mask"), text: field(\.mask, ""))
                    issue(draft.validation.mask)
                    TextField(L("Router"), text: field(\.router, ""))
                    issue(draft.validation.router)
                    issue(draft.validation.warning, warning: true)
                }
            }
            Section(L("DNS Servers")) {
                TextEditor(text: field(\.dns, "")).font(.system(.body, design: .monospaced))
                    .frame(minHeight: 58).accessibilityLabel(L("DNS Servers"))
                issue(draft.validation.dns)
                Text(L("Enter IPv4 or IPv6 addresses, one per line or comma-separated. Leave blank for automatic DNS."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if !location.current {
                    Text(L("Applying to an inactive location briefly switches the network, then restores the original location."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L("Reload"), action: reload).disabled(model.busy)
                    Spacer()
                    Button(L("Save & Apply")) { model.submit(.edit(location, draft)) }
                        .buttonStyle(.borderedProminent).disabled(!draft.validation.valid || draft.commands == nil || !draft.editable || model.busy)
                }
            }
        }.formStyle(.grouped)
    }
}
