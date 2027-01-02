import Foundation

extension StandardTestWriter {
    /// A whole version 3 file as Office 2007 locks one, laid out by hand as `HostileCFB` is: the directory in sector
    /// 0, the mini FAT in 1, the mini stream with `EncryptionInfo` in 2, then the package, then the FAT. It has no
    /// data spaces. `password` is UTF-16 little-endian.
    public func file(package: Data, password: [UInt8]) -> Data {
        typealias Parts = HostileCFB
        let streams = streams(package: package, password: password)
        let (info, body) = (streams.info, [UInt8](streams.package))
        let (firstPackageSector, miniSector, smallestLargeStream) = (3, 64, 4_096)
        precondition(info.count <= Parts.sector && body.count >= smallestLargeStream, "streams of another layout")

        let miniSectors = (info.count + miniSector - 1) / miniSector
        let miniFAT = chain(from: 0, count: miniSectors).flatMap { Parts.bytes($0) }
        let directory = [
            Parts.entry("Root Entry", kind: 5, child: 1, start: 2, size: UInt32(miniSectors * miniSector)),
            Parts.entry("EncryptionInfo", kind: 2, right: 2, start: 0, size: UInt32(info.count)),
            Parts.entry("EncryptedPackage", kind: 2, start: UInt32(firstPackageSector), size: UInt32(body.count)),
            Parts.unused,
        ]
        let packageSectors = (body.count + Parts.sector - 1) / Parts.sector
        let sectors =
            [
                directory.flatMap { $0 }, Parts.padded(miniFAT, Parts.sector, with: 0xFF),
                Parts.padded(info, Parts.sector),
            ]
            + Parts.pieces(Parts.padded(body, packageSectors * Parts.sector))
        let fat =
            [UInt32](repeating: Parts.endOfChain, count: firstPackageSector)
            + chain(from: firstPackageSector, count: packageSectors)
        return Parts.assemble(sectors, fat: fat, header: Parts.Header(directory: 0, miniFAT: 1))
    }

    private func chain(from first: Int, count: Int) -> [UInt32] {
        (1...count).map { $0 == count ? HostileCFB.endOfChain : UInt32(first + $0) }
    }
}
