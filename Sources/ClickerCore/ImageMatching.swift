import CoreGraphics
import Foundation

public enum ImageClickTimeout: String, Codable, CaseIterable, Sendable {
    case stop, skip

    public var title: String { self == .stop ? "停止任务" : "跳过此步骤" }
}

public struct ImageClick: Codable, Equatable, Sendable {
    public static let sampleDimensions = 12...160
    public static let similarityRange = 0.85...0.99
    public static let timeoutRange = 0.0...60.0
    public static let planByteLimit = 1_000_000
    public static let workspaceByteLimit = 10_000_000

    public let pixels: Data
    public let width: Int
    public let height: Int
    // A rectangle in fractions of the target window; nil searches the entire window.
    public var searchArea: CGRect?
    public var similarity: Double = 0.94
    public var timeout: Double = 5
    public var onTimeout: ImageClickTimeout = .stop

    public init(pixels: Data, width: Int, height: Int, searchArea: CGRect? = nil) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.searchArea = searchArea
    }

    public func validate() throws {
        guard Self.sampleDimensions.contains(width), Self.sampleDimensions.contains(height),
              pixels.count == width * height * 4 else {
            throw PlanError.message("样图无效。请框选宽高均为 12～160 点的图案。")
        }
        if let area = searchArea {
            guard area.width > 0, area.height > 0, area.minX >= 0, area.minY >= 0,
                  area.maxX <= 1, area.maxY <= 1 else {
                throw PlanError.message("找图范围无效，请在窗口内重新框选。")
            }
        }
        guard Self.similarityRange.contains(similarity), Self.timeoutRange.contains(timeout) else {
            let minimum = Self.similarityRange.lowerBound.formatted(.percent)
            let maximum = Self.similarityRange.upperBound.formatted(.percent)
            throw PlanError.message("相似度应为 \(minimum)～\(maximum)，找图等待应为 0～60 秒。")
        }
    }
}

public enum ImageMatch: Equatable, Sendable {
    case found(CGRect)
    case missing
    case ambiguous
}

public struct ImageRaster: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: Data

    public init(image: CGImage, logicalSize: CGSize) throws {
        guard logicalSize.width.isFinite, logicalSize.height.isFinite,
              (1...8000).contains(logicalSize.width), (1...8000).contains(logicalSize.height) else {
            throw PlanError.message("截图尺寸超出找图范围。")
        }
        width = Int(logicalSize.width.rounded())
        height = Int(logicalSize.height.rounded())
        let w = width, h = height
        guard w * h <= 8_000_000 else { throw PlanError.message("窗口太大，无法进行找图。") }
        var data = Data(count: w * h * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let drawn = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: bitmapInfo) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw PlanError.message("无法读取截图像素。") }
        pixels = data
    }

    public func sample(in bounds: CGRect) throws -> ImageClick {
        let area = bounds.standardized.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard !area.isEmpty, ImageClick.sampleDimensions.contains(Int(area.width)),
              ImageClick.sampleDimensions.contains(Int(area.height)) else {
            throw PlanError.message("请框选宽高均为 12～160 点的图案，尽量只包含按钮或图标。")
        }
        let w = Int(area.width), h = Int(area.height)
        let x = Int(area.minX), y = Int(area.minY)
        var data = Data()
        for row in y..<(y + h) {
            let start = (row * width + x) * 4
            data.append(pixels[start..<(start + w * 4)])
        }
        return ImageClick(pixels: data, width: w, height: h)
    }
}

public struct ImageMatcher: Sendable {
    private struct Sample: Sendable {
        let offset: Int
        let red: Int
        let green: Int
        let blue: Int

        @inline(__always) func difference(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Int {
            abs(Int(bytes[index]) - red) + abs(Int(bytes[index + 1]) - green) + abs(Int(bytes[index + 2]) - blue)
        }
    }

    private let anchorIndices: [Int]
    private let config: ImageClick

    public init(_ config: ImageClick) throws {
        try config.validate()
        self.config = config
        // Use a spread of sample points, using more detail in the verification pass.
        let xs = Set((0..<7).map { $0 * (config.width - 1) / 6 }).sorted()
        let ys = Set((0..<7).map { $0 * (config.height - 1) / 6 }).sorted()
        let pixels = config.pixels
        let anchors = ys.flatMap { y in xs.map { x in (y * config.width + x) * 4 } }
        let hasContrast = (0..<3).contains { channel in
            let values = anchors.map { Int(pixels[$0 + channel]) }
            return (values.max() ?? 0) - (values.min() ?? 0) >= 25
        }
        guard hasContrast else {
            throw PlanError.message("样图特征太少，请框入图标、文字或按钮边框。")
        }
        anchorIndices = anchors
    }

    public func find(in image: ImageRaster) throws -> ImageMatch {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let area = config.searchArea.map {
            CGRect(x: $0.minX * full.width, y: $0.minY * full.height,
                   width: $0.width * full.width, height: $0.height * full.height).integral.intersection(full)
        } ?? full
        let firstX = Int(area.minX), firstY = Int(area.minY)
        let lastX = Int(area.maxX) - config.width, lastY = Int(area.maxY) - config.height
        guard firstX <= lastX, firstY <= lastY else { return .missing }

        let pixels = config.pixels
        let rowBytes = image.width * 4
        func sample(at index: Int) -> Sample {
            let x = (index / 4) % config.width, y = (index / 4) / config.width
            return Sample(offset: y * rowBytes + x * 4,
                          red: Int(pixels[index]), green: Int(pixels[index + 1]), blue: Int(pixels[index + 2]))
        }
        let anchors = anchorIndices.map(sample).sorted {
            let rgbA = max($0.red, $0.green, $0.blue) - min($0.red, $0.green, $0.blue)
            let rgbB = max($1.red, $1.green, $1.blue) - min($1.red, $1.green, $1.blue)
            return rgbA > rgbB
        }
        let stride = max(1, min(config.width, config.height) / 20)
        let details = Swift.stride(from: 0, to: config.height, by: stride).flatMap { y in
            Swift.stride(from: 0, to: config.width, by: stride).map { x in sample(at: (y * config.width + x) * 4) }
        }
        let detailLimit = Int((1 - config.similarity) * Double(details.count * 765))
        let anchorLimit = Int(min(0.22, (1 - config.similarity) * 2.5) * Double(anchors.count * 765))
        let nearTie = Int(0.025 * Double(details.count * 765))
        // A cap bounds the work and memory spent on a repetitive or low-detail image.
        var matches: [(x: Int, y: Int, error: Int)] = []
        var best: (x: Int, y: Int, error: Int)?
        return try image.pixels.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            let bytes = buffer.bindMemory(to: UInt8.self)
            for y in firstY...lastY {
                if y.isMultiple(of: 8) { try Task.checkCancellation() }
                for x in firstX...lastX {
                    let position = y * rowBytes + x * 4
                    var error = 0
                    for anchor in anchors {
                        error += anchor.difference(bytes, at: position + anchor.offset)
                        if error > anchorLimit { break }
                    }
                    guard error <= anchorLimit else { continue }
                    error = 0
                    let limit = min(detailLimit, (best?.error ?? detailLimit) + nearTie)
                    for detail in details {
                        error += detail.difference(bytes, at: position + detail.offset)
                        if error > limit { break }
                    }
                    guard error <= limit else { continue }
                    if matches.count >= 25_000 { return .ambiguous }
                    let match = (x: x, y: y, error: error)
                    matches.append(match)
                    if error < (best?.error ?? Int.max) { best = match }
                }
            }
            guard let best else { return .missing }
            if matches.contains(where: {
                $0.error <= best.error + nearTie &&
                    (abs($0.x - best.x) >= max(4, config.width / 2) || abs($0.y - best.y) >= max(4, config.height / 2))
            }) { return .ambiguous }
            return .found(CGRect(x: best.x, y: best.y, width: config.width, height: config.height))
        }
    }
}
