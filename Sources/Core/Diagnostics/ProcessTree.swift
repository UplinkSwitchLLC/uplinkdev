import Darwin

public struct ProcessRecord: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var pid: Int32
    public var parent: Int32
    public var name: String
    public var workingDirectory: String?
    public var arguments: [String]
    public var footprint: UInt64
    public var cpuNanoseconds: UInt64

    public init(
        pid: Int32, parent: Int32, name: String, workingDirectory: String? = nil, arguments: [String] = [],
        footprint: UInt64 = 0, cpuNanoseconds: UInt64 = 0
    ) {
        self.pid = pid
        self.parent = parent
        self.name = name
        self.workingDirectory = workingDirectory
        self.arguments = arguments
        self.footprint = footprint
        self.cpuNanoseconds = cpuNanoseconds
    }

    public var description: String { "process \(pid) (\(name))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["pid": pid, "parent": parent, "name": name]) }
}

public struct ProcessTree: Sendable {
    public let records: [Int32: ProcessRecord]

    public init(_ records: [ProcessRecord]) {
        self.records = Dictionary(records.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public subscript(pid: Int32) -> ProcessRecord? { records[pid] }

    public func ancestors(of pid: Int32) -> [Int32] {
        Array(ProcessAncestry.chain(from: pid) { records[$0]?.parent }.dropFirst())
    }

    public func descends(_ pid: Int32, from root: Int32) -> Bool {
        pid != root && ancestors(of: pid).contains(root)
    }

    public static func ofThisUser() -> ProcessTree? {
        guard let processes = ProcessVectors.processesOfThisUser() else { return nil }
        let arguments = ProcessVectors.argumentsOfThisUser() ?? [:]
        let ticks = timebase()
        let records = processes.compactMap { process -> ProcessRecord? in
            guard process.kp_proc.p_stat != SZOMB else { return nil }
            let pid = process.kp_proc.p_pid
            guard pid > 0 else { return nil }
            let usage = usage(of: pid)
            return ProcessRecord(
                pid: pid,
                parent: process.kp_eproc.e_ppid,
                name: name(of: process),
                workingDirectory: ProcessWorkingDirectory.of(pid),
                arguments: arguments[pid] ?? [],
                footprint: usage?.ri_phys_footprint ?? 0,
                cpuNanoseconds: usage.map { ($0.ri_user_time &+ $0.ri_system_time) &* ticks.numer / max(ticks.denom, 1) } ?? 0
            )
        }
        return ProcessTree(records)
    }

    private static func name(of process: kinfo_proc) -> String {
        var command = process.kp_proc.p_comm
        return withUnsafeBytes(of: &command) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func usage(of pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? info : nil
    }

    private static func timebase() -> (numer: UInt64, denom: UInt64) {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS else { return (1, 1) }
        return (UInt64(info.numer), UInt64(info.denom))
    }
}
