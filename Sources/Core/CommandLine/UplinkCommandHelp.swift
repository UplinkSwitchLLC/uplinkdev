import Foundation

public enum UplinkCommandHelp {
    public static func text(topic: String?) -> String {
        let exact = UplinkCommandVerb.all.first { $0.words.joined(separator: " ") == topic }
        if let topic, let verb = exact ?? UplinkCommandVerb.all.first(where: { $0.words.first == topic }) {
            return """
                \(verb.usage) [--name value ...]

                \(verb.summary.prefix(1).uppercased() + verb.summary.dropFirst()).
                Calls the bridge tool \(verb.tool). 'uplinkdev tools --json' shows every argument it takes.
                """
        }
        let width = UplinkCommandVerb.all.map { $0.words.joined(separator: " ").count }.max() ?? 0
        let verbs = UplinkCommandVerb.all.map { verb in
            let words = verb.words.joined(separator: " ")
            return "  " + words.padding(toLength: width + 2, withPad: " ", startingAt: 0) + verb.summary
        }.joined(separator: "\n")
        return """
            uplinkdev drives the running UplinkDev from a shell, as its owner.

            Usage: uplinkdev [--json] [--app dev|primary|<bundle id>] <command> [arguments]

            Commands:
            \(verbs)
              \("wait".padding(toLength: width + 2, withPad: " ", startingAt: 0))wait until a workspace is at rest (--timeout, --interval, in seconds)
              \("tools".padding(toLength: width + 2, withPad: " ", startingAt: 0))every bridge tool this connection may call
              \("call".padding(toLength: width + 2, withPad: " ", startingAt: 0))call any tool: uplinkdev call <tool> --name value, or a JSON object
              \("install".padding(toLength: width + 2, withPad: " ", startingAt: 0))link this command into ~/.local/bin (--directory)

            Arguments are named with --name value (dashes or underscores); a flag alone means true; a
            list takes commas. Words after the named ones fill the command's unnamed arguments, the
            last of them taking the rest of the line: uplinkdev say tidy-fjord run the tests again.

            --json prints only the answer's JSON, without the untrusted content markers.
            Exit status: 0 done, 1 the call failed, 2 usage, 3 waiting on the owner, 4 timed out,
            69 UplinkDev is not running, 70 refused.
            """
    }
}
