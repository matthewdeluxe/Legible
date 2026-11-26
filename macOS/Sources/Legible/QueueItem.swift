import AppKit
import LegibleCore
import PDFKit

enum ItemState { case waiting, working, done, failed, cancelled }

/// One PDF in the queue and its status, shown as a row in the queue list.
@MainActor
final class QueueItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    var name: String { url.lastPathComponent }
    var folder: URL { url.deletingLastPathComponent() }

    @Published private(set) var pageCount: Int?
    @Published private(set) var thumbnail: NSImage?
    @Published private(set) var state = ItemState.waiting
    @Published private(set) var statusText = "Waiting"
    @Published private(set) var progress = 0.0
    @Published private(set) var indeterminate = false
    @Published private(set) var outputURL: URL?
    private var pagesDone = 0

    init(url: URL) { self.url = url }

    var isPending: Bool { state != .done }
    var isWorking: Bool { state == .working }
    var isDone: Bool { state == .done }
    /// Share of this file's OCR that is finished, 0 to 1.
    var fraction: Double { state == .done ? 1 : progress }

    var details: String {
        let place = (folder.path as NSString).abbreviatingWithTildeInPath
        guard let n = pageCount else { return place }
        return "\(n) page\(n == 1 ? "" : "s") · \(place)"
    }

    /// Reads the page count and renders a first-page thumbnail off the main thread.
    func loadInfo() {
        let url = self.url
        Task.detached(priority: .utility) {
            let doc = PDFDocument(url: url)
            let count = doc.flatMap { $0.isLocked ? nil : $0.pageCount }
            let image = doc.flatMap { $0.isLocked ? nil : $0.page(at: 0)?.thumbnail(of: CGSize(width: 96, height: 120), for: .cropBox) }
            await MainActor.run {
                if self.pageCount == nil { self.pageCount = count }
                self.thumbnail = image
            }
        }
    }

    func start() { set(.working, "Starting…", 0, indeterminate: true) }

    func report(_ p: OcrProgress) {
        guard state == .working else { return } // a late report after the file finished
        pageCount = p.pageCount
        pagesDone = max(pagesDone, p.pagesDone)
        if p.pagesToOcr == 0 { set(.working, "No pages need OCR", 0, indeterminate: true) }
        else if pagesDone >= p.pagesToOcr { set(.working, "Saving…", 1, indeterminate: false) }
        else { set(.working, "Page \(pagesDone + 1) of \(p.pagesToOcr)", Double(pagesDone) / Double(p.pagesToOcr), indeterminate: false) }
    }

    func complete(output: URL, result: OcrResult) {
        outputURL = output
        pageCount = result.pageCount
        let n = result.ocrPages
        set(.done, n == 0 ? "Done · no pages needed OCR" : "Done · \(n) page\(n == 1 ? "" : "s") OCR'd", 1, indeterminate: false)
    }

    func fail(_ message: String) { set(.failed, message, 0, indeterminate: false) }
    func cancel() { set(.cancelled, "Cancelled", 0, indeterminate: false) }
    func reset() { if state != .done { set(.waiting, "Waiting", 0, indeterminate: false) } }

    private func set(_ state: ItemState, _ text: String, _ progress: Double, indeterminate: Bool) {
        if state == .waiting || (state == .working && self.state != .working) { pagesDone = 0 }
        self.state = state
        statusText = text
        self.progress = progress
        self.indeterminate = indeterminate
    }
}
