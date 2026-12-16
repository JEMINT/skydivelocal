import Foundation
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A screenshot, already shrunk and compressed for the model.
public struct CapturedImage: Sendable {
    public var jpeg: Data
    public var pixelSize: CGSize      // size of the image the model sees
    public var pointSize: CGSize      // size of the display in screen points
    public var hash: UInt64           // tiny perceptual hash, for change detection

    /// Converts a point the model picked in image pixels into screen points.
    public func toScreenPoints(_ p: CGPoint) -> CGPoint {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return p }
        return CGPoint(x: p.x * pointSize.width / pixelSize.width,
                       y: p.y * pointSize.height / pixelSize.height)
    }
}

public enum ScreenCaptureError: Error, CustomStringConvertible {
    case noDisplay
    case encodeFailed
    public var description: String {
        switch self {
        case .noDisplay: return "no display found to capture"
        case .encodeFailed: return "could not encode screenshot"
        }
    }
}

/// Screenshots through ScreenCaptureKit. Used only for the vision fallback: canvas apps,
/// or when the model asks to look.
public enum ScreenCapture {
    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    public static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    public static func capture(maxWidth: Int = 1280, quality: Double = 0.7) async throws -> CapturedImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplay
        }
        let pointW = display.width, pointH = display.height
        let scale = min(1.0, Double(maxWidth) / Double(pointW))
        let config = SCStreamConfiguration()
        config.width = max(1, Int(Double(pointW) * scale))
        config.height = max(1, Int(Double(pointH) * scale))
        config.showsCursor = true

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let jpeg = encodeJPEG(image, quality: quality) else { throw ScreenCaptureError.encodeFailed }
        return CapturedImage(jpeg: jpeg,
                             pixelSize: CGSize(width: image.width, height: image.height),
                             pointSize: CGSize(width: pointW, height: pointH),
                             hash: ImageHash.averageHash(image))
    }

    static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// 8×8 average hash. Two screens whose hashes differ in only a few bits look the same,
/// so SkydiveLocal can skip sending an unchanged screenshot again.
public enum ImageHash {
    public static func averageHash(_ image: CGImage) -> UInt64 {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side)
        let ok: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return 0 }
        let mean = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        var hash: UInt64 = 0
        for (i, p) in pixels.enumerated() where Int(p) > mean { hash |= (1 << UInt64(i)) }
        return hash
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// True if the screen changed enough to be worth sending again.
    public static func changed(_ a: UInt64, _ b: UInt64, threshold: Int = 4) -> Bool {
        distance(a, b) > threshold
    }
}
