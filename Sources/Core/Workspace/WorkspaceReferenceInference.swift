import Foundation

public enum WorkspaceReferenceInference {
    public static func keys(inBranch branch: String) -> [String] {
        var found: [String] = []
        let characters = Array(branch)
        var index = 0
        while index < characters.count {
            guard startsToken(characters, at: index) else {
                index += 1
                continue
            }
            if let (key, end) = key(in: characters, from: index) {
                if !found.contains(key) { found.append(key) }
                index = end
            } else {
                index += 1
            }
        }
        return found
    }

    public static func references(for workspace: Workspace, jiraSite: String?) -> [WorkspaceReference] {
        let context = WorkspaceReferenceContext(jiraSite: jiraSite)
        return keys(inBranch: workspace.branch).compactMap { key in
            guard case .success(let reference) = WorkspaceReferenceParser.parse(key, context: context) else { return nil }
            return reference.by(.branch, at: nil).resolved(jiraSite: jiraSite)
        }
    }

    private static func startsToken(_ characters: [Character], at index: Int) -> Bool {
        guard characters[index].isASCII, characters[index].isLetter else { return false }
        guard index > 0 else { return true }
        let before = characters[index - 1]
        return !(before.isASCII && (before.isLetter || before.isNumber || before == "_"))
    }

    private static func key(in characters: [Character], from start: Int) -> (String, Int)? {
        var index = start
        while index < characters.count, isKeyCharacter(characters[index]) { index += 1 }
        guard index < characters.count, characters[index] == "-" else { return nil }
        let head = String(characters[start..<index])
        index += 1
        let digitsStart = index
        while index < characters.count, characters[index].isASCII, characters[index].isNumber { index += 1 }
        guard index > digitsStart else { return nil }
        if index < characters.count, characters[index].isASCII, characters[index].isLetter || characters[index] == "_" {
            return nil
        }
        let digits = String(characters[digitsStart..<index])
        guard let parts = WorkspaceReferenceParser.keyParts(head + "-" + digits),
              let key = WorkspaceReferenceParser.key(parts)
        else { return nil }
        return (key, index)
    }

    private static func isKeyCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }
}
