import Darwin
import ZivletCore

/// Every libarchive call of one archive runs inside `run`, on the calling thread, with a UTF-8 thread locale:
/// names come out as UTF-8 whatever the process's own locale is. Nothing in `body` may hop to another thread.
enum LibArchiveSession {
    static func run<Value>(_ body: () throws(JobError) -> Value) throws(JobError) -> Value {
        guard let utf8 = newlocale(LC_CTYPE_MASK, "UTF-8", nil) else { throw .internalInvariant("No UTF-8 locale.") }
        let previous = uselocale(utf8)
        defer {
            uselocale(previous)
            freelocale(utf8)
        }
        return try body()
    }
}
