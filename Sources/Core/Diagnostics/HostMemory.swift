import Darwin

public enum MemoryPressure: String, Sendable, Hashable, Codable {
    case normal
    case warning
    case critical
    case unknown

    public init(kernelLevel level: Int32) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }
}

public struct HostMemory: Sendable, Hashable {
    public var total: UInt64
    public var free: UInt64
    public var pressure: MemoryPressure

    public init(total: UInt64, free: UInt64, pressure: MemoryPressure) {
        self.total = total
        self.free = free
        self.pressure = pressure
    }

    public var json: JSONValue {
        .object([
            "total_bytes": .integer(Int(clamping: total)),
            "free_bytes": .integer(Int(clamping: free)),
            "pressure": .string(pressure.rawValue),
        ])
    }

    public static func read() -> HostMemory {
        HostMemory(total: total(), free: free(), pressure: pressure())
    }

    private static func total() -> UInt64 {
        var bytes: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname("hw.memsize", &bytes, &size, nil, 0) == 0 ? bytes : 0
    }

    private static func free() -> UInt64 {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        var page: vm_size_t = 0
        guard host_page_size(mach_host_self(), &page) == KERN_SUCCESS else { return 0 }
        return (UInt64(statistics.free_count) + UInt64(statistics.speculative_count)) * UInt64(page)
    }

    private static func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .unknown }
        return MemoryPressure(kernelLevel: level)
    }
}
