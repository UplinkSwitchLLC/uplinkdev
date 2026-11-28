import Foundation

struct ACPLaunchKey: Sendable, Hashable {
    let alwaysApproves: Bool
    let permission: GatewayJSON?
    let flagModel: String?
}
