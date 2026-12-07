import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct AppIconBuilder {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw CocoaError(.fileWriteInvalidFileName) }
        let original = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 1024, image.height == 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                let destination = output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
                let pixels = size * scale
                if pixels == image.width {
                    try original.write(to: destination, options: .atomic)
                    continue
                }
                let options: [String: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                    kCGImageSourceThumbnailMaxPixelSize as String: pixels
                ]
                guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                      let png = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(png, thumbnail, nil)
                guard CGImageDestinationFinalize(png) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}
