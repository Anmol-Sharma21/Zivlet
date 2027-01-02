import Foundation

/// A stream read from its start to its end. A copy of a cursor reads on by itself.
protocol PackageStream {
    /// The whole stream's size.
    var length: Int { get }
    /// Fills `buffer` with the next bytes and returns how many there were; zero at the stream's end, or after a
    /// read that failed.
    mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int
    /// Reads on from `offset`, which is at most `length`.
    mutating func move(to offset: Int)
}

/// The bytes of one stream of a container, in order. It holds the places of the stream's sectors, not their
/// bytes. `CFBReader` makes it after checking that every sector lies in the file and that they hold `length` bytes.
struct CFBStreamCursor: PackageStream {
    let length: Int
    private let file: FileBytes
    /// Where each sector, or mini sector, starts in the file.
    private let places: [Int]
    private let placeBytes: Int
    private var position = 0

    init(file: FileBytes, places: [Int], placeBytes: Int, length: Int) {
        (self.file, self.places, self.placeBytes, self.length) = (file, places, placeBytes, length)
    }

    /// The next bytes' range in the file, at most `limit` of them; sectors that lie side by side come as one. Nil at
    /// the stream's end.
    mutating func nextRange(limit: Int) -> Range<Int>? {
        let most = min(limit, length - position)
        guard most > 0 else { return nil }
        var place = position / placeBytes
        let within = position % placeBytes
        let start = places[place] + within
        var count = placeBytes - within
        while count < most, places[place + 1] == places[place] + placeBytes {
            place += 1
            count += placeBytes
        }
        count = min(count, most)
        position += count
        return start..<(start + count)
    }

    mutating func move(to offset: Int) { position = min(max(0, offset), length) }

    mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int {
        var done = 0
        while let range = nextRange(limit: buffer.count - done) {
            let target = UnsafeMutableRawBufferPointer(rebasing: buffer[done...])
            guard
                file.read(at: range.lowerBound, into: UnsafeMutableRawBufferPointer(rebasing: target[0..<range.count]))
            else {
                position = length
                return done
            }
            done += range.count
        }
        return done
    }
}
