import SwiftUI

struct RecoveryReviewView: View {
    @ObservedObject var model: Controller
    @Environment(\.dismiss) private var dismiss
    @State private var discard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L("Review interrupted network changes"), systemImage: "exclamationmark.triangle")
                .font(.title2.weight(.semibold))
            if let review = model.recovery {
                Text(F("Recorded for %@ · %@", review.journal.target.name, review.journal.date.formatted()))
                    .foregroundStyle(.secondary)
                LabeledContent(L("Previous Wi-Fi settings"), value: review.journal.previous.summary)
                LabeledContent(L("Current Wi-Fi settings"), value: review.values?.summary ?? "—")
                LabeledContent(L("Original Location"), value: review.journal.original.name)
                LabeledContent(L("Active Location"), value: review.current ?? "—")
                if review.unchanged {
                    Text(L("The previous settings are already in place."))
                } else if !review.canRestore {
                    Text(L("The current settings differ from this record. Check Network settings before proceeding."))
                        .foregroundStyle(.orange)
                } else {
                    Text(L("Restore the previous Wi-Fi settings and original location, or keep the current configuration."))
                }
            } else {
                Text(L("The recovery record cannot be read or checked. Check Network settings before discarding it."))
                    .foregroundStyle(.orange)
            }
            Text(L("Automatic switching is suspended until you resolve this record."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(L("Keep Current Settings…")) { discard = true }.disabled(model.busy)
                Spacer()
                Button(L("Later")) { dismiss() }.disabled(model.busy)
                if model.recovery?.canRestore == true {
                    Button(L(model.recovery?.unchanged == true ? "Confirm Settings" : "Restore Previous Settings")) {
                        model.resolveRecovery(restore: true)
                    }.buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }
        }.padding(24).frame(width: 620)
            .confirmationDialog(L("Discard Recovery Record?"), isPresented: $discard, titleVisibility: .visible) {
                Button(L("Discard Record"), role: .destructive) { model.resolveRecovery(restore: false) }
                Button(L("Cancel"), role: .cancel) {}
            } message: { Text(L("This keeps your current network configuration unchanged.")) }
    }
}
