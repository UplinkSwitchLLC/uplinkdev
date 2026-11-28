import Foundation

struct VisualCheckRequest: Sendable, Equatable {
    static let viewportRange = 200...8_000
    static let titleLimit = 200

    let name: String
    let phase: VisualCheckPhase
    let subject: VisualCheckSubject?

    static func parse(_ request: MCPRequest) -> Result<VisualCheckRequest, PaneRefusal> {
        guard let name = VisualCheck.cleanName(request.stringParam("name")) else {
            return .failure(PaneRefusal(VisualCheckWording.needsName(VisualCheckToolName.capture)))
        }
        guard let phase = request.stringParam("phase").flatMap(VisualCheckPhase.init(rawValue:)) else {
            return .failure(PaneRefusal(VisualCheckWording.needsPhase))
        }
        let route = present(request.param("route"))
        let window = present(request.param("window"))
        switch (route, window) {
        case (.some, .some):
            return .failure(PaneRefusal(VisualCheckWording.bothSubjects))
        case (.some(let route), nil):
            return self.route(route).map { VisualCheckRequest(name: name, phase: phase, subject: $0) }
        case (nil, .some(let window)):
            return self.window(window).map { VisualCheckRequest(name: name, phase: phase, subject: $0) }
        case (nil, nil):
            return .success(VisualCheckRequest(name: name, phase: phase, subject: nil))
        }
    }

    func resolve(against existing: VisualCheck?) -> Result<VisualCheckSubject, PaneRefusal> {
        guard let existing else {
            guard let subject else { return .failure(PaneRefusal(VisualCheckWording.needsSubject(name))) }
            return .success(subject)
        }
        guard let subject else { return .success(existing.subject) }
        guard subject.isSame(as: existing.subject) else {
            return .failure(PaneRefusal(VisualCheckWording.otherSubject(existing)))
        }
        if case .window = existing.subject { return .success(existing.subject) }
        return .success(subject)
    }

    private static func present(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null else { return nil }
        return value
    }

    private static func route(_ value: JSONValue) -> Result<VisualCheckSubject, PaneRefusal> {
        let fields = value.objectValue ?? [:]
        let url: String
        switch BrowserGoTool.address(fields["url"]?.stringValue ?? value.stringValue) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let address): url = address
        }
        switch (dimension(fields["width"], name: "width"), dimension(fields["height"], name: "height")) {
        case (.failure(let refusal), _), (_, .failure(let refusal)):
            return .failure(refusal)
        case (.success(let width?), .success(let height?)):
            return .success(.route(url: url, viewport: VisualCheckPixelSize(width: width, height: height)))
        case (.success(nil), .success(nil)):
            return .success(.route(url: url, viewport: nil))
        case (.success, .success):
            return .failure(PaneRefusal("Give both 'width' and 'height' for the viewport, or neither."))
        }
    }

    private static func dimension(_ value: JSONValue?, name: String) -> Result<Int?, PaneRefusal> {
        guard let value, value != .null else { return .success(nil) }
        guard let number = value.intValue, viewportRange.contains(number) else {
            return .failure(PaneRefusal(VisualCheckWording.viewport(name)))
        }
        return .success(number)
    }

    private static func window(_ value: JSONValue) -> Result<VisualCheckSubject, PaneRefusal> {
        let raw = value.objectValue?["title"]?.stringValue ?? value.stringValue ?? ""
        let title = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, title.count <= titleLimit else { return .failure(PaneRefusal(VisualCheckWording.needsTitle)) }
        return .success(.window(bundle: nil, titleMatch: title))
    }
}
