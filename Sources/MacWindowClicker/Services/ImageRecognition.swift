import ClickerCore
import Foundation

struct CaptureSizeChanged: LocalizedError {
    var errorDescription: String? { "截取期间目标窗口尺寸变化，请重新找图。" }
}

enum ImageRecognition {
    static func match(_ matcher: ImageMatcher, in preview: WindowPreview) async throws -> ImageMatch {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let raster = try ImageRaster(image: preview.image, logicalSize: preview.logicalSize)
            return try matcher.find(in: raster)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func capture(_ target: WindowTarget, requestPermission: Bool = false) async throws -> WindowPreview {
        let preview = try await PreviewCapture.capture(target, requestPermission: requestPermission)
        let current = try WindowCatalog.resolve(target)
        // The screenshot and current window geometry must agree before pixels can be used as points.
        guard abs(preview.logicalSize.width - current.frame.width) < 1,
              abs(preview.logicalSize.height - current.frame.height) < 1 else {
            throw CaptureSizeChanged()
        }
        return preview
    }
}
