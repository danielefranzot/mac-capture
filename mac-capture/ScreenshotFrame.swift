import CoreGraphics
import CoreImage
import CoreMedia
import Dispatch
import Foundation
import ScreenCaptureKit

private enum ScreenshotError: LocalizedError {
    case noFrame

    var errorDescription: String? { "Lo schermo non ha restituito un’immagine. Riprova dopo aver selezionato una sorgente visibile." }
}

@MainActor
func captureScreenshot(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
    if CGPreflightScreenCaptureAccess() {
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    // A stream can also use access granted by the picker for a single session.
    let (frames, continuation) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { continuation.finish() }

    let output = ScreenshotFrameOutput(continuation: continuation)
    let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "mac-capture.screenshot"))
    try await stream.startCapture()

    let image = await withTaskGroup(of: CGImage?.self) { group in
        group.addTask {
            for await frame in frames { return frame }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        let result = await group.next()
        group.cancelAll()
        return result ?? nil
    }
    try? await stream.stopCapture()
    guard let image else { throw ScreenshotError.noFrame }
    return image
}

private nonisolated final class ScreenshotFrameOutput: NSObject, SCStreamOutput {
    private let continuation: AsyncStream<CGImage>.Continuation
    private let context = CIContext()
    private var deliveredFrame = false

    init(continuation: AsyncStream<CGImage>.Continuation) {
        self.continuation = continuation
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !deliveredFrame, type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete || status == .started,
              let buffer = sampleBuffer.imageBuffer else { return }
        let frame = CIImage(cvPixelBuffer: buffer)
        guard let image = context.createCGImage(frame, from: frame.extent) else { return }
        deliveredFrame = true
        continuation.yield(image)
        continuation.finish()
    }
}
