import Darwin
import Foundation

/// Where photos and files sent from the phone are saved: a folder in `/tmp`, so a restart clears them.
/// `/tmp` is shared by every user, so the folder must be ours alone: it is created 0700, and one that already
/// exists is used only if it is a real directory (not a symlink) owned by this user with no group or other
/// access. Files are created 0600 and never follow or replace an existing path.
public enum RemoteUploads {
    /// `/tmp/dashy-remote-uploads`, or `/tmp/dashy-debug-remote-uploads` for the debug instance.
    public static var directory: URL {
        URL(fileURLWithPath: DashyPaths.isDebugInstance ? "/tmp/dashy-debug-remote-uploads" : "/tmp/dashy-remote-uploads", isDirectory: true)
    }

    /// Creates `dir` (0700) if missing and checks it can be trusted. Throws a `ControlError` the phone shows.
    @discardableResult
    public static func prepare(_ dir: URL = directory) throws -> URL {
        let path = dir.path
        if mkdir(path, 0o700) != 0, errno != EEXIST {
            throw ControlError("Couldn't create the upload folder \(path): \(String(cString: strerror(errno)))")
        }
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw ControlError("Couldn't read the upload folder \(path): \(String(cString: strerror(errno)))")
        }
        guard st.st_mode & S_IFMT == S_IFDIR else {
            throw ControlError("Not saving the upload: \(path) exists and isn't a plain folder. Remove it and try again.")
        }
        guard st.st_uid == getuid() else {
            throw ControlError("Not saving the upload: \(path) belongs to another user. Remove it and try again.")
        }
        guard st.st_mode & 0o077 == 0 else {
            throw ControlError("Not saving the upload: \(path) is open to other users. Remove it (or chmod 700 it) and try again.")
        }
        return dir
    }

    /// Writes a new file readable only by this user. Fails if anything already exists at `url`.
    public static func write(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ControlError("Couldn't save the upload \(url.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    let why = String(cString: strerror(errno))
                    unlink(url.path)
                    throw ControlError("Couldn't save the upload \(url.lastPathComponent): \(why)")
                }
                off += n
            }
        }
    }
}
