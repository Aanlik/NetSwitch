import SwiftUI

struct WelcomeView: View {
    @ObservedObject var model: Controller
    let finish: () -> Void
    @State private var permissions = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                header
                if permissions {
                    VStack(alignment: .leading, spacing: 14) {
                        LocationPermissionRow(model: model)
                        Text(L("Location access lets macOS share the connected Wi-Fi name with NetSwitch."))
                            .foregroundStyle(.secondary)
                        Divider()
                        NotificationPermissionRow(model: model)
                        Text(L("Optional. By default, NetSwitch only notifies you when something fails."))
                            .foregroundStyle(.secondary)
                        Divider()
                        LoginItemRow(model: model)
                        Text(L("Optional. Start monitoring when you log in to your Mac."))
                            .foregroundStyle(.secondary)
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    Spacer(minLength: 0)
                } else {
                    instruction("1", "Set up a network location", "Open Network Locations to select a location or edit its IP and DNS.")
                    instruction("2", "Link a Wi-Fi network", "Add a Wi-Fi rule, or choose Add Rule for This Wi-Fi in the menu bar.")
                    instruction("3", "Switch when you need to", "Open Network Status to check the connection. Apply Rules Now from Network Status or the menu bar.")
                    Spacer(minLength: 0)
                }
            }.padding(32).frame(maxWidth: 740, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Button(L("Skip Setup"), action: finish)
                Spacer()
                if permissions {
                    Button(L("Back")) { permissions = false }
                    Button(L("Open NetSwitch"), action: finish)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button(L("Continue to Permissions")) { permissions = true }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.padding(18)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 68, height: 68).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(permissions ? L("Set Up Permissions") : L("Welcome to NetSwitch"))
                    .font(.largeTitle.weight(.semibold))
                Text(permissions ? L("Choose what to enable now. You can change these in General.")
                     : L("Match each Wi-Fi network to the right settings."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func instruction(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text(number).font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 25, height: 25).background(.tint.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(L(title)).font(.headline)
                Text(L(detail)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
