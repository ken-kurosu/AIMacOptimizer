import Darwin
import Foundation

struct ProcessIdentity: Codable, Equatable, Hashable {
    let pid: pid_t
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64
    let executablePath: String

    static func read(_ pid: pid_t) -> Self? {
        snapshot(pid)?.identity
    }

    static func snapshot(_ pid: pid_t) -> (identity: Self, parentPID: pid_t)? {
        guard let first = bsdInfo(pid) else { return nil }
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let length = pathBuffer.withUnsafeMutableBytes {
            proc_pidpath(pid, $0.baseAddress, UInt32($0.count))
        }
        guard length > 0, let last = bsdInfo(pid),
              first.pbi_start_tvsec == last.pbi_start_tvsec,
              first.pbi_start_tvusec == last.pbi_start_tvusec else { return nil }

        let path = String(cString: pathBuffer)
        guard path.hasPrefix("/") else { return nil }
        return (.init(pid: pid, startedSeconds: last.pbi_start_tvsec,
                      startedMicroseconds: last.pbi_start_tvusec, executablePath: path),
                pid_t(last.pbi_ppid))
    }

    static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_start_tvsec > 0 else { return nil }
        return info
    }

    func matches(_ current: Self?) -> Bool {
        guard let current else { return false }
        return pid == current.pid
            && startedSeconds == current.startedSeconds
            && startedMicroseconds == current.startedMicroseconds
            && executablePath.utf8.elementsEqual(current.executablePath.utf8)
    }

    // The kernel validates the token's PID version when delivering the signal.
    // Look up the API at runtime so older supported macOS releases can fail closed.
    private typealias SignalByToken = @convention(c) (UnsafeMutablePointer<audit_token_t>, Int32) -> Int32

    private static let signalByToken: SignalByToken? = {
        guard let library = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(library, "proc_signal_with_audittoken") else { return nil }
        return unsafeBitCast(symbol, to: SignalByToken.self)
    }()

    static var supportsVerifiedSignal: Bool { signalByToken != nil }

    func auditToken() -> audit_token_t? {
        var task: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, task) }

        var token = audit_token_t()
        let wordCount = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(wordCount)
        let status = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: wordCount) {
                task_info(task, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, count == wordCount, token.val.5 == UInt32(pid),
              matches(Self.read(pid)) else { return nil }
        return token
    }

    static func sendVerifiedSignal(_ signal: Int32, token: audit_token_t) -> Int32 {
        guard let signalByToken else { return ENOTSUP }
        var target = token
        return signalByToken(&target, signal)
    }

    /// A path change alone does not establish that the original process exited.
    func hasExited() -> Bool {
        if let info = Self.bsdInfo(pid) {
            return info.pbi_start_tvsec != startedSeconds
                || info.pbi_start_tvusec != startedMicroseconds
        }
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    var appPath: String? {
        guard let range = executablePath.range(of: ".app/Contents/") else { return nil }
        return String(executablePath[..<range.lowerBound]) + ".app"
    }
}
