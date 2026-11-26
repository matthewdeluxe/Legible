import AppKit
import SwiftUI

@main
struct LegibleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        Window("Legible", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 760, minHeight: 500)
        }
        .defaultSize(width: 1080, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Group {
                    Button("Add Files…") { model.addFiles() }
                        .keyboardShortcut("o")
                    Button("Add Folder…") { model.addFolder() }
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                    Button("Add Paths…") { model.showPasteSheet = true }
                        .keyboardShortcut("v", modifiers: [.command, .shift])
                }
                .disabled(model.isRunning)
            }
            CommandMenu("OCR") {
                Button("Run OCR") { model.run() }
                    .keyboardShortcut(.return)
                    .disabled(!model.canRun)
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(".")
                    .disabled(!model.isRunning)
                Divider()
                Button("Clear Finished") { model.clearFinished() }
                    .disabled(model.isRunning || model.doneCount == 0)
                Button("Clear All") { model.clearAll() }
                    .disabled(model.isRunning || model.items.isEmpty)
            }
            CommandGroup(after: .sidebar) {
                Button(model.showInspector ? "Hide Options" : "Show Options") { model.showInspector.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                ShowLogButton()
            }
        }

        Window("Log", id: "log") {
            LogView().environmentObject(model)
        }
        .defaultSize(width: 720, height: 440)
    }
}

private struct ShowLogButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Show Log") { openWindow(id: "log") }
            .keyboardShortcut("l", modifiers: [.command, .option])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // PDFs passed on the command line, for example `open -a Legible --args scan.pdf`.
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { Task { @MainActor in AppModel.shared.add(urls) } }
    }

    /// PDFs and folders dropped on the Dock icon or opened with Legible from Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            AppModel.shared.add(urls)
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.saveLayout()
            guard model.isRunning else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "Quit while OCR is running?"
            alert.informativeText = "The current batch will be cancelled. Originals are not changed."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Keep Running")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            model.cancel()
            return .terminateNow
        }
    }
}
