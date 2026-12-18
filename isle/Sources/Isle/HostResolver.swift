import Darwin
import Foundation

enum HostResolver {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func host(session: String, remotePort: UInt16) -> String? {
        lock.lock()
        if let known = cache[session] {
            lock.unlock()
            return known
        }
        lock.unlock()
        guard let pid = clientPID(port: remotePort), let bundle = appBundle(of: pid) else { return nil }
        lock.lock()
        cache[session] = bundle
        lock.unlock()
        return bundle
    }

    private static func clientPID(port: UInt16) -> pid_t? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:ESTABLISHED", "-Fp"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let own = getpid()
        return output.split(separator: "\n")
            .compactMap { $0.hasPrefix("p") ? pid_t($0.dropFirst()) : nil }
            .first { $0 != own }
    }

    static func appBundle(of start: pid_t) -> String? {
        var pid = start
        for _ in 0..<12 {
            if let path = executablePath(pid), let range = path.range(of: ".app/") {
                let bundlePath = String(path[..<range.lowerBound]) + ".app"
                if isInstalledApp(bundlePath), let id = Bundle(path: bundlePath)?.bundleIdentifier { return id }
            }
            guard let parent = parentPID(pid), parent > 1 else { return nil }
            pid = parent
        }
        return nil
    }

    private static func isInstalledApp(_ path: String) -> Bool {
        let roots = ["/Applications/", "/System/Applications/", NSHomeDirectory() + "/Applications/"]
        return roots.contains { path.hasPrefix($0) }
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    private static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
