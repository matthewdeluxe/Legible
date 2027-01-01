import AppKit
import LegibleCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum OutputChoice: String, CaseIterable, Identifiable {
    case beside, folder, replace
    var id: String { rawValue }
    var title: String {
        switch self {
        case .beside: "Next to the original"
        case .folder: "In a folder"
        case .replace: "Replace the original"
        }
    }
}

extension TextMode: Identifiable {
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .skip: "Skip them"
        case .force: "Force OCR on every page"
        case .redo: "Redo earlier OCR"
        case .strict: "Stop with an error"
        }
    }
    var hint: String {
        switch self {
        case .skip: "Only pages without text are OCR'd. Pages that already have text are left as they are."
        case .force: "Every page is OCR'd and replaced by an image of itself, so existing text and vector graphics become part of the image. Output can be larger."
        case .redo: "Pages whose only text is an earlier invisible OCR layer are OCR'd again. Pages with other text are skipped."
        case .strict: "Stops with an error if any page already has text."
        }
    }
}

struct Notice: Equatable {
    enum Kind { case info, success, warning, error }
    var kind: Kind
    var title: String
    var message: String
    var revealFolder: URL?
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Queue
    @Published var items: [QueueItem] = []
    @Published var selection = Set<QueueItem.ID>()
    @Published var isDropTargeted = false
    @Published var notice: Notice?
    @Published var quickLookURL: URL?

    // Run state
    @Published private(set) var isRunning = false
    @Published private(set) var isCancelling = false
    @Published private(set) var overallProgress = 0.0
    @Published private(set) var runningStatus = ""

    // Panels
    @Published var showInspector = true
    @Published var showPasteSheet = false
    @Published var pasteText = ""
    @Published private(set) var logText = ""

    // Settings, saved between launches. Replace is never restored, so the app always starts non-destructive.
    @Published var output: OutputChoice = .beside { didSet { save() } }
    @Published var outputFolder = "" { didSet { save() } }
    @Published var suffix = "_ocr" { didSet { save() } }
    @Published var keepBackup = true { didSet { save() } }
    @Published var mode: TextMode = .skip { didSet { save() } }
    @Published var autoRotate = true { didSet { save() } }
    @Published var deskew = true { didSet { save() } }
    /// Vision language code, or empty for automatic detection.
    @Published var language = "" { didSet { save() } }

    let languages: [String] = PdfOcr.supportedLanguages()
    private var task: Task<Void, Never>?
    private var logBuffer = ""
    private var logFlushScheduled = false
    private var loading = true
    private let defaults = UserDefaults.standard

    private init() {
        output = defaults.string(forKey: "output") == OutputChoice.folder.rawValue ? .folder : .beside
        outputFolder = defaults.string(forKey: "outputFolder") ?? ""
        suffix = defaults.string(forKey: "suffix") ?? "_ocr"
        keepBackup = defaults.object(forKey: "keepBackup") as? Bool ?? true
        mode = TextMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .skip
        autoRotate = defaults.object(forKey: "autoRotate") as? Bool ?? true
        deskew = defaults.object(forKey: "deskew") as? Bool ?? true
        language = defaults.string(forKey: "language") ?? ""
        if !language.isEmpty && !languages.contains(language) { language = "" }
        showInspector = defaults.object(forKey: "showInspector") as? Bool ?? true
        loading = false
    }

    private func save() {
        guard !loading else { return }
        defaults.set(output == .folder ? "folder" : "beside", forKey: "output")
        defaults.set(outputFolder, forKey: "outputFolder")
        defaults.set(suffix, forKey: "suffix")
        defaults.set(keepBackup, forKey: "keepBackup")
        defaults.set(mode.rawValue, forKey: "mode")
        defaults.set(autoRotate, forKey: "autoRotate")
        defaults.set(deskew, forKey: "deskew")
        defaults.set(language, forKey: "language")
    }

    func saveLayout() { defaults.set(showInspector, forKey: "showInspector") }

    // MARK: Queue

    var pendingCount: Int { items.filter(\.isPending).count }
    var doneCount: Int { items.count - pendingCount }
    var canRun: Bool { !isRunning && pendingCount > 0 }
    var selectedItems: [QueueItem] { items.filter { selection.contains($0.id) } }

    var subtitle: String { items.isEmpty ? "" : plural(items.count, "PDF") }

    var footerText: String {
        if isRunning { return isCancelling ? "Cancelling…" : runningStatus }
        if items.isEmpty { return "Add PDFs to get started." }
        if pendingCount == 0 { return "Everything in the queue is done." }
        return plural(pendingCount, "PDF") + " ready to OCR" + (doneCount > 0 ? " · \(doneCount) done" : "")
    }

    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var found: [URL] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue { found += pdfs(in: url) } else if isPDF(url) { found.append(url.standardizedFileURL) }
        }
        var known = Set(items.map { $0.url.path.lowercased() })
        var added = 0
        for url in found where known.insert(url.path.lowercased()).inserted {
            let item = QueueItem(url: url)
            items.append(item)
            item.loadInfo()
            added += 1
        }
        if added > 0 { notice = nil }
        else if !urls.isEmpty && found.isEmpty {
            notice = Notice(kind: .info, title: "No PDFs found", message: "Only PDF files, and folders that contain them, can be added.")
        }
        return added
    }

    private func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    private func pdfs(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return walker.compactMap { $0 as? URL }
            .filter { isPDF($0) && ((try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) ?? false) }
            .map(\.standardizedFileURL)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func addFiles() {
        guard !isRunning else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.message = "Choose PDFs to make searchable"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func addFolder() {
        guard !isRunning, let folder = chooseFolder(message: "Choose a folder. PDFs in its subfolders are added too.") else { return }
        if add([folder]) == 0 && pdfs(in: folder).isEmpty {
            notice = Notice(kind: .info, title: "No PDFs found", message: "There are no PDFs in \(folder.lastPathComponent) or its subfolders.")
        }
    }

    func chooseFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseOutputFolder() {
        if let folder = chooseFolder(message: "Choose where to save the OCR'd PDFs") { outputFolder = folder.path }
    }

    func addPastedPaths() {
        let paths = pasteText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        let bad = paths.filter { !FileManager.default.fileExists(atPath: $0.path) || !isPDF($0) }
        add(paths.filter { !bad.contains($0) })
        pasteText = ""
        showPasteSheet = false
        if !bad.isEmpty {
            let names = bad.prefix(3).map(\.lastPathComponent).joined(separator: ", ") + (bad.count > 3 ? " and \(bad.count - 3) more" : "")
            notice = Notice(kind: .error, title: "Some paths weren't added", message: "These aren't existing PDF files: \(names)")
        }
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isRunning else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers where provider.canLoadObject(ofClass: URL.self) {
                if let url = try? await provider.loadFileURL() { urls.append(url) }
            }
            add(urls)
        }
        return true
    }

    func removeSelected() {
        guard !isRunning else { return }
        items.removeAll { selection.contains($0.id) }
        selection.removeAll()
    }

    func remove(_ item: QueueItem) {
        guard !isRunning else { return }
        items.removeAll { $0.id == item.id }
        selection.remove(item.id)
    }

    func clearFinished() { guard !isRunning else { return }; items.removeAll(where: \.isDone); notice = nil }
    func clearAll() { guard !isRunning else { return }; items.removeAll(); selection.removeAll(); notice = nil }

    // MARK: Output naming

    var outputHint: String {
        let example = items.first?.name ?? "scan.pdf"
        let renamed = (example as NSString).deletingPathExtension + suffix.trimmingCharacters(in: .whitespaces) + ".pdf"
        switch output {
        case .folder:
            return outputFolder.isEmpty ? "Choose where to save the OCR'd PDFs." : "\(example) is saved as \(renamed) in this folder."
        case .replace:
            return "Originals are replaced only after you confirm each batch. "
                + (keepBackup ? "The original is kept as \(example).bak." : "Without a backup, the originals can't be recovered.")
        case .beside:
            return suffix.trimmingCharacters(in: .whitespaces).isEmpty
                ? "Add a suffix so the original isn't overwritten." : "\(example) is saved as \(renamed) in the same folder."
        }
    }

    // MARK: Running

    func run() {
        guard canRun else { return }
        notice = nil
        let pending = items.filter(\.isPending)
        let suffix = self.suffix.trimmingCharacters(in: .whitespaces)
        let folder = outputFolder.trimmingCharacters(in: .whitespaces)
        let replace = output == .replace, keepBackup = self.keepBackup
        if !replace && suffix.contains(where: { "/:".contains($0) }) {
            return fail("Can't start", "The filename suffix can't contain / or :.")
        }
        if output == .beside && suffix.isEmpty {
            return fail("Can't start", "Add a filename suffix so the originals aren't overwritten, or choose Replace the original.")
        }
        if output == .folder && folder.isEmpty { return fail("Can't start", "Choose an output folder, or save next to the originals.") }
        if replace {
            let alert = NSAlert()
            alert.messageText = "Replace \(plural(pending.count, "original PDF"))?"
            alert.informativeText = "Each PDF will be replaced by its OCR'd version. "
                + (keepBackup ? "Each original is kept as a .bak file." : "No backups will be kept.")
                + " Failed or cancelled files are left untouched."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        var options = OcrOptions()
        options.mode = mode
        options.autoRotate = autoRotate
        options.deskew = deskew
        options.languages = language.isEmpty ? [] : [language]

        isRunning = true
        isCancelling = false
        overallProgress = 0
        pending.forEach { $0.reset() }
        setCloseButtonEnabled(false)
        task = Task { await runBatch(pending, options: options, choice: output, folder: folder, suffix: suffix, keepBackup: keepBackup) }
    }

    func cancel() {
        guard isRunning else { return }
        isCancelling = true
        task?.cancel()
    }

    private func runBatch(_ pending: [QueueItem], options: OcrOptions, choice: OutputChoice, folder: String, suffix: String, keepBackup: Bool) async {
        let fm = FileManager.default
        var targets = Set<String>()
        var succeeded = 0, failed = 0
        var lastFolder: URL?

        for (index, item) in pending.enumerated() {
            if Task.isCancelled { break }
            runningStatus = "OCR'ing \(index + 1) of \(pending.count): \(item.name)"
            setOverall(index, 0, pending.count)
            var temporary: URL?
            do {
                let base = (item.name as NSString).deletingPathExtension
                let output = choice == .replace ? item.url
                    : (choice == .folder ? URL(fileURLWithPath: folder, isDirectory: true) : item.folder)
                        .appendingPathComponent(base + suffix + ".pdf").standardizedFileURL
                guard fm.fileExists(atPath: item.url.path) else { throw OcrError("The file no longer exists.") }
                guard targets.insert(output.path.lowercased()).inserted else {
                    throw OcrError("Another PDF in this batch has the same output name. Use separate batches or output folders.")
                }
                if choice != .replace && (fm.fileExists(atPath: output.path) || items.contains(where: { $0.url == output })) {
                    throw OcrError("\(output.lastPathComponent) already exists. Move or rename it, or change the suffix.")
                }

                item.start()
                let directory = output.deletingLastPathComponent()
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let temp = directory.appendingPathComponent(".legible-\(UUID().uuidString).pdf")
                temporary = temp
                append("\n=== \(item.name) ===")
                let total = pending.count
                let result = try await PdfOcr.process(
                    input: item.url, output: temp, options: options,
                    log: { line in Task { @MainActor in AppModel.shared.append(line) } },
                    progress: { p in Task { @MainActor in
                        item.report(p)
                        if item.isWorking { AppModel.shared.setOverall(index, item.fraction, total) }
                    } })
                try Task.checkCancellation()

                if choice == .replace {
                    // Never delete an earlier backup: take the next free name (.bak, .bak2, .bak3, ...).
                    var backup = item.url.deletingLastPathComponent().appendingPathComponent(item.name + ".bak")
                    var n = 2
                    while keepBackup && fm.fileExists(atPath: backup.path) {
                        backup = item.url.deletingLastPathComponent().appendingPathComponent(item.name + ".bak\(n)")
                        n += 1
                    }
                    _ = try fm.replaceItemAt(item.url, withItemAt: temp,
                                             backupItemName: keepBackup ? backup.lastPathComponent : nil,
                                             options: keepBackup ? [.withoutDeletingBackupItem] : [])
                } else {
                    try fm.moveItem(at: temp, to: output)
                }
                item.complete(output: output, result: result)
                succeeded += 1
                lastFolder = directory
                append("Saved: \(output.path)")
            } catch {
                if Task.isCancelled || error is CancellationError { item.cancel(); break }
                item.fail(error.localizedDescription)
                failed += 1
                append("FAILED: \(item.name): \(error.localizedDescription)")
            }
            if let temporary, fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) }
        }

        let cancelled = Task.isCancelled
        if cancelled { pending.filter { $0.state == .waiting }.forEach { $0.cancel() } }
        let notRun = pending.filter { $0.state == .cancelled }.count
        isRunning = false
        isCancelling = false
        task = nil
        NSApp.dockTile.badgeLabel = nil
        setCloseButtonEnabled(true)

        var parts = ["\(succeeded) done"]
        if failed > 0 { parts.append("\(failed) failed") }
        if notRun > 0 { parts.append("\(notRun) cancelled") }
        let summary = parts.joined(separator: ", ") + "."
        let title = cancelled ? "Cancelled" : failed > 0 ? "Finished with errors" : "Finished"
        append("\(title): \(summary)")
        notice = Notice(kind: cancelled || failed > 0 ? .warning : .success, title: title, message: summary, revealFolder: lastFolder)
        if !NSApp.isActive { notify(title, summary) }
    }

    func setOverall(_ index: Int, _ fraction: Double, _ total: Int) {
        overallProgress = (Double(index) + min(max(fraction, 0), 1)) / Double(max(total, 1))
        NSApp.dockTile.badgeLabel = "\(Int((overallProgress * 100).rounded()))%"
    }

    private func setCloseButtonEnabled(_ enabled: Bool) {
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") ?? false {
            window.standardWindowButton(.closeButton)?.isEnabled = enabled
        }
    }

    private func fail(_ title: String, _ message: String) { notice = Notice(kind: .error, title: title, message: message) }

    private func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Legible: \(title)"
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: Files

    func open(_ item: QueueItem) { NSWorkspace.shared.open(item.outputURL ?? item.url) }
    func revealOutput(_ item: QueueItem) { if let url = item.outputURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    func revealOriginal(_ item: QueueItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    func reveal(folder: URL) { NSWorkspace.shared.open(folder) }

    func quickLook(_ item: QueueItem) {
        let url = item.outputURL ?? item.url
        quickLookURL = quickLookURL == url ? nil : url
    }

    func quickLookSelection() {
        guard let item = selectedItems.first else { return }
        quickLook(item)
    }

    // MARK: Log

    private static let maxLog = 200_000

    func append(_ line: String) {
        // Batch lines and flush a few times a second; appending per line is slow on big batches.
        logBuffer += line + "\n"
        guard !logFlushScheduled else { return }
        logFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            logFlushScheduled = false
            var combined = logText + logBuffer
            logBuffer = ""
            if combined.count > Self.maxLog { combined = String(combined.suffix(Self.maxLog)) }
            logText = combined
        }
    }

    func clearLog() { logText = "" }

    func saveLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Legible log.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try logText.write(to: url, atomically: true, encoding: .utf8) }
        catch { fail("Couldn't save the log", error.localizedDescription) }
    }
}

func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

extension NSItemProvider {
    func loadFileURL() async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: url) }
            }
        }
    }
}
