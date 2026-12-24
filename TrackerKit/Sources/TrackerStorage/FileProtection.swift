import Foundation

/// Owner-only permissions for the database, its WAL files and the backups.
enum FileProtection {
    static let directoryMode: Int = 0o700
    static let fileMode: Int = 0o600

    /// Creates `directory` (and missing parents) with mode 0700.
    /// With `enforceIfExists`, an existing directory is also set to 0700.
    static func prepareDirectory(_ directory: URL, enforceIfExists: Bool) throws {
        let path = directory.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw TrackerDatabaseError.fileSystem("not a directory: \(directory.lastPathComponent)")
            }
            if enforceIfExists {
                try setMode(directoryMode, atPath: path)
            }
            return
        }
        do {
            try FileManager.default.createDirectory(
                atPath: path,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: directoryMode]
            )
        } catch {
            throw TrackerDatabaseError.fileSystem("create directory", underlying: error)
        }
        // Explicit chmod in case the umask or an intermediate step left wider permissions.
        try setMode(directoryMode, atPath: path)
    }

    /// Creates an empty file with mode 0600 unless it exists, so SQLite never creates it world-readable.
    static func createPrivateFileIfMissing(atPath path: String) throws {
        let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(fileMode))
        if descriptor >= 0 {
            close(descriptor)
        } else if errno != EEXIST {
            throw TrackerDatabaseError.fileSystem("create database file", code: errno)
        }
    }

    /// Sets 0600 on the database file and on its `-wal` / `-shm` companions, if they exist.
    static func protectDatabaseFiles(atPath path: String) throws {
        for suffix in ["", "-wal", "-shm"] {
            let filePath = path + suffix
            if FileManager.default.fileExists(atPath: filePath) {
                try setMode(fileMode, atPath: filePath)
            }
        }
    }

    static func setMode(_ mode: Int, atPath path: String) throws {
        guard chmod(path, mode_t(mode)) == 0 else {
            throw TrackerDatabaseError.fileSystem("chmod", code: errno)
        }
    }

    /// Removes a file and its SQLite companions; missing files are ignored.
    static func removeDatabaseFiles(atPath path: String) {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            unlink(path + suffix)
        }
    }
}
