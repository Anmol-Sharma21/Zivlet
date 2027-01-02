import Darwin
import Foundation

/// The libarchive that comes with macOS, a build and a version that are not ours, loaded by name so that its functions
/// do not mix with the vendored ones. The password goes to it in memory, never in a command's arguments.
public enum SystemLibarchive {
    public struct Failed: Error { public let message: String }

    private typealias New = @convention(c) () -> OpaquePointer?
    private typealias Unary = @convention(c) (OpaquePointer?) -> Int32
    private typealias Open = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, Int) -> Int32
    private typealias Passphrase = @convention(c) (OpaquePointer?, UnsafePointer<CChar>) -> Int32
    private typealias Next = @convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    private typealias Name = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    private typealias Read = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int) -> Int

    /// Each entry's name and data.
    public static func read(_ url: URL, password: String? = nil) throws -> [String: Data] {
        guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW | RTLD_LOCAL | RTLD_FIRST) else {
            throw Failed(message: "no system libarchive")
        }
        defer { dlclose(library) }
        func function<Value>(_ name: String, _ type: Value.Type) throws -> Value {
            guard let symbol = dlsym(library, name) else { throw Failed(message: "no \(name)") }
            return unsafeBitCast(symbol, to: type)
        }
        let locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)
        let previous = uselocale(locale)
        defer {
            uselocale(previous)
            freelocale(locale)
        }
        let archive = try function("archive_read_new", New.self)()
        defer { _ = (try? function("archive_read_free", Unary.self))?(archive) }
        let message = try function("archive_error_string", Name.self)
        func check(_ status: Int32) throws {
            guard status == 0 else {
                throw Failed(message: message(archive).map { String(cString: $0) } ?? "\(status)")
            }
        }
        try check(function("archive_read_support_format_zip", Unary.self)(archive))
        if let password { try check(function("archive_read_add_passphrase", Passphrase.self)(archive, password)) }
        try check(function("archive_read_open_filename", Open.self)(archive, url.path, 65_536))
        let (next, name) = (
            try function("archive_read_next_header", Next.self), try function("archive_entry_pathname", Name.self)
        )
        let readData = try function("archive_read_data", Read.self)
        var entries: [String: Data] = [:]
        var entry: OpaquePointer?
        while true {
            let status = next(archive, &entry)
            if status == 1 { return entries }
            try check(status)
            var (data, buffer) = (Data(), [UInt8](repeating: 0, count: 65_536))
            while true {
                let count = readData(archive, &buffer, buffer.count)
                guard count >= 0 else {
                    try check(Int32(count))
                    break
                }
                if count == 0 { break }
                data.append(contentsOf: buffer[..<count])
            }
            entries[name(entry).map { String(cString: $0) } ?? ""] = data
        }
    }
}
