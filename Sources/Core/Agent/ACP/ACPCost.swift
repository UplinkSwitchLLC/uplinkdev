import Foundation

public struct ACPCost: Sendable, Hashable {
    public let amount: Double
    public let currency: String

    public init(amount: Double, currency: String) {
        self.amount = amount
        self.currency = currency
    }

    public var dollars: Double? { currency.uppercased() == "USD" ? amount : nil }

    static func decode(_ json: JSONValue?) -> ACPCost? {
        guard let json, let amount = json["amount"]?.doubleValue else { return nil }
        return ACPCost(amount: amount, currency: json["currency"]?.stringValue ?? "USD")
    }
}
