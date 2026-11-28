import Core
import SwiftUI

struct VisualCheckHost: ViewModifier {
    @Environment(AppModel.self) private var app

    @Bindable private var model = VisualCheckModel.shared

    func body(content: Content) -> some View {
        content
            .task(id: app.store == nil) { await model.start(app) }
            .sheet(item: $model.viewer) { request in
                VisualCheckViewer(request: request) { model.viewer = nil }
            }
    }
}
