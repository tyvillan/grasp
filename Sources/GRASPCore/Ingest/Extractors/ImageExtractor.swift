import Foundation
#if canImport(Vision)
import ImageIO
import CoreGraphics
#endif

/// On-device OCR for PNG/JPEG images, via Vision (see `TextRecognition`). A
/// photo/diagram with no legible text returns an empty string, not nil,
/// matching `PDFExtractor`'s convention for a page with nothing to read:
/// there's nothing wrong with the file, it just has nothing OCR-able on
/// it. `nil` is reserved for the file itself failing to load at all.
public enum ImageExtractor {
    public static func extractText(from url: URL) -> String? {
        #if os(Windows)
        // A file that isn't a PNG or JPEG is nil before anything else, as
        // the Vision path below rejects it before checking whether OCR is on.
        guard let head = try? FileHandle(forReadingFrom: url).read(upToCount: 8),
              hasImageSignature(head) else { return nil }
        // Windows' own OCR engine (see WindowsOCR); skipped under tests like Vision below.
        guard ProcessInfo.processInfo.environment["GRASP_SKIP_OCR"] != "1" else { return "" }
        return WindowsOCR.extractText(from: url)
        #elseif !canImport(Vision)
        return nil
        #else
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }

        // Checked only after confirming the file is a real, loadable image,
        // so "not a valid image" still correctly returns nil in tests.
        guard TextRecognition.isEnabled else { return "" }
        return TextRecognition.recognizeText(in: cgImage)
        #endif
    }

    /// Whether `head`, a file's first bytes, starts the way a PNG or JPEG
    /// does: the only image types the importer sends here.
    static func hasImageSignature(_ head: Data) -> Bool {
        let bytes = [UInt8](head)
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true }
        return bytes.starts(with: [0xFF, 0xD8, 0xFF])
    }
}
