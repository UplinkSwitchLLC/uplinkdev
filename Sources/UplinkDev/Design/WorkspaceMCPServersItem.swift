import SwiftUI
import Core

struct WorkspaceMCPServersItem: View {
    var workspace: Workspace

    private var model: MCPHubModel { .shared }

    var body: some View {
        Menu(MCPHubWording.workspaceMenu) {
            if model.servers.isEmpty {
                Text(MCPHubWording.workspaceMenuEmpty)
            } else {
                ForEach(model.servers) { server in
                    Toggle(server.name, isOn: Binding(
                        get: { model.uses(server, in: workspace.id) },
                        set: { model.set(server, on: $0, in: workspace.id) }
                    ))
                }
            }
        }
    }
}
