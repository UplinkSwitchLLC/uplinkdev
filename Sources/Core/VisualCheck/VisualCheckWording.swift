import Foundation

public enum VisualCheckToolName {
    public static let capture = "visual_check_capture"
    public static let list = "visual_check_list"
    public static let compare = "visual_check_compare"

    public static let all = [capture, list, compare]
}

public enum VisualCheckWording {
    public static let tabEmpty = "Visual checks this workspace's agent or you capture appear here, with the before, the after and what changed."

    public static let keptLocally = "The pictures are kept in this workspace's own git-ignored scratch folder and were not attached."

    static func needsName(_ tool: String) -> String {
        "\(tool) needs a 'name' for the check, up to \(VisualCheck.nameLimit) characters, such as \"pricing page\"."
    }

    static let needsPhase = "visual_check_capture needs a 'phase': \"before\" or \"after\"."

    static let bothSubjects = "Give either 'route' or 'window', not both. Nothing was captured."

    static func needsSubject(_ name: String) -> String {
        "There is no check named \"\(name)\" yet, so visual_check_capture needs a 'route' (a page in the browser pane) "
            + "or a 'window' (a native window, through computer use) to say what to photograph. Nothing was captured."
    }

    static func otherSubject(_ check: VisualCheck) -> String {
        "The check \"\(check.name)\" is of \(check.subject.label). Leave 'route' and 'window' out to photograph that "
            + "again, or give the check another name to photograph something else. Nothing was captured."
    }

    static let needsTitle = "'window' needs a 'title': some of the text of that window's title, as computer_windows shows it."

    static func viewport(_ name: String) -> String {
        "'\(name)' is a whole number of points from \(VisualCheckRequest.viewportRange.lowerBound) to "
            + "\(VisualCheckRequest.viewportRange.upperBound)."
    }

    static func noWorkspace(_ tool: String) -> String {
        "\(tool) could not find this workspace's worktree, so there is nowhere to keep a picture. Nothing was done."
    }

    static func noPicture(_ reason: String) -> String {
        reason + " No picture was kept."
    }

    static func noWindow(_ title: String) -> String {
        "No window that computer use may reach from this workspace has a title containing \"\(title)\". Nothing was "
            + "captured. computer_windows lists the ones it can reach."
    }

    static func manyWindows(_ title: String, count: Int) -> String {
        "\(count) windows computer use may reach have a title containing \"\(title)\", so UplinkDev cannot tell which "
            + "one to photograph. Give more of the title. Nothing was captured."
    }

    static func noCheck(_ name: String) -> String {
        "There is no visual check named \"\(name)\" in this workspace. visual_check_list lists the ones there are."
    }

    static func notKept(_ error: Error) -> String {
        "The picture was taken but could not be kept: \(error.localizedDescription). Nothing was recorded."
    }

    static func captured(_ check: VisualCheck, phase: VisualCheckPhase, path: String) -> String {
        guard let shot = check.shot(phase) else { return "Captured nothing." }
        var sentence = "Captured the \(phase.rawValue) picture of \"\(check.name)\", \(check.subject.label), "
            + "\(shot.size.label) pixels at \(shot.stateLabel). It is at \(path)."
        if case .route(_, let viewport?) = check.subject {
            sentence += " The browser pane is photographed at its own size, which is not changed to the \(viewport.label) "
                + "asked for, so resize the pane if the two must match."
        }
        let other: VisualCheckPhase = phase == .before ? .after : .before
        if check.shot(other) == nil {
            sentence += " Capture \(other.rawValue) to compare."
        } else {
            sentence += " visual_check_compare compares it with the \(other.rawValue) picture."
        }
        return sentence
    }

    static func compared(_ comparison: VisualCheckComparison, check: VisualCheck, worktree: String) -> String {
        var lines = [comparison.verdict.sentence]
        for phase in VisualCheckPhase.allCases {
            guard let shot = check.shot(phase) else { continue }
            lines.append(
                "\(phase.title): \(VisualCheckShelf.path(of: shot.file, worktree: worktree)), \(shot.size.label), "
                    + "\(shot.stateLabel)."
            )
        }
        if let diff = comparison.diffPath {
            lines.append("Diff: \(diff). Unchanged pixels are dimmed and changed ones tinted.")
        }
        return lines.joined(separator: "\n")
    }

    static func diffTooLarge(_ text: String) -> String {
        text + "\nThe diff picture is larger than UplinkDev sends in one answer, so read it from its path."
    }
}
