import SwiftUI
import NetSwitchCore

struct SettingsView: View {
    @ObservedObject var model: Controller
    @State private var tab = 0
    @AppStorage("NetSwitch.CompletedWelcome") private var completedWelcome = false
    @State private var replayWelcome = false

    var body: some View {
        Group {
            if !completedWelcome || replayWelcome {
                WelcomeView(model: model) {
                    completedWelcome = true
                    replayWelcome = false
                    tab = 0
                }
            } else {
                settings
            }
        }
        .sheet(isPresented: $model.showRecovery) { RecoveryReviewView(model: model) }
        .sheet(isPresented: $model.showRebind) { RebindView(model: model) }
        .onChange(of: model.showRebind) { if $0 { tab = 2 } }
        .alert(L("NetSwitch"), isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button(L("OK"), role: .cancel) { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }

    private var settings: some View {
        VStack(spacing: 0) {
            if model.recoveryBlocked {
                HStack {
                    Label(L("Review interrupted network changes"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.orange)
                    Spacer()
                    Button(L("Review Recovery…"), action: model.reviewRecovery)
                }.padding([.top, .horizontal], 14)
            }
            TabView(selection: $tab) {
                overview.tabItem { Label(L("Network Status"), systemImage: "gauge") }.tag(0)
                LocationsView(model: model).tabItem { Label(L("Locations"), systemImage: "network") }.tag(1)
                RulesView(model: model).tabItem { Label(L("Wi-Fi Rules"), systemImage: "arrow.triangle.branch") }.tag(2)
                general.tabItem { Label(L("General"), systemImage: "gearshape") }.tag(3)
                logs.tabItem { Label(L("Activity"), systemImage: "list.bullet.rectangle") }.tag(4)
            }.padding([.top, .horizontal], 14)
            Divider().padding(.top, 12)
            HStack {
                if model.busy { ProgressView().controlSize(.small); Text(L("Applying network changes…")).foregroundStyle(.secondary) }
                Spacer()
                Button(L("Quit NetSwitch")) { NSApp.terminate(nil) }
            }.padding(12)
        }
        .sheet(item: $model.ruleRequest) { RuleEditor(model: model, request: $0) }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Quick Controls")).font(.headline)
                Spacer()
                NetworkQuickControls(model: model)
            }.padding(12)
            Divider()
            Form {
            Section(L("Current Network")) {
                value("Wi-Fi", model.network.ssid ?? "")
                value("Network Location", model.current?.name ?? "")
                value("Wi-Fi Interface", model.network.interface ?? "")
                value("IPv4 Configuration", model.network.ipv4Method.map(ipv4MethodName) ?? "")
                value("IPv4 Address", model.network.ip)
                value("Subnet Mask", model.network.mask)
                value("Router", model.network.router)
                value("DNS Servers", model.network.dns.joined(separator: ", "))
            }
            }.formStyle(.grouped)
        }
    }

    private func ipv4MethodName(_ method: String) -> String {
        switch method {
        case "DHCP": return L("Using DHCP")
        case "Manual": return L("Manual (Static IP)")
        case "INFORM": return L("DHCP with Manual Address")
        case "LinkLocal": return L("Link-Local Address")
        case "Automatic": return L("Automatic")
        case "Disabled": return L("Disabled")
        default: return method
        }
    }

    private func value(_ title: String, _ value: String) -> some View {
        LabeledContent(L(title)) { Text(value.isEmpty ? "—" : value).textSelection(.enabled) }
    }

    private func preference(_ key: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(get: { model.backup.preferences[keyPath: key] }, set: {
            var backup = model.backup; backup.preferences[keyPath: key] = $0; model.replace(backup)
        })
    }

    private var general: some View {
        Form {
            Section(L("Permissions & Startup")) {
                LocationPermissionRow(model: model)
                NotificationPermissionRow(model: model)
                LoginItemRow(model: model)
            }
            Section(L("Appearance")) {
                Toggle(L("Show in Dock"), isOn: preference(\.showDock))
            }
            Section(L("Menu Bar")) {
                Toggle(L("Status Icon"), isOn: preference(\.showMenu))
                Toggle(L("Current Network Location"), isOn: preference(\.showMenuLocation))
                Toggle(L("Live Speed · ↑ Upload / ↓ Download"), isOn: preference(\.showMenuSpeed))
                if !model.backup.preferences.menuVisible && !model.backup.preferences.showDock {
                    Text(L("With both icons hidden, open NetSwitch from Finder or Spotlight."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section(L("Notifications")) {
                Toggle(L("Notify on Successful Switches"), isOn: preference(\.notifications))
                Toggle(L("Play Notification Sound"), isOn: preference(\.sound))
            }
            Section {
                Button(L("Show Setup Guide…")) { replayWelcome = true }
            }
        }.formStyle(.grouped)
    }

    private var logs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Last 100 events · cleared on quit")).foregroundStyle(.secondary)
                Spacer()
                Button(L("Copy Log"), action: model.copyLog).disabled(model.entries.isEmpty)
                Button(L("Clear Log"), action: model.clearLog).disabled(model.entries.isEmpty)
            }.padding([.top, .horizontal], 10)
            List {
                ForEach(Array(model.entries.reversed())) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.message).foregroundStyle(entry.error ? Color.red : Color.primary)
                        Text("\(entry.time.formatted())  ·  \(entry.source)  ·  \(entry.ssid ?? "—")")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 3).textSelection(.enabled)
                }
            }.overlay {
                if model.entries.isEmpty { Text(L("No events yet")).foregroundStyle(.secondary) }
            }
        }
    }
}
