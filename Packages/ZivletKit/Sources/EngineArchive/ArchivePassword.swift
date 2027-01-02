import Darwin
import ZivletCore

/// Lends a password to libarchive, which takes a C string and keeps a copy that it clears when it is freed. The copy
/// made here is overwritten before this returns.
enum ArchivePassword {
    static func lend<Value>(_ secret: JobSecret, to body: (UnsafePointer<CChar>) -> Value) throws(JobError) -> Value {
        let result = secret.withBytes { bytes -> Value? in
            guard !bytes.isEmpty, !bytes.contains(0) else { return nil }
            let text = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count + 1, alignment: 1)
            defer {
                if let base = text.baseAddress { _ = memset_s(base, text.count, 0, text.count) }
                text.deallocate()
            }
            text.copyBytes(from: bytes)
            text[bytes.count] = 0
            return text.withMemoryRebound(to: CChar.self) { $0.baseAddress.map { body(UnsafePointer($0)) } }
        }
        guard let result else { throw .unsupportedInput(.badPassword) }
        return result
    }
}
