import Foundation

public struct ComputerUseRect: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var centre: ComputerUsePoint {
        ComputerUsePoint(x: x + width / 2, y: y + height / 2)
    }

    public func contains(_ point: ComputerUsePoint) -> Bool {
        point.x >= x && point.y >= y && point.x < x + width && point.y < y + height
    }

    func relative(to origin: ComputerUseRect) -> ComputerUseRect {
        ComputerUseRect(x: x - origin.x, y: y - origin.y, width: width, height: height)
    }

    var json: JSONValue {
        .object([
            "x": .integer(Int(x.rounded())),
            "y": .integer(Int(y.rounded())),
            "width": .integer(Int(width.rounded())),
            "height": .integer(Int(height.rounded())),
        ])
    }
}

public struct ComputerUsePoint: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ComputerUseWindow: Sendable, Hashable {
    public var number: UInt32
    public var process: Int32
    public var bundle: String
    public var app: String
    public var title: String
    public var frame: ComputerUseRect
    public var layer: Int

    public init(
        number: UInt32, process: Int32, bundle: String, app: String, title: String,
        frame: ComputerUseRect, layer: Int = 0
    ) {
        self.number = number
        self.process = process
        self.bundle = bundle
        self.app = app
        self.title = title
        self.frame = frame
        self.layer = layer
    }

    var json: JSONValue {
        .object([
            "window": .integer(Int(number)),
            "app": .string(app),
            "bundle": .string(bundle),
            "title": .string(title),
            "frame": frame.json,
        ])
    }
}
