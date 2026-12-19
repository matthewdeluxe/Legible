import Foundation
import LegibleCore

let usage = """
Usage: legible [options] <input.pdf> <output.pdf>

Adds a searchable text layer to a PDF. Everything runs locally.

Options:
  --mode <skip|force|redo|strict>  Pages that already have text (default: skip)
                                     skip    leave them as they are
                                     force   rasterize and OCR every page
                                     redo    replace an earlier invisible OCR layer
                                     strict  fail if any page has text
  --no-deskew                      Don't straighten tilted pages (force and redo only)
  --no-rotate                      Don't auto-rotate sideways pages
  -l, --lang <codes>               Languages, such as en-US or en-US+de-DE (default: automatic)
  --list-languages                 Print the languages this Mac can recognize
  -j, --jobs <n>                   Pages processed in parallel
  --dpi <n>                        Render resolution for OCR (default: 300)
  -q, --quiet                      Only print errors
"""

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var options = OcrOptions()
var positional: [String] = []
var quiet = false
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let arg = args.removeFirst()
    func next() -> String {
        guard !args.isEmpty else { fail("\(arg) needs a value.\n\n\(usage)", code: 2) }
        return args.removeFirst()
    }
    switch arg {
    case "-h", "--help": print(usage); exit(0)
    case "--mode":
        let value = next()
        guard let mode = TextMode(rawValue: value) else { fail("Unknown mode: \(value)", code: 2) }
        options.mode = mode
    case "--no-deskew": options.deskew = false
    case "--no-rotate": options.autoRotate = false
    case "-l", "--lang": options.languages = next().split(whereSeparator: { $0 == "+" || $0 == "," }).map(String.init)
    case "--list-languages": print(PdfOcr.supportedLanguages().joined(separator: "\n")); exit(0)
    case "-j", "--jobs":
        guard let n = Int(next()), n > 0 else { fail("--jobs needs a positive number.", code: 2) }
        options.jobs = n
    case "--dpi":
        guard let n = Int(next()), (72...1200).contains(n) else { fail("--dpi needs a number from 72 to 1200.", code: 2) }
        options.dpi = n
    case "-q", "--quiet": quiet = true
    default:
        if arg.hasPrefix("-") && arg.count > 1 { fail("Unknown option: \(arg)\n\n\(usage)", code: 2) }
        positional.append(arg)
    }
}
guard positional.count == 2 else { fail(usage, code: 2) }

let input = URL(fileURLWithPath: positional[0]).standardizedFileURL
let output = URL(fileURLWithPath: positional[1]).standardizedFileURL
guard FileManager.default.fileExists(atPath: input.path) else { fail("Input not found: \(input.path)", code: 2) }
if input == output { fail("Output must be a different file from the input.", code: 2) }

let isQuiet = quiet
// Write to a hidden temporary file first so a failure or Ctrl+C never leaves a half-written output.
let temporary = output.deletingLastPathComponent().appendingPathComponent(".legible-\(UUID().uuidString).pdf")
let task = Task {
    try await PdfOcr.process(input: input, output: temporary, options: options, log: { if !isQuiet { print($0) } })
}

// Ctrl+C cancels cleanly; nothing is written.
signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
interrupt.setEventHandler { task.cancel() }
interrupt.resume()

Task {
    do {
        let result = try await task.value
        if FileManager.default.fileExists(atPath: output.path) {
            _ = try FileManager.default.replaceItemAt(output, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: output)
        }
        if !quiet { print("Saved \(output.path): \(result.ocrPages) of \(result.pageCount) page(s) OCR'd") }
        exit(0)
    } catch is CancellationError {
        try? FileManager.default.removeItem(at: temporary)
        fail("Cancelled.", code: 130)
    } catch {
        try? FileManager.default.removeItem(at: temporary)
        fail("Error: \(error.localizedDescription)", code: 1)
    }
}
dispatchMain()
