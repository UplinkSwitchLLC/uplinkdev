import Foundation
import Core

@MainActor
enum LaunchPresetLabels {
    static func summary(of preset: ModelPreset, accountName: String? = nil) -> String {
        let catalog = ComposerModelCatalog.shared
        let model = GatewayModelName.isGateway(preset.model) ? preset.model : ComposerOption.label(
            for: preset.model,
            in: catalog.sections(includingCurrent: preset.model, on: preset.backend).flatMap(\.options)
        )
        let effort = ComposerOption.effortLabel(
            for: preset.effort,
            in: catalog.efforts(for: preset.backend, model: preset.model, offeringAgentDefault: true)
        )
        return LaunchPresetSummary.row(preset, modelLabel: model, effortLabel: effort, accountName: accountName)
    }
}
