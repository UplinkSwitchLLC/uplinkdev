import Foundation

public struct ComputerUseShot: Sendable, Equatable {
    public let window: UInt32
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(window: UInt32, pixelWidth: Int, pixelHeight: Int) {
        self.window = window
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public init?(png: Data, window: UInt32) {
        let bytes = [UInt8](png.prefix(24))
        guard bytes.count == 24, Array(bytes[0..<8]) == Self.signature,
              Array(bytes[12..<16]) == Array("IHDR".utf8) else { return nil }
        let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
        guard width > 0, height > 0 else { return nil }
        self.init(window: window, pixelWidth: width, pixelHeight: height)
    }

    public func screenPoint(x: Double, y: Double, in window: ComputerUseWindow) -> Result<ComputerUsePoint, PaneRefusal> {
        guard self.window == window.number else {
            return .failure(PaneRefusal(
                "The last picture was of window \(self.window), not window \(window.number). "
                    + "Take a computer_screenshot of window \(window.number) and give a point in that picture."
            ))
        }
        guard x >= 0, y >= 0, x < Double(pixelWidth), y < Double(pixelHeight) else {
            return .failure(PaneRefusal(
                "(\(Self.format(x)), \(Self.format(y))) is outside the last picture of that window, which is "
                    + "\(pixelWidth) by \(pixelHeight) pixels. Nothing was done."
            ))
        }
        guard window.frame.width > 0, window.frame.height > 0 else {
            return .failure(PaneRefusal("Window \(window.number) has no size on screen, so there is nowhere to point at."))
        }
        let inside = ComputerUsePoint(
            x: x * window.frame.width / Double(pixelWidth),
            y: y * window.frame.height / Double(pixelHeight)
        )
        let point = ComputerUsePoint(x: window.frame.x + inside.x, y: window.frame.y + inside.y)
        guard window.frame.contains(point) else {
            return .failure(PaneRefusal("That point falls outside window \(window.number) as it is now. Take a new picture."))
        }
        return .success(point)
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    public static let unseenRefusal = "There is no picture of a window to take a point from in this workspace. "
        + "Take a computer_screenshot first, or name an element by its ax id from computer_tree."
}
