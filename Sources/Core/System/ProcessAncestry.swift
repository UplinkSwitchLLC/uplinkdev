import Darwin

public enum ProcessAncestry {
    public static let depthLimit = 64

    public static func parent(of pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &process, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = process.kp_eproc.e_ppid
        return parent > 0 && parent != pid ? parent : nil
    }

    public static func chain(from pid: pid_t, parent: (pid_t) -> pid_t? = parent(of:)) -> [pid_t] {
        var chain = [pid]
        var current = pid
        while chain.count < depthLimit, let next = parent(current), next > 1, !chain.contains(next) {
            chain.append(next)
            current = next
        }
        return chain
    }
}
