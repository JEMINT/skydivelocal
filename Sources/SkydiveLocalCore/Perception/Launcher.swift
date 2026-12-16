import AppKit
import Darwin

/// The app SkydiveLocal was started from (Terminal, iTerm, VS Code …), found by walking up
/// the process tree. Needs no permissions, so `doctor` can name the app that needs them.
public enum Launcher {
    public static func app() -> NSRunningApplication? {
        var pid = getppid()
        for _ in 0..<16 {
            if let app = NSRunningApplication(processIdentifier: pid),
               app.activationPolicy == .regular, app.bundleURL != nil {
                return app
            }
            guard let parent = parentPID(of: pid), parent > 1 else { return nil }
            pid = parent
        }
        return nil
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
