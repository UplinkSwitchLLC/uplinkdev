import Core
import SwiftUI

struct HandoffSheetHost: View {
    @State private var model: HandoffSheetModel
    @Environment(\.dismiss) private var dismiss

    init(transcript: TranscriptModel, workspace: WorkspaceModel) {
        _model = State(initialValue: HandoffSheetModel(transcript: transcript, workspace: workspace))
    }

    var body: some View {
        HandoffSheet(
            sections: model.sections,
            targetKind: model.targetKind,
            modelTag: model.modelTag,
            mode: model.mode,
            plan: model.plan,
            refusal: model.refusal,
            failure: model.failure,
            isWorking: model.isWorking,
            onTarget: { model.choose(kind: $0) },
            onModel: { model.modelTag = $0 },
            onMode: { model.mode = $0 },
            onHandOff: { chosen in
                Task {
                    if await model.handOff(as: chosen) { dismiss() }
                }
            },
            onCancel: { dismiss() }
        )
        .task { await model.measure() }
    }
}
