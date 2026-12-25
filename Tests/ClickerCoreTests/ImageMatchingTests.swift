import CoreGraphics
import XCTest
@testable import ClickerCore

final class ImageMatchingTests: XCTestCase {
    private let width = 200
    private let height = 140

    private func raster(placing origins: [CGPoint], scale: Int = 1) throws -> ImageRaster {
        let scaledWidth = width * scale, scaledHeight = height * scale
        var bytes = [UInt8](repeating: 242, count: scaledWidth * scaledHeight * 4)
        for origin in origins {
            for y in 0..<(22 * scale) {
                for x in 0..<(30 * scale) {
                    let pixel = ((Int(origin.y) * scale + y) * scaledWidth + Int(origin.x) * scale + x) * 4
                    let badge = y / scale < 5 ? (27, 74, 191) : (4, 136, 107)
                    let detail = (x / scale >= 9 && x / scale <= 20 && y / scale >= 9 && y / scale <= 14) ? (247, 197, 51) : badge
                    bytes[pixel] = UInt8(detail.0)
                    bytes[pixel + 1] = UInt8(detail.1)
                    bytes[pixel + 2] = UInt8(detail.2)
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: scaledWidth, height: scaledHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: scaledWidth * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try ImageRaster(image: image, logicalSize: CGSize(width: width, height: height))
    }

    private func sample() throws -> ImageClick {
        try raster(placing: [CGPoint(x: 14, y: 18)], scale: 2)
            .sample(in: CGRect(x: 14, y: 18, width: 30, height: 22))
    }

    func testMovesToTheMatchingLocationInWindowPoints() throws {
        let matcher = try ImageMatcher(sample())
        let moved = try raster(placing: [CGPoint(x: 122, y: 92)])
        XCTAssertEqual(try matcher.find(in: moved), .found(CGRect(x: 122, y: 92, width: 30, height: 22)))
        XCTAssertEqual(try matcher.find(in: raster(placing: [])), .missing)
    }

    func testTwoIdenticalTargetsRequireSearchArea() throws {
        var image = try sample()
        let frame = try raster(placing: [CGPoint(x: 14, y: 18), CGPoint(x: 133, y: 92)])
        XCTAssertEqual(try ImageMatcher(image).find(in: frame), .ambiguous)
        image.searchArea = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        XCTAssertEqual(try ImageMatcher(image).find(in: frame), .found(CGRect(x: 133, y: 92, width: 30, height: 22)))
    }

    func testImageStepsRoundTripAndCopyWithSettings() throws {
        var plan = ClickPlan()
        plan.windowCoordinates = true
        var image = try sample()
        image.similarity = 0.85
        image.timeout = 1.5
        image.onTimeout = .skip
        let step = ClickPoint(imageClick: image)
        plan.points = [ClickPoint(), step]
        XCTAssertEqual(plan.version, 4)
        XCTAssertNotNil(plan.duplicateSteps([step.id], placement: .belowEach))
        XCTAssertEqual(plan.points[2].imageClick, image)
        let decoded = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(plan, decoded)
        XCTAssertNoThrow(try decoded.validateForRun())
        plan.windowCoordinates = false
        XCTAssertThrowsError(try plan.validate())
        plan.points.removeAll { $0.imageClick != nil }
        XCTAssertEqual(plan.version, 1)
    }

    func testRejectsFlatSamplesAndInvalidSettings() throws {
        let empty = try raster(placing: [])
        XCTAssertThrowsError(try ImageMatcher(empty.sample(in: CGRect(x: 10, y: 10, width: 30, height: 22))))
        var image = try sample()
        image.similarity = 0.84
        XCTAssertThrowsError(try image.validate())
        image.similarity = 0.94
        image.searchArea = CGRect(x: 0.8, y: 0, width: 0.5, height: 0.5)
        XCTAssertThrowsError(try image.validate())
    }
}
