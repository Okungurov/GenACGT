import Darwin
import Foundation

/// How far a running process has read a file: its offset in the open file (libproc), for progress
/// of tools that print none (cat feeding samtools import, for one).
public enum OpenFiles {
    /// The read offset of `path` in the first of `pids` that has it open, or nil when none has.
    public static func readPosition(of path: String, in pids: [Int32]) -> Int64? {
        let wanted = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for pid in pids {
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 8)
            let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard got > 0 else { continue }
            for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
                let open = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                    String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                }
                if open == wanted || URL(fileURLWithPath: open).resolvingSymlinksInPath().path == wanted { return info.pfi.fi_offset }
            }
        }
        return nil
    }
}
