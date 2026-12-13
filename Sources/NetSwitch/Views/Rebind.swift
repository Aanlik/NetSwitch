import SwiftUI
import NetSwitchCore

struct UnboundLocation: Identifiable {
    enum Key: Hashable { case rule(UUID), defaultLocation, fallback }
    let id: Key
    let title: String
    let oldName: String

    static func entries(backup: Backup, locations: [Location]) -> [Self] {
        let ids = Set(locations.map(\.id))
        var rows = backup.rules.filter { !ids.contains($0.locationID) }
            .map { Self(id: .rule($0.id), title: $0.ssid, oldName: $0.locationName) }
        if let reference = backup.preferences.defaultLocation, !ids.contains(reference.id) {
            rows.append(Self(id: .defaultLocation, title: L("Default Location"), oldName: reference.name))
        }
        if let reference = backup.preferences.fallbackLocation, !ids.contains(reference.id) {
            rows.append(Self(id: .fallback, title: L("Unmatched Wi-Fi"), oldName: reference.name))
        }
        return rows
    }
}

struct RebindView: View {
    @ObservedObject var model: Controller
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [UnboundLocation.Key: UUID] = [:]

    private var rows: [UnboundLocation] { UnboundLocation.entries(backup: model.backup, locations: model.locations) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Rebind Locations")).font(.title2.weight(.semibold))
            Text(L("Choose new targets for missing positions. Matching names are suggestions only."))
                .foregroundStyle(.secondary)
            if rows.isEmpty {
                Text(L("No locations need rebinding.")).padding(.vertical)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row.title).font(.headline)
                                Text(F("Previous target: %@", row.oldName)).foregroundStyle(.secondary)
                                Picker(L("Target Location"), selection: Binding(get: { choices[row.id] }, set: { choices[row.id] = $0 })) {
                                    Text(L("Leave Unchanged")).tag(nil as UUID?)
                                    ForEach(model.locations) { location in
                                        Text(location.name == row.oldName ? F("%@ (same name)", location.name) : location.name)
                                            .tag(Optional(location.id))
                                    }
                                }
                            }
                            Divider()
                        }
                    }.padding(2)
                }.frame(maxHeight: 285)
            }
            HStack {
                Spacer()
                Button(L("Close")) { dismiss() }
                Button(L("Confirm Rebinding"), action: apply)
                    .buttonStyle(.borderedProminent)
                    .disabled(!rows.contains { choices[$0.id] != nil })
            }
        }.padding(22).frame(width: 550)
    }

    private func apply() {
        var backup = model.backup
        for row in rows {
            guard let id = choices[row.id], let location = model.locations.first(where: { $0.id == id }) else { continue }
            switch row.id {
            case .rule(let ruleID):
                guard let index = backup.rules.firstIndex(where: { $0.id == ruleID }) else { continue }
                backup.rules[index].locationID = location.id
                backup.rules[index].locationName = location.name
            case .defaultLocation: backup.preferences.defaultLocation = LocationReference(location)
            case .fallback: backup.preferences.fallbackLocation = LocationReference(location)
            }
        }
        model.replace(backup)
        dismiss()
    }
}
