import CoreGraphics
import Foundation
import ImageIO

/// Store a bounded, re-encoded thumbnail, never the original file or its metadata.
public enum InvoiceLogo {
    public static func thumbnail(_ input: Data) throws -> Data {
        guard input.count <= 4 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(input as CFData, nil),
              let kind = CGImageSourceGetType(source) as String?,
              kind == "public.png" || kind == "public.jpeg",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 20_000_000 else { throw BusinessProfileError.logo }
        for size in [192, 128, 80, 48] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceThumbnailMaxPixelSize: size,
                                             kCGImageSourceCreateThumbnailWithTransform: true]
            let output = NSMutableData()
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let writer = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
                throw BusinessProfileError.logo
            }
            CGImageDestinationAddImage(writer, image, nil)
            if CGImageDestinationFinalize(writer), output.length <= 16384 { return output as Data }
        }
        throw BusinessProfileError.logo
    }

    static func image(_ bytes: Data) throws -> CGImage {
        guard bytes.count <= 16384, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...192).contains(width), (1...192).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { throw BusinessProfileError.logo }
        return image
    }
}
