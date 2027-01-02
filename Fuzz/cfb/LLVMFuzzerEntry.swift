// What libFuzzer calls. Outside the package: Scripts/fuzz-cfb.sh compiles it with the reader's sources, in one module,
// using a toolchain that has the libFuzzer runtime (Xcode's has none).

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
    _ = FuzzTarget.run([UInt8](UnsafeBufferPointer(start: bytes, count: count)))
    return 0
}
