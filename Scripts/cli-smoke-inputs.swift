// Draws the files that Scripts/cli-smoke.py feeds to the command-line tool: made-up text and noise.
// Usage: swift Scripts/cli-smoke-inputs.swift <folder>
import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
func url(_ name: String) -> URL { folder.appending(path: name) }

func context(_ width: Int, _ height: Int) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}

/// A picture with detail everywhere, so that encoding it takes time.
func photo(_ width: Int, _ height: Int) -> CGImage {
    let canvas = context(width, height)
    let bytes = canvas.data!.bindMemory(to: UInt8.self, capacity: canvas.bytesPerRow * height)
    var state: UInt32 = 1
    for index in 0..<(canvas.bytesPerRow * height) {
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[index] = UInt8(truncatingIfNeeded: (index / 97) & 0xC0) | UInt8(state >> 26)
    }
    return canvas.makeImage()!
}

func write(_ image: CGImage, _ name: String, _ type: UTType) {
    let destination = CGImageDestinationCreateWithURL(url(name) as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("no \(name)") }
}

func pdf(_ name: String, pages: [String]) {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let canvas = CGContext(url(name) as CFURL, mediaBox: &box, nil)!
    for text in pages {
        canvas.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        (text as NSString).draw(at: NSPoint(x: 60, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        canvas.endPDFPage()
    }
    canvas.closePDF()
}

func wav(_ name: String, seconds: Int) {
    let rate = 44_100
    var data = Data()
    func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func put(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let size = UInt32(seconds * rate * 4)
    data.append(Data("RIFF".utf8))
    put(36 + size)
    data.append(Data("WAVEfmt ".utf8))
    put(UInt32(16))
    put(UInt16(1))
    put(UInt16(2))
    put(UInt32(rate))
    put(UInt32(rate * 4))
    put(UInt16(4))
    put(UInt16(16))
    data.append(Data("data".utf8))
    put(size)
    let second = (0..<rate).flatMap { frame -> [UInt8] in
        let value = Int16(12_000 * sin(Double(frame) * 2 * .pi * 440 / Double(rate)))
        let bytes = withUnsafeBytes(of: value.littleEndian) { Array($0) }
        return bytes + bytes
    }
    for _ in 0..<seconds { data.append(contentsOf: second) }
    try! data.write(to: url(name))
}

func text(_ name: String, _ words: String) {
    let canvas = context(1_200, 300)
    canvas.setFillColor(.white)
    canvas.fill(CGRect(x: 0, y: 0, width: 1_200, height: 300))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
    (words as NSString).draw(
        at: NSPoint(x: 60, y: 110),
        withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
    write(canvas.makeImage()!, name, .png)
}

func code(_ name: String, _ payload: String) {
    let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(payload.utf8)])!
    let image = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    write(CIContext().createCGImage(image, from: image.extent)!, name, .png)
}

write(photo(4_032, 3_024), "IMG_0042.HEIC", .heic)
write(photo(9_000, 7_000), "huge.png", .png)
write(photo(64, 48), "small.png", .png)
pdf("report.pdf", pages: ["The first page", "The second page", "The third page"])
pdf("extra.pdf", pages: ["One more page"])
wav("song.wav", seconds: 5)
wav("long.wav", seconds: 1_200)
text("sign.png", "Fresh bread today")
code("code.png", "https://zivlet.example/hello")
