import Darwin
import Foundation

/// Which paths live on file systems that are not local (SMB, AFP, NFS, WebDAV …).
///
/// A file-existence check on a network share whose server is unreachable blocks until the network client
/// gives up, often for seconds. The Git walk therefore skips such paths. The mount list comes from the
/// kernel's cached copy (`MNT_NOWAIT`), so reading it never touches a file system and cannot block.
enum MountTable {
    /// The C `struct statfs` (the name alone also refers to the function `statfs(_:_:)`).
    private typealias FileSystemStats = Darwin.statfs

    /// Mount points of non-local file systems, longest first.
    static func nonLocalMountPoints() -> [String] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var buffer = [FileSystemStats](repeating: FileSystemStats(), count: Int(count) + 4)
        let filled = buffer.withUnsafeMutableBufferPointer { pointer in
            getfsstat(pointer.baseAddress, Int32(pointer.count * MemoryLayout<FileSystemStats>.stride), MNT_NOWAIT)
        }
        guard filled > 0 else { return [] }
        var mountPoints: [String] = []
        for var entry in buffer.prefix(Int(filled)) where entry.f_flags & UInt32(MNT_LOCAL) == 0 {
            let path = withUnsafeBytes(of: &entry.f_mntonname) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if !path.isEmpty, path != "/" { mountPoints.append(path) }
        }
        return mountPoints.sorted { $0.count > $1.count }
    }

    /// True if `path` lies at or below one of `mountPoints` (string comparison only).
    static func isBelow(_ path: String, anyOf mountPoints: [String]) -> Bool {
        mountPoints.contains { mount in
            let prefix = mount.hasSuffix("/") ? mount : mount + "/"
            return path == mount || path.hasPrefix(prefix)
        }
    }

    /// True if `path` is on a network (non-local) file system.
    static func isOnNonLocalVolume(_ path: String) -> Bool {
        isBelow(path, anyOf: nonLocalMountPoints())
    }
}
