import LegibleCore
import SwiftUI

/// The options inspector on the right of the window.
struct SettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker("Save", selection: $model.output) {
                    ForEach(OutputChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)

                if model.output == .folder {
                    LabeledContent("Folder") {
                        HStack(spacing: 6) {
                            Text(model.outputFolder.isEmpty ? "None chosen" : (model.outputFolder as NSString).abbreviatingWithTildeInPath)
                                .foregroundStyle(model.outputFolder.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .help(model.outputFolder)
                            Spacer(minLength: 0)
                            Button("Choose…") { model.chooseOutputFolder() }
                                .controlSize(.small)
                        }
                    }
                }
                if model.output == .replace {
                    Toggle("Keep a backup of each original", isOn: $model.keepBackup)
                } else {
                    TextField("Filename suffix", text: $model.suffix, prompt: Text("_ocr"))
                }
            } header: {
                Text("Output")
            } footer: {
                Hint(model.outputHint)
            }

            Section {
                Picker("Pages that already have text", selection: $model.mode) {
                    ForEach(TextMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            } header: {
                Text("Pages That Already Have Text")
            } footer: {
                Hint(model.mode.hint)
            }

            Section("Page Cleanup") {
                Toggle(isOn: $model.autoRotate) {
                    Text("Auto-rotate")
                    Text("Turns sideways and upside-down pages upright.")
                }
                Toggle(isOn: $model.deskew) {
                    Text("Deskew")
                    Text("Straightens tilted scans when pages are re-rendered (Force OCR and Redo). Otherwise the hidden text follows the tilt.")
                }
            }

            Section {
                Picker("Language", selection: $model.language) {
                    Text("Automatic").tag("")
                    Divider()
                    ForEach(model.languages, id: \.self) { code in
                        Text(Self.languageName(code)).tag(code)
                    }
                }
            } header: {
                Text("Recognition")
            } footer: {
                Hint("Text is recognized on this Mac with Apple's Vision framework. Nothing is uploaded.")
            }
        }
        .formStyle(.grouped)
        .disabled(model.isRunning)
    }

    static func languageName(_ code: String) -> String {
        let name = Locale.current.localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
