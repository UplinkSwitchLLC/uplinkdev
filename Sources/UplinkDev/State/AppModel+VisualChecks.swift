import Core
import Foundation

extension AppModel {
    func visualCheckCameraForBridge() -> VisualCheckCamera {
        VisualCheckCamera(
            browser: { [weak self] command, workspaceID in
                guard let self else { return .refused("UplinkDev is still starting up.") }
                return await self.driveBrowserForBridge(command, in: workspaceID)
            },
            control: ComputerUseModel.shared.control,
            desk: ComputerUseModel.drive
        )
    }

    func captureVisualCheckForOwner(
        _ check: VisualCheck, phase: VisualCheckPhase, in workspace: Workspace
    ) async -> String? {
        guard let store else { return "UplinkDev is still starting up." }
        let capture: VisualCheckCapture
        switch await visualCheckCameraForBridge().captureForOwner(check.subject, in: workspace.id, store: store) {
        case .failure(let refusal): return refusal.sentence
        case .success(let taken): capture = taken
        }
        let git = await VisualCheckGitState.read(worktree: workspace.path)
        do {
            _ = try await VisualCheckModel.shared.shelf.record(
                capture.png, phase: phase, name: check.name, subject: capture.subject,
                in: workspace, git: git, store: store
            )
            return nil
        } catch let refusal as PaneRefusal {
            return refusal.sentence
        } catch {
            return "The picture was taken but could not be kept: \(error.localizedDescription)"
        }
    }
}
