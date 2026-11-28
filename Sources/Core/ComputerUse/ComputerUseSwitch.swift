import Foundation

public enum ComputerUseSwitch {
    public static let settingTitle = "Computer use"

    public static let caveat = "Off by default. With it on, an agent in this workspace can list the windows of the apps "
        + "ticked below, take a picture of one of those windows, read what it shows to Accessibility, and click, type, "
        + "press keys and scroll in it. Each call asks you first unless you allowed it. It never reaches UplinkDev, "
        + "System Settings, Keychain Access, a password manager, a terminal, the login window, the Dock or Control Centre. "
        + "What it reads is written by those apps, so text planted in a page or a document can still steer it. "
        + "Command-Escape stops it in every workspace at once."

    public static let saveFailure = "This could not be saved, so it is as it was."

    private static let storedOn = "on"

    static func key(workspace: WorkspaceID) -> String {
        "workspace.\(workspace).computerUse"
    }

    public static func parse(_ stored: String?) -> Bool {
        stored == storedOn
    }

    public static func isOn(_ workspace: WorkspaceID, in store: Store) async -> Bool {
        parse(try? await store.setting(key(workspace: workspace)))
    }

    public static func save(_ isOn: Bool, workspace: WorkspaceID, to store: Store) async throws {
        try await store.setSetting(key(workspace: workspace), isOn ? storedOn : nil)
    }

    public static func workspacesOn(in store: Store) async -> [Workspace] {
        let workspaces = (try? await store.workspaces()) ?? []
        var on: [Workspace] = []
        for workspace in workspaces where await isOn(workspace.id, in: store) {
            on.append(workspace)
        }
        return on
    }

    public static func turnOff(_ workspaces: [WorkspaceID], in store: Store) async -> [WorkspaceID] {
        var failed: [WorkspaceID] = []
        for workspace in workspaces {
            do {
                try await store.setSetting(key(workspace: workspace), nil)
            } catch {
                failed.append(workspace)
            }
        }
        return failed
    }

    public static func turnEveryOneOff(in store: Store) async -> (turnedOff: Int, failed: Bool) {
        guard let workspaces = try? await store.workspaces(includeArchived: true) else { return (0, true) }
        var on: [WorkspaceID] = []
        for workspace in workspaces where await isOn(workspace.id, in: store) {
            on.append(workspace.id)
        }
        let failed = await turnOff(on, in: store)
        return (on.count - failed.count, !failed.isEmpty)
    }
}
