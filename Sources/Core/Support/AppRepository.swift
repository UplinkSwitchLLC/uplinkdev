import Foundation

public enum AppRepository {
    public static let host = GitLabHosts.cloud
    public static let path = "uplinkswitch/uplinkdev"

    public static let page = URL(string: "https://\(host)/\(path)")!
    public static let issuesURL = URL(string: "https://\(host)/\(path)/-/issues")!
    public static let readmeURL = URL(string: "https://\(host)/\(path)/-/blob/main/README.md")!

    public static let urlLimit = 6_000

    public static let cutNotice =
        "\n\nThe rest of this report was cut off here because it did not fit in a link."

    public static func newIssueURL(
        title: String,
        body: String,
        labels: [String] = [],
        cut: (String) -> String = { $0 + cutNotice }
    ) -> URL {
        let full = link(title: title, body: body, labels: labels)
        guard full.absoluteString.count > urlLimit else { return full }

        if let kept = longestFit(of: body, { link(title: title, body: cut($0), labels: labels) }) {
            return link(title: title, body: cut(kept), labels: labels)
        }

        let shorter = longestFit(of: title, { link(title: $0, body: "", labels: labels) }) ?? ""
        return link(title: shorter, body: "", labels: labels)
    }

    public static func labelAction(_ labels: [String]) -> String? {
        guard !labels.isEmpty else { return nil }
        return "/label " + labels.map { "~\"\($0)\"" }.joined(separator: " ")
    }

    private static func longestFit(of text: String, _ build: (String) -> URL) -> String? {
        guard build("").absoluteString.count <= urlLimit else { return nil }

        var fits = 0
        var tooMany = text.count
        while fits < tooMany {
            let candidate = (fits + tooMany + 1) / 2
            if build(String(text.prefix(candidate))).absoluteString.count <= urlLimit {
                fits = candidate
            } else {
                tooMany = candidate - 1
            }
        }
        return String(text.prefix(fits))
    }

    private static func link(title: String, body: String, labels: [String]) -> URL {
        var components = URLComponents(string: "https://\(host)/\(path)/-/issues/new")!
        let description = [body, labelAction(labels)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        components.percentEncodedQuery =
            "\(escaped("issue[title]"))=\(escaped(title))&\(escaped("issue[description]"))=\(escaped(description))"
        return components.url!
    }

    private static func escaped(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
}
