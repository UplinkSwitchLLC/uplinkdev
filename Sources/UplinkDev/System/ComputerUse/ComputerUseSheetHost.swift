import SwiftUI
import Core

struct ComputerUseSheetHost: ViewModifier {
    @Environment(AppModel.self) private var app

    @Bindable private var model = ComputerUseModel.shared

    func body(content: Content) -> some View {
        content
            .task(id: app.store == nil) { await model.start(app) }
            .sheet(item: $model.sheet) { request in
                ComputerUseSection(workspace: request.workspace)
            }
    }
}
