import Foundation

/// What to do with pages that already contain text.
public enum TextMode: String, CaseIterable, Sendable {
    /// OCR only pages without text; leave pages with text untouched.
    case skip
    /// Rasterize every page and OCR it. Existing text and vector content become an image.
    case force
    /// Replace an earlier invisible OCR text layer; skip pages with other text.
    case redo
    /// Fail if any page already contains text.
    case strict
}

public struct OcrOptions: Sendable {
    public var mode: TextMode = .skip

    /// Straighten tilted scans. With `.force` the page image is straightened; otherwise the page is
    /// left as scanned and the hidden text follows the tilt of each line.
    public var deskew = true

    /// Detect sideways and upside-down pages and set the page rotation so they display upright.
    public var autoRotate = true

    /// Resolution pages are rendered at for OCR.
    public var dpi = 300

    /// Vision language codes such as "en-US" or "de-DE". Empty means detect the language automatically.
    public var languages: [String] = []

    /// Pages processed in parallel.
    public var jobs = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    public init() {}
}

public struct OcrResult: Sendable {
    public let pageCount: Int
    public let ocrPages: Int
    public let skippedPages: Int
    public let rotatedPages: Int
}

/// Progress through one file. Reported once the pages to OCR are known, then after each page.
/// Pages run in parallel, so reports can arrive slightly out of order.
public struct OcrProgress: Sendable {
    public let pageCount: Int
    public let pagesToOcr: Int
    public let pagesDone: Int
}

public struct OcrError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
