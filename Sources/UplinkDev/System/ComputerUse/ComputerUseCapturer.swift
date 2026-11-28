import AppKit
import Core
import ScreenCaptureKit

protocol ComputerUseCapturer: Sendable {
    func capture(_ window: ComputerUseWindow) async throws -> Data
}

struct OneWindowCapturer: ComputerUseCapturer {
    enum Failure: LocalizedError {
        case gone(UInt32)
        case unencodable

        var errorDescription: String? {
            switch self {
            case .gone(let number): "window \(number) is no longer open"
            case .unencodable: "the picture could not be written as a PNG"
            }
        }
    }

    static let longestSide: CGFloat = 2_048

    func capture(_ window: ComputerUseWindow) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let target = content.windows.first(where: { $0.windowID == window.number }) else {
            throw Failure.gone(window.number)
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let scale = CGFloat(filter.pointPixelScale)
        var width = filter.contentRect.width * scale
        var height = filter.contentRect.height * scale
        let longest = max(width, height)
        if longest > Self.longestSide {
            width *= Self.longestSide / longest
            height *= Self.longestSide / longest
        }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(width.rounded()))
        configuration.height = max(1, Int(height.rounded()))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure.unencodable
        }
        return png
    }
}
