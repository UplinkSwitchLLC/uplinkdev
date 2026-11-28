import Foundation

public enum QueueSpendReading {
    public static func gateway(_ ledger: GatewayBudgetLedger, workspace: WorkspaceID, since: Date?, calendar: Calendar = .current) -> Double {
        let first = since.map { GatewayBudgetLedger.day(of: $0, calendar: calendar) } ?? ""
        return ledger.days.filter { $0.key >= first }.reduce(0) { $0 + $1.value[GatewayCaller.workspace(workspace).ledgerKey, default: 0] }
    }
}
