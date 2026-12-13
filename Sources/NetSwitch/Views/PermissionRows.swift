import SwiftUI

struct LocationPermissionRow: View {
    @ObservedObject var model: Controller

    var body: some View {
        LabeledContent(L("Location Services")) {
            switch model.locationAuth {
            case .authorizedAlways:
                Text(L("Enabled")).foregroundStyle(.secondary)
            case .notDetermined:
                Button(L("Allow Wi-Fi Name Access…"), action: model.locationAction)
            default:
                HStack {
                    Text(L("Not Allowed")).foregroundStyle(.secondary)
                    Button(L("Open Location Settings…"), action: model.locationAction)
                }
            }
        }
    }
}

struct NotificationPermissionRow: View {
    @ObservedObject var model: Controller

    var body: some View {
        LabeledContent(L("Notification Permission")) {
            if model.requestingNotifications {
                Text(L("Check the top-right corner or Notification Center.")).foregroundStyle(.secondary)
            } else {
                switch model.notificationAuth {
                case .notDetermined:
                    Button(L("Allow Failure Alerts…"), action: model.notificationAction)
                case .denied:
                    HStack {
                        Text(L("Not Allowed")).foregroundStyle(.secondary)
                        Button(L("Open Notification Settings…"), action: model.notificationAction)
                    }
                case nil:
                    ProgressView().controlSize(.small)
                default:
                    Text(L("Enabled")).foregroundStyle(.secondary)
                }
            }
        }
    }

}

struct LoginItemRow: View {
    @ObservedObject var model: Controller

    var body: some View {
        Toggle(L("Open at Login"), isOn: Binding(get: { model.login == .enabled }, set: model.loginAction))
        if model.login == .requiresApproval {
            Button(L("Review Login Items…")) { model.loginAction(true) }
        }
    }
}
