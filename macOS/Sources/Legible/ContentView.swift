import QuickLook
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            QueueView()
            if let notice = model.notice {
                NoticeBanner(notice: notice)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            StatusBar()
        }
        .animation(.snappy(duration: 0.2), value: model.notice)
        .navigationTitle("Legible")
        .navigationSubtitle(model.subtitle)
        .inspector(isPresented: $model.showInspector) {
            SettingsPane()
                .inspectorColumnWidth(min: 290, ideal: 320, max: 420)
        }
        .toolbar { toolbar }
        .onDrop(of: [.fileURL], isTargeted: $model.isDropTargeted) { model.handleDrop($0) }
        .sheet(isPresented: $model.showPasteSheet) { PastePathsSheet() }
        .quickLookPreview($model.quickLookURL)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Menu {
                Button("Files…", systemImage: "doc") { model.addFiles() }
                Button("Folder (includes subfolders)…", systemImage: "folder") { model.addFolder() }
                Button("Paste Paths…", systemImage: "doc.on.clipboard") { model.showPasteSheet = true }
            } label: {
                Label("Add", systemImage: "plus")
            } primaryAction: {
                model.addFiles()
            }
            .help("Add PDFs (⌘O). Click and hold for folders and pasted paths.")
            .disabled(model.isRunning)

            Button("Remove", systemImage: "minus") { model.removeSelected() }
                .help("Remove selected (Delete)")
                .disabled(model.isRunning || model.selection.isEmpty)

            Menu {
                Button("Clear Finished") { model.clearFinished() }.disabled(model.doneCount == 0)
                Button("Clear All") { model.clearAll() }
            } label: {
                Label("Clear", systemImage: "xmark.circle")
            }
            .help("Clear finished files or everything")
            .disabled(model.isRunning || model.items.isEmpty)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if model.isRunning {
                Button("Cancel", systemImage: "stop.fill") { model.cancel() }
                    .labelStyle(.titleAndIcon)
                    .disabled(model.isCancelling)
                    .help("Cancel the batch (⌘.)")
            } else {
                Button("Run OCR", systemImage: "text.viewfinder") { model.run() }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canRun)
                    .help("Make the queued PDFs searchable (⌘↩)")
            }
            Button("Options", systemImage: "sidebar.trailing") { model.showInspector.toggle() }
                .help(model.showInspector ? "Hide options" : "Show options")
        }
    }
}

/// The strip along the bottom: what's happening, overall progress, and the log.
struct StatusBar: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 12) {
            if model.isRunning {
                ProgressView(value: model.overallProgress)
                    .progressViewStyle(.linear)
                    .frame(width: 160)
                    .controlSize(.small)
            }
            Text(model.footerText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button { openWindow(id: "log") } label: {
                Label("Log", systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(.borderless)
            .help("Show the detailed log (⌥⌘L)")
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct NoticeBanner: View {
    @EnvironmentObject private var model: AppModel
    let notice: Notice

    private var style: (icon: String, color: Color) {
        switch notice.kind {
        case .info: ("info.circle.fill", .blue)
        case .success: ("checkmark.circle.fill", .green)
        case .warning: ("exclamationmark.triangle.fill", .orange)
        case .error: ("xmark.octagon.fill", .red)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: style.icon).foregroundStyle(style.color)
            (Text(notice.title).bold() + Text("  ") + Text(notice.message).foregroundStyle(.secondary))
                .lineLimit(3)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let folder = notice.revealFolder {
                Button("Show in Finder") { model.reveal(folder: folder) }
                    .controlSize(.small)
            }
            Button { model.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(style.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style.color.opacity(0.25)))
    }
}

struct PastePathsSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add PDF Paths").font(.headline)
            Text("One path per line. Quotes and ~ are fine.").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $model.pasteText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.pasteText = ""; model.showPasteSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { model.addPastedPaths() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
