import Foundation

public struct GatewayStreamRepair: Sendable {
    private struct Call: Sendable {
        var key: String
        var name: String
        var arguments = ""
    }

    private let tools: [GatewayTool]
    private var responseID = ""
    private var calls: [Int: Call] = [:]
    private var order: [Int] = []
    private var held = ""
    private var released = ""
    private var capturing = false
    private var releasedText = false
    private var finished = false
    private var failed = false
    private var hadCalls = false

    public private(set) var notes: [String] = []
    public private(set) var convertedText = false

    public init(tools: [GatewayTool]) {
        self.tools = tools
    }

    public mutating func repair(_ events: [GatewayStreamEvent]) -> [GatewayStreamEvent] {
        var out: [GatewayStreamEvent] = []
        for event in events {
            switch event {
            case .start(let id, _):
                responseID = id
                out.append(event)
            case .textDelta(let delta):
                guard !tools.isEmpty, !finished else {
                    out.append(event)
                    continue
                }
                held += delta
                let release = releasable()
                if !release.isEmpty {
                    released += release
                    releasedText = releasedText || !release.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    out.append(.textDelta(release))
                }
            case .toolCallStart(let index, let id, let name):
                if calls[index] == nil { order.append(index) }
                calls[index] = Call(key: id, name: name, arguments: calls[index]?.arguments ?? "")
            case .toolCallDelta(let index, let arguments):
                if calls[index] == nil {
                    order.append(index)
                    calls[index] = Call(key: "", name: "")
                }
                calls[index]?.arguments += arguments
            case .finish(let reason):
                out += flush(converting: true)
                out.append(.finish(stop(reason)))
                finished = true
            case .failure:
                out += flush(converting: false)
                out.append(event)
                failed = true
            case .thinkingDelta, .thinkingSignature, .redactedThinking, .usage:
                out.append(event)
            }
        }
        return out
    }

    public mutating func finish(cleanly: Bool) -> [GatewayStreamEvent] {
        guard !finished, !failed else { return [] }
        finished = true
        var out = flush(converting: cleanly)
        guard cleanly else { return out }
        let reason: GatewayStopReason = hadCalls ? .toolUse : .endTurn
        GatewayRepair.note(
            "the stream ended without its finish marker; it was closed here with stop reason "
                + (reason == .toolUse ? "tool use" : "end turn"),
            into: &notes
        )
        out.append(.finish(reason))
        return out
    }

    private mutating func flush(converting: Bool) -> [GatewayStreamEvent] {
        var out: [GatewayStreamEvent] = []
        var text = held
        held = ""
        var converted: [GatewayRepair.TextCall] = []
        if converting, !text.isEmpty,
           let found = GatewayRepair.textToolCalls(
               in: text, tools: tools, wholeAnswer: !releasedText && order.isEmpty, after: released
           ) {
            text = found.text
            converted = found.calls
            convertedText = true
        }
        if !text.isEmpty, !(converted.count > 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            out.append(.textDelta(text))
        }
        var seen = Set<String>()
        var next = (order.max() ?? -1) + 1
        var emitted = 0
        for index in order {
            guard let call = calls[index] else { continue }
            out += emit(call, at: index, ordinal: emitted, seen: &seen, generated: call.key.isEmpty)
            emitted += 1
        }
        for call in converted {
            GatewayRepair.note("turned a \(call.name) call the model wrote as text (\(call.format)) into a real tool call", into: &notes)
            out += emit(Call(key: "", name: call.name, arguments: call.arguments), at: next, ordinal: emitted, seen: &seen, generated: false)
            next += 1
            emitted += 1
        }
        hadCalls = hadCalls || emitted > 0
        calls = [:]
        order = []
        return out
    }

    private mutating func emit(_ call: Call, at index: Int, ordinal: Int, seen: inout Set<String>, generated: Bool) -> [GatewayStreamEvent] {
        var id = call.key
        if id.isEmpty || seen.contains(id) {
            id = GatewayRepair.callID(seed: responseID, index: ordinal, avoiding: seen)
            if !call.key.isEmpty {
                GatewayRepair.note("gave the \(call.name) call a new id, its id \(call.key) repeated an earlier call's", into: &notes)
            } else if generated {
                GatewayRepair.note("gave the \(call.name) call an id, the provider sent none", into: &notes)
            }
        }
        seen.insert(id)
        let arguments = GatewayRepair.repairedArguments(call.arguments, name: call.name, notes: &notes)
        var out: [GatewayStreamEvent] = [.toolCallStart(index: index, id: id, name: call.name)]
        if !arguments.isEmpty { out.append(.toolCallDelta(index: index, arguments: arguments)) }
        return out
    }

    private mutating func stop(_ reason: GatewayStopReason) -> GatewayStopReason {
        guard reason == .endTurn, hadCalls else { return reason }
        GatewayRepair.note("set the stop reason to tool use, since the answer carries tool calls", into: &notes)
        return .toolUse
    }

    private mutating func releasable() -> String {
        if capturing { return "" }
        if !releasedText {
            let lead = held.drop { $0.isWhitespace }
            if lead.isEmpty { return "" }
            if lead.first == "{" {
                capturing = true
                return ""
            }
        }
        if let marker = GatewayRepair.toolCallMarkers.compactMap({ held.range(of: $0)?.lowerBound }).min() {
            capturing = true
            let release = String(held[held.startIndex ..< marker])
            held = String(held[marker...])
            return release
        }
        let keep = Self.partialMarkerLength(at: held)
        let cut = held.index(held.endIndex, offsetBy: -keep)
        let release = String(held[held.startIndex ..< cut])
        held = String(held[cut...])
        return release
    }

    static func partialMarkerLength(at text: String) -> Int {
        var longest = 0
        for marker in GatewayRepair.toolCallMarkers {
            for length in stride(from: min(marker.count - 1, text.count), to: longest, by: -1)
                where text.hasSuffix(marker.prefix(length)) {
                longest = length
                break
            }
        }
        return longest
    }
}
