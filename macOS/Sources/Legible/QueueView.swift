import SwiftUI

struct QueueView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if model.items.isEmpty {
                EmptyQueue()
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        QueueRow(item: item)
                            .tag(item.id)
                    }
                }
                .listStyle(.inset)
                .onDeleteCommand { model.removeSelected() }
                .onKeyPress(.space) {
                    model.quickLookSelection()
                    return .handled
                }
                .contextMenu(forSelectionType: QueueItem.ID.self) { ids in
                    if let item = model.items.first(where: { ids.contains($0.id) }) {
                        Button("Open") { model.open(item) }
                        Button("Quick Look") { model.quickLook(item) }
                        Divider()
                        Button("Show OCR'd PDF in Finder") { model.revealOutput(item) }.disabled(!item.isDone)
                        Button("Show Original in Finder") { model.revealOriginal(item) }
                        Divider()
                        Button(ids.count > 1 ? "Remove \(ids.count) Files" : "Remove") {
                            model.selection = ids
                            model.removeSelected()
                        }
                        .disabled(model.isRunning)
                    }
                } primaryAction: { ids in
                    // Double-click opens the OCR'd PDF if there is one, otherwise the original.
                    for item in model.items where ids.contains(item.id) { model.open(item) }
                }
            }

            if model.isDropTargeted { DropOverlay() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct QueueRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var item: QueueItem

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.thumbnail)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(item.url.path)
            Spacer(minLength: 12)
            StatusView(item: item)
                .frame(width: 210, alignment: .leading)
            Group {
                if item.isDone {
                    Button("Open") { model.open(item) }
                        .controlSize(.small)
                        .help("Open the OCR'd PDF")
                } else {
                    Color.clear
                }
            }
            .frame(width: 56)
        }
        .padding(.vertical, 5)
    }
}

private struct Thumbnail: View {
    let image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
            } else {
                Image(systemName: "doc.text")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 40)
    }
}

private struct StatusView: View {
    @ObservedObject var item: QueueItem

    private var style: (icon: String, color: Color) {
        switch item.state {
        case .waiting: ("clock", .secondary)
        case .working: ("text.viewfinder", .accentColor)
        case .done: ("checkmark.circle.fill", .green)
        case .failed: ("exclamationmark.triangle.fill", .red)
        case .cancelled: ("minus.circle", .orange)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label {
                Text(item.statusText)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(item.statusText)
            } icon: {
                Image(systemName: style.icon).foregroundStyle(style.color)
            }
            .font(.caption)
            .foregroundStyle(item.state == .waiting ? AnyShapeStyle(.secondary) : AnyShapeStyle(style.color))

            if item.isWorking {
                if item.indeterminate {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                } else {
                    ProgressView(value: item.progress).progressViewStyle(.linear).controlSize(.small)
                }
            }
        }
    }
}

private struct EmptyQueue: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.viewfinder")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)
            Text("Drop PDFs or Folders Here")
                .font(.title2.weight(.semibold))
            Text("Scanned pages get an invisible text layer you can search, select and copy.\nFolders include their subfolders. Everything runs on this Mac; nothing is uploaded.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button("Add Files…") { model.addFiles() }
                Button("Add Folder…") { model.addFolder() }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(.quaternary)
                .padding(16)
        }
    }
}

private struct DropOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(nsColor: .windowBackgroundColor))
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.accentColor.opacity(0.08))
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor, lineWidth: 2.5)
            VStack(spacing: 12) {
                Image(systemName: "plus.rectangle.on.folder")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                Text("Drop to Add to the Queue").font(.title3.weight(.semibold))
            }
        }
        .padding(12)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}
