import SwiftUI

struct LogView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(model.logText.isEmpty ? "Nothing logged yet. Run OCR to see page-by-page details here." : model.logText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(model.logText.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: model.logText) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("Legible Log")
        .toolbar {
            Button("Save Log…", systemImage: "square.and.arrow.down") { model.saveLog() }
                .disabled(model.logText.isEmpty)
            Button("Clear", systemImage: "trash") { model.clearLog() }
                .disabled(model.logText.isEmpty)
        }
    }
}
