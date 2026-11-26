import CoreGraphics
import Foundation

/// Walks a page's content stream to tell visible text from invisible OCR text (render mode 3).
/// Used by Redo OCR: a page whose only text is invisible carries an earlier OCR layer, from Legible
/// or another OCR tool, and can be OCR'd again.
enum TextScan {
    private final class State {
        var renderModes: [Int] = [0]
        var visible = 0
        var invisible = 0
        var depth = 0
        var current: CGPDFContentStreamRef?
    }

    static func hasOnlyInvisibleText(_ page: CGPDFPage) -> Bool {
        let state = State()
        scan(CGPDFContentStreamCreateWithPage(page), state)
        return state.invisible > 0 && state.visible == 0
    }

    private static func scan(_ stream: CGPDFContentStreamRef, _ state: State) {
        guard state.depth < 8, let table = CGPDFOperatorTableCreate() else { return }
        state.depth += 1
        let previous = state.current
        state.current = stream
        defer { state.current = previous; state.depth -= 1 }

        func info(_ p: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(p!).takeUnretainedValue() }
        CGPDFOperatorTableSetCallback(table, "q") { _, p in let s = info(p); s.renderModes.append(s.renderModes.last ?? 0) }
        CGPDFOperatorTableSetCallback(table, "Q") { _, p in let s = info(p); if s.renderModes.count > 1 { s.renderModes.removeLast() } }
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, p in
            var mode: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &mode) { let s = info(p); s.renderModes[s.renderModes.count - 1] = Int(mode) }
        }
        let show: CGPDFOperatorCallback = { _, p in
            let s = info(p)
            if s.renderModes.last == 3 { s.invisible += 1 } else { s.visible += 1 }
        }
        for op in ["Tj", "TJ", "'", "\""] { CGPDFOperatorTableSetCallback(table, op, show) }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, p in
            let s = info(p)
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name, let current = s.current,
                  let object = CGPDFContentStreamGetResource(current, "XObject", name) else { return }
            var xobject: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &xobject), let xobject,
                  let dict = CGPDFStreamGetDictionary(xobject) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Form" else { return }
            var resources: CGPDFDictionaryRef?
            _ = CGPDFDictionaryGetDictionary(dict, "Resources", &resources)
            let form = CGPDFContentStreamCreateWithStream(xobject, resources ?? dict, current)
            TextScan.scan(form, s)
        }

        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFOperatorTableRelease(table)
    }
}
