import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Adds an invisible, searchable text layer to a PDF.
///
/// Per page: render with Core Graphics, optionally detect the upright orientation, recognize the text
/// with Apple's Vision framework, then draw each recognized word as invisible text over the page.
/// PDFKit writes the result, keeping annotations, links, outlines and document metadata.
/// Outside `.force` the page's own drawing is kept as is, so scan quality is preserved.
public enum PdfOcr {
    /// Number of pages in a PDF, or nil if it can't be read (for example, password-protected).
    public static func pageCount(of url: URL) -> Int? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        return doc.pageCount
    }

    /// Languages Vision can recognize on this Mac, as BCP 47 codes like "en-US".
    public static func supportedLanguages() -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
    }

    public static func process(
        input: URL, output: URL, options: OcrOptions = OcrOptions(),
        log: @escaping @Sendable (String) -> Void = { _ in },
        progress: @escaping @Sendable (OcrProgress) -> Void = { _ in }
    ) async throws -> OcrResult {
        let started = Date()
        guard let doc = PDFDocument(url: input), CGPDFDocument(input as CFURL) != nil else {
            throw OcrError("Cannot open PDF (damaged, or not a PDF).")
        }
        if doc.isLocked { throw OcrError("Cannot open PDF (password-protected). Remove the password first.") }

        // Every page becomes an OCRPage, which draws its text layer when PDFKit writes the file.
        let factory = PageFactory()
        doc.delegate = factory
        let pageCount = doc.pageCount

        var todo: [Int] = []
        var rasterize = Set<Int>()
        var skipped = 0
        let scanDocument = CGPDFDocument(input as CFURL) // opened once, not once per page
        for i in 0..<pageCount {
            let hasText = !(doc.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch options.mode {
            case .strict where hasText:
                throw OcrError("Page \(i + 1) already contains text (strict mode).")
            case .redo where hasText:
                if let page = Renderer.page(in: scanDocument, i), TextScan.hasOnlyInvisibleText(page) {
                    log("Page \(i + 1): replacing an earlier OCR text layer")
                    todo.append(i); rasterize.insert(i)
                } else {
                    skipped += 1
                }
            case .skip where hasText:
                skipped += 1
            case .force:
                todo.append(i); rasterize.insert(i)
            default:
                todo.append(i)
            }
        }
        log("\(pageCount) page(s): \(todo.count) to OCR" + (skipped > 0 ? ", \(skipped) skipped (already have text)" : ""))
        progress(OcrProgress(pageCount: pageCount, pagesToOcr: todo.count, pagesDone: 0))

        // OCR pages in parallel. Each worker opens the PDF once and takes pages from a shared queue, so a
        // long document isn't re-parsed for every page. Results are applied as they arrive instead of
        // being held until the end.
        let queue = PageQueue(todo)
        let rasterizePages = rasterize, pagesToOcr = todo.count // let copies: the worker closures are @Sendable
        let (results, deliver) = AsyncThrowingStream.makeStream(of: (Int, PageResult).self)
        let workers = Task {
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0..<max(1, min(options.jobs, pagesToOcr)) {
                        group.addTask {
                            guard let source = CGPDFDocument(input as CFURL) else { throw OcrError("Couldn't read the PDF.") }
                            if source.isEncrypted && !source.isUnlocked { _ = source.unlockWithPassword("") }
                            while let i = queue.next() {
                                try Task.checkCancellation()
                                do {
                                    let result = try await PageOcr.run(source, index: i, options: options, rasterize: rasterizePages.contains(i))
                                    deliver.yield((i, result))
                                } catch let error as CancellationError { throw error }
                                catch { throw OcrError("Page \(i + 1): \(error.localizedDescription)") }
                            }
                        }
                    }
                    try await group.waitForAll()
                }
                deliver.finish()
            } catch {
                deliver.finish(throwing: error)
            }
        }

        defer { workers.cancel() } // stops the workers if applying a result fails
        var rotated = 0
        var done = 0
        try await withTaskCancellationHandler {
            for try await (i, result) in results {
                guard let page = doc.page(at: i) as? OCRPage else { throw OcrError("Page \(i + 1): the page could not be updated.") }
                if let image = result.image {
                    page.replace(with: image, size: result.pageSize)
                } else if result.turn != 0 {
                    page.rotation = result.rotation
                }
                if result.turn != 0 { rotated += 1 }
                page.setWords(result.words)
                done += 1
                var notes = ""
                if result.turn != 0 { notes += ", rotated \(result.turn)°" }
                if result.straightened != 0 { notes += String(format: ", deskewed %.1f°", result.straightened) }
                log("Page \(i + 1): OCR done (\(done)/\(todo.count)\(notes))")
                progress(OcrProgress(pageCount: pageCount, pagesToOcr: todo.count, pagesDone: done))
            }
        } onCancel: { workers.cancel() }
        guard done == todo.count else { throw OcrError("Some pages were not processed.") }

        try Task.checkCancellation()
        var attributes = doc.documentAttributes ?? [:]
        if attributes[PDFDocumentAttribute.producerAttribute] == nil { attributes[PDFDocumentAttribute.producerAttribute] = "Legible" }
        doc.documentAttributes = attributes
        // PDFKit's file writer can finish the file only when it is released, after this returns, so
        // build the PDF in memory and write it in one step.
        guard let data = autoreleasepool(invoking: { doc.dataRepresentation() }), !data.isEmpty else {
            throw OcrError("Couldn't create the output PDF.")
        }
        try data.write(to: output)
        log(String(format: "Finished in %.1f s", Date().timeIntervalSince(started)))
        withExtendedLifetime(factory) {}
        return OcrResult(pageCount: pageCount, ocrPages: todo.count, skippedPages: skipped, rotatedPages: rotated)
    }
}

// MARK: - Page model

/// One recognized word, positioned in the page's own (unrotated) coordinate space.
struct PlacedWord: @unchecked Sendable {
    let line: CTLine
    let origin: CGPoint
    let angle: CGFloat
    let horizontalScale: CGFloat
}

/// Hands out page indexes to the workers, one at a time.
final class PageQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [Int]
    init(_ pages: [Int]) { self.pages = pages.reversed() }
    func next() -> Int? { lock.lock(); defer { lock.unlock() }; return pages.popLast() }
}

struct PageResult: @unchecked Sendable {
    var words: [PlacedWord]
    /// Clockwise turn applied to make the page upright.
    var turn: Int
    /// Page rotation after the turn.
    var rotation: Int
    /// Degrees the page image was straightened by (rasterized pages only).
    var straightened: Double
    /// Replacement page image for rasterized pages.
    var image: CGImage?
    var pageSize: CGSize
}

/// Makes every page an OCRPage and holds what each one draws. PDFKit creates the pages through an
/// initializer that skips Swift property setup, so OCRPage keeps no stored properties of its own.
final class PageFactory: NSObject, PDFDocumentDelegate {
    struct Layer { var words: [PlacedWord] = []; var image: CGImage? }
    var layers: [ObjectIdentifier: Layer] = [:]

    func classForPage() -> AnyClass { OCRPage.self }
}

/// A PDF page that draws an invisible text layer, and optionally a replacement image, on top of itself.
final class OCRPage: PDFPage {
    private var factory: PageFactory? { document?.delegate as? PageFactory }
    private var layer: PageFactory.Layer? { factory?.layers[ObjectIdentifier(self)] }

    func setWords(_ words: [PlacedWord]) { factory?.layers[ObjectIdentifier(self), default: .init()].words = words }

    func replace(with image: CGImage, size: CGSize) {
        factory?.layers[ObjectIdentifier(self), default: .init()].image = image
        let box = CGRect(origin: .zero, size: size)
        for kind in [PDFDisplayBox.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox] { setBounds(box, for: kind) }
        rotation = 0
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let layer = self.layer
        if let image = layer?.image {
            context.interpolationQuality = .high
            context.draw(image, in: bounds(for: .mediaBox))
        } else {
            super.draw(with: box, to: context)
        }
        guard let words = layer?.words, !words.isEmpty else { return }
        context.saveGState()
        context.setTextDrawingMode(.invisible)
        context.textMatrix = .identity
        for word in words {
            context.saveGState()
            context.translateBy(x: word.origin.x, y: word.origin.y)
            context.rotate(by: word.angle)
            context.scaleBy(x: word.horizontalScale, y: 1)
            context.textPosition = .zero
            CTLineDraw(word.line, context)
            context.restoreGState()
        }
        context.restoreGState()
    }
}

// MARK: - Rendering

enum Renderer {
    /// A page of an already opened document. Callers open the document once, not once per page.
    static func page(in doc: CGPDFDocument?, _ index: Int) -> CGPDFPage? {
        guard let doc else { return nil }
        if doc.isEncrypted && !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        return doc.page(at: index + 1)
    }

    static func normalize(_ degrees: Int) -> Int { ((degrees % 360) + 360) % 360 }

    /// Maps page space to displayed space in points: origin at the visible box's lower-left corner,
    /// with the page's rotation applied.
    static func displayTransform(crop: CGRect, rotation: Int) -> CGAffineTransform {
        let w = crop.width, h = crop.height
        let turn: CGAffineTransform
        switch normalize(rotation) {
        case 90: turn = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 180: turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: turn = .identity
        }
        return CGAffineTransform(translationX: -crop.minX, y: -crop.minY).concatenating(turn)
    }

    static func displaySize(crop: CGRect, rotation: Int) -> CGSize {
        normalize(rotation) % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    /// Renders the page as displayed. Returns the image and its scale in pixels per point.
    static func render(_ page: CGPDFPage, rotation: Int, dpi: Int, gray: Bool) throws -> (CGImage, CGFloat) {
        let crop = page.getBoxRect(.cropBox)
        let size = displaySize(crop: crop, rotation: rotation)
        var scale = CGFloat(dpi) / 72
        let maxPixels: CGFloat = 80_000_000 // very large pages are rendered at a lower resolution
        if size.width * size.height * scale * scale > maxPixels { scale = (maxPixels / (size.width * size.height)).squareRoot() }
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let context = gray
            ? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            : CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw OcrError("Not enough memory to render the page.") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        context.concatenate(displayTransform(crop: crop, rotation: rotation))
        context.clip(to: crop)
        context.interpolationQuality = .high
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw OcrError("Couldn't render the page.") }
        return (image, CGFloat(width) / size.width)
    }

    /// Rotates an image about its centre by `degrees` counter-clockwise, filling the corners with white.
    static func rotate(_ image: CGImage, degrees: Double) -> CGImage? {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: image.bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        context.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        context.rotate(by: degrees * .pi / 180)
        context.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    /// JPEG-encodes a page image so the PDF stores compact JPEG data rather than raw pixels.
    static func jpeg(_ image: CGImage, quality: Double = 0.85) -> CGImage {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return image }
        return jpeg
    }
}

// MARK: - OCR

enum PageOcr {
    /// A quadrilateral in displayed points: bottom-left, bottom-right, top-left.
    struct Quad { var bl, br, tl: CGPoint }

    static func run(_ source: CGPDFDocument, index: Int, options: OcrOptions, rasterize: Bool) async throws -> PageResult {
        guard let page = Renderer.page(in: source, index) else { throw OcrError("Couldn't read the page.") }
        let crop = page.getBoxRect(.cropBox)
        // The rotation the page is rendered and recognized at.
        var rendered = Renderer.normalize(Int(page.rotationAngle))
        var (image, scale) = try Renderer.render(page, rotation: rendered, dpi: options.dpi, gray: !rasterize)
        try Task.checkCancellation()
        var lines = try await recognize(image, scale: scale, languages: options.languages)
        try Task.checkCancellation()

        // Vision reads text in any orientation, so the direction of the lines tells which way is up.
        var turn = 0
        if options.autoRotate, let t = uprightTurn(lines) {
            turn = t
            if rasterize {
                // The page image itself must be upright, so render and recognize it again.
                rendered = Renderer.normalize(rendered + turn)
                (image, scale) = try Renderer.render(page, rotation: rendered, dpi: options.dpi, gray: false)
                try Task.checkCancellation()
                lines = try await recognize(image, scale: scale, languages: options.languages)
                try Task.checkCancellation()
            }
        }
        let rotation = Renderer.normalize(Int(page.rotationAngle) + turn)

        let size = Renderer.displaySize(crop: crop, rotation: rendered)
        var straightened = 0.0
        if rasterize, options.deskew, let skew = skewDegrees(lines.map(\.quad)), abs(skew) >= 0.1,
           let straight = Renderer.rotate(image, degrees: -skew) {
            image = straight
            straightened = skew
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let undo = CGAffineTransform(translationX: -centre.x, y: -centre.y)
                .concatenating(CGAffineTransform(rotationAngle: -skew * .pi / 180))
                .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
            lines = lines.map { line in
                var l = line
                l.words = l.words.map { ($0.0, Quad(bl: $0.1.bl.applying(undo), br: $0.1.br.applying(undo), tl: $0.1.tl.applying(undo))) }
                return l
            }
        }

        // Rasterized pages become the displayed image, so displayed space is page space.
        let toPage = rasterize ? .identity : Renderer.displayTransform(crop: crop, rotation: rendered).inverted()
        let words = lines.flatMap { $0.words }.compactMap { place($0.0, $0.1, toPage) }
        return PageResult(words: words, turn: turn, rotation: rotation, straightened: straightened,
                          image: rasterize ? Renderer.jpeg(image) : nil, pageSize: size)
    }

    struct Line { var quad: Quad; var words: [(String, Quad)]; var letters: Int }

    static func recognize(_ image: CGImage, scale: CGFloat, languages: [String]) async throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if languages.isEmpty { request.automaticallyDetectsLanguage = true } else { request.recognitionLanguages = languages }
        // Vision can't be interrupted from outside, so cancel the request itself; otherwise Cancel
        // waits for a very large page to finish.
        try withTaskCancellationHandler {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } onCancel: { request.cancel() }
        try Task.checkCancellation()

        let w = CGFloat(image.width) / scale, h = CGFloat(image.height) / scale
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * w, y: p.y * h) }
        func quad(_ r: VNRectangleObservation) -> Quad { Quad(bl: point(r.bottomLeft), br: point(r.bottomRight), tl: point(r.topLeft)) }

        var lines: [Line] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let lineQuad = (try? candidate.boundingBox(for: text.startIndex..<text.endIndex)).map(quad)
                ?? Quad(bl: point(observation.bottomLeft), br: point(observation.bottomRight), tl: point(observation.topLeft))

            // Place each word separately so selections line up with the scan.
            var words: [(String, Quad)] = []
            var ranges: [Range<String.Index>] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in ranges.append(range) }
            // Keep punctuation attached: extend each word to the start of the next one.
            for (k, range) in ranges.enumerated() {
                let start = k == 0 ? text.startIndex : range.lowerBound
                let end = k + 1 < ranges.count ? ranges[k + 1].lowerBound : text.endIndex
                let piece = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
                guard !piece.isEmpty, let box = try? candidate.boundingBox(for: start..<end) else { words = []; break }
                words.append((piece, quad(box)))
            }
            if words.isEmpty || words.count != ranges.count { words = [(text, lineQuad)] }
            let letters = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            lines.append(Line(quad: lineQuad, words: words, letters: letters))
        }
        return lines
    }

    /// Clockwise turn (90, 180 or 270) that makes the page upright, or nil if it already is or the
    /// text doesn't agree. Each line votes with its letter count for the direction its baseline runs.
    static func uprightTurn(_ lines: [Line]) -> Int? {
        var votes: [Int: Int] = [:]
        for line in lines {
            let degrees = atan2(line.quad.br.y - line.quad.bl.y, line.quad.br.x - line.quad.bl.x) * 180 / .pi
            // A baseline running up the page (+90°) needs a 90° clockwise turn, and so on.
            votes[Renderer.normalize(Int((degrees / 90).rounded()) * 90), default: 0] += line.letters
        }
        let total = votes.values.reduce(0, +)
        guard let (turn, weight) = votes.max(by: { $0.value < $1.value }), turn != 0,
              weight >= 20, Double(weight) >= Double(total) * 0.6 else { return nil }
        return turn
    }

    /// Median baseline angle of the text lines, in degrees counter-clockwise, or nil with too few lines.
    static func skewDegrees(_ quads: [Quad]) -> Double? {
        let angles = quads.compactMap { q -> Double? in
            let dx = q.br.x - q.bl.x, dy = q.br.y - q.bl.y
            guard dx > 40 else { return nil } // short lines give unreliable angles
            return atan2(dy, dx) * 180 / .pi
        }.filter { abs($0) < 15 }.sorted()
        guard angles.count >= 2 else { return nil }
        return angles[angles.count / 2]
    }

    static let font = CTFontCreateWithName("Helvetica" as CFString, 1, nil)

    /// Fits a word into its quadrilateral: baseline along the bottom edge, height and width matching the box.
    static func place(_ text: String, _ q: Quad, _ toPage: CGAffineTransform) -> PlacedWord? {
        let bl = q.bl.applying(toPage), br = q.br.applying(toPage), tl = q.tl.applying(toPage)
        let dx = br.x - bl.x, dy = br.y - bl.y
        let length = hypot(dx, dy), height = hypot(tl.x - bl.x, tl.y - bl.y)
        guard length > 0.5, height > 0.5 else { return nil }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let size = height / (ascent + descent)
        // No ligatures, so "fi" is stored as two letters and searches find it.
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateCopyWithAttributes(font, size, nil, nil),
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
        ]
        // A trailing space keeps words apart when the text is copied or extracted.
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text + " ", attributes: attributes))
        let width = CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), nil, nil, nil)
        guard width > 0 else { return nil }
        let angle = atan2(dy, dx)
        // Raise the baseline above the box's bottom edge by the font's descent.
        let up = CGPoint(x: (tl.x - bl.x) / height, y: (tl.y - bl.y) / height)
        let origin = CGPoint(x: bl.x + up.x * descent * size, y: bl.y + up.y * descent * size)
        return PlacedWord(line: line, origin: origin, angle: angle, horizontalScale: length / width)
    }
}
