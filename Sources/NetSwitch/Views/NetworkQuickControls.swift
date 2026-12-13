import SwiftUI

struct NetworkQuickControls: View {
    @ObservedObject var model: Controller

    var body: some View {
        Picker(L("Auto-Switching"), selection: Binding(get: { model.pause }, set: model.setPause)) {
            ForEach(Pause.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
        }.fixedSize()
        Button(L("Apply Rules Now"), action: model.calibrate).disabled(model.busy)
    }
}
