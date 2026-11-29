import Foundation

extension GatewayService {
    func declaredRequest(_ body: GatewayJSON, client: any GatewayClientCodec.Type) -> GatewayCanonicalRequest? {
        guard body["tools"]?.items?.isEmpty == false else { return nil }
        return try? client.decodeRequest(body)
    }

    func repaired(
        _ answer: GatewayCanonicalResponse, request: GatewayCanonicalRequest, target: GatewayResolvedTarget, exchange: Exchange
    ) async -> GatewayCanonicalResponse {
        let repaired = GatewayRepair.response(answer, tools: GatewayRepair.repairableTools(request))
        await recordRepairs(repaired.notes, learned: repaired.convertedText, target: target, exchange: exchange)
        return repaired.response
    }

    func sameWireRepair(
        _ answer: GatewayCanonicalResponse,
        attempt: Attempt,
        exchange: Exchange,
        client: any GatewayClientCodec.Type,
        body: GatewayJSON
    ) async -> (answer: GatewayCanonicalResponse, request: GatewayCanonicalRequest)? {
        guard let request = declaredRequest(body, client: client) else { return nil }
        guard GatewayRepair.choices(body) == 1 else {
            await recordRepairs([Self.manyChoices(body)], learned: false, target: attempt.target, exchange: exchange)
            return nil
        }
        let repaired = GatewayRepair.response(answer, tools: GatewayRepair.repairableTools(request))
        guard repaired.convertedText || (attempt.repairsToolCalls && !repaired.notes.isEmpty) else { return nil }
        let notes = ["decoded and re-encoded this answer so the tool calls the model wrote as text could be repaired"] + repaired.notes
        await recordRepairs(notes, learned: repaired.convertedText, target: attempt.target, exchange: exchange)
        return (repaired.response, request)
    }

    static func manyChoices(_ body: GatewayJSON) -> String {
        "left the answer as the provider sent it: the request asked for \(GatewayRepair.choices(body)) choices, "
            + "and a repair would keep only the first"
    }

    func repairsToolCalls(_ attempt: Attempt, body: GatewayJSON) -> Bool {
        attempt.repairsToolCalls && GatewayRepair.choices(body) == 1
    }

    func recordRepairs(_ notes: [String], learned: Bool, target: GatewayResolvedTarget, exchange: Exchange) async {
        var notes = notes
        if learned, await routeHealth.markWritesToolCallsAsText(target.label) {
            notes.append("\(target.label) writes tool calls as text, so its later answers are decoded and repaired")
        }
        guard !notes.isEmpty else { return }
        let added = notes
        await telemetry.update(exchange.record) { record in
            record.notes += added.filter { !record.notes.contains($0) }
        }
    }
}
