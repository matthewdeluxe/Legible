#!/bin/bash
# Runs every PDF in a folder through the CLI in all four modes and checks the results.
# Usage: Scripts/check.sh <folder-with-sample-pdfs> [path-to-legible]
# The legible tool defaults to dist/legible (run ./build-app.sh first).
# Needs qpdf for the structure check; pdftotext (poppler) is optional and adds a text-length column.
# Look at a few outputs by hand too: this does not check that the text layer lines up with the scan.
set -uo pipefail
cd "$(dirname "$0")/.."

SAMPLES="${1:?Usage: Scripts/check.sh <folder-with-sample-pdfs> [path-to-legible]}"
TOOL="${2:-dist/legible}"
[[ -x "$TOOL" ]] || { echo "Can't find $TOOL. Run ./build-app.sh first." >&2; exit 2; }
command -v qpdf >/dev/null || echo "qpdf not found: skipping the structure check." >&2

OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
failures=0
printf '%-32s %-7s %-6s %-6s %s\n' FILE MODE EXIT QPDF TEXT

for pdf in "$SAMPLES"/*.pdf; do
    [[ -e "$pdf" ]] || { echo "No PDFs in $SAMPLES." >&2; exit 2; }
    name="$(basename "$pdf" .pdf)"
    for mode in skip force redo strict; do
        out="$OUT/$name-$mode.pdf"
        "$TOOL" -q --mode "$mode" "$pdf" "$out" 2>"$OUT/err.txt"
        code=$?
        qpdf_result="-"
        if [[ $code -eq 0 ]] && command -v qpdf >/dev/null; then
            if qpdf --check "$out" >/dev/null 2>&1; then qpdf_result=ok; else qpdf_result=FAIL; fi
        fi
        chars="-"
        if [[ $code -eq 0 ]] && command -v pdftotext >/dev/null; then
            chars="$(pdftotext "$out" - 2>/dev/null | tr -d '[:space:]' | wc -c | tr -d ' ')"
        fi
        # Strict is expected to fail (exit 1) on a PDF that already has text; any other failure is a problem.
        if [[ $qpdf_result == FAIL ]] || { [[ $code -ne 0 ]] && ! { [[ $mode == strict ]] && [[ $code -eq 1 ]]; }; }; then
            failures=$((failures + 1))
            printf '%-32s %-7s %-6s %-6s %s  <-- %s\n' "$name" "$mode" "$code" "$qpdf_result" "$chars" "$(head -c 120 "$OUT/err.txt")"
        else
            printf '%-32s %-7s %-6s %-6s %s\n' "$name" "$mode" "$code" "$qpdf_result" "$chars"
        fi
    done
done

# Cancel and failure must leave no stray output or temp file behind.
echo
echo "Bad input: expect exit 1 and no output file."
echo "not a pdf" > "$OUT/bad.pdf"
"$TOOL" -q "$OUT/bad.pdf" "$OUT/bad-out.pdf" 2>/dev/null; code=$?
if [[ $code -ne 1 || -e "$OUT/bad-out.pdf" || -n "$(ls -A "$OUT" | grep '^\.legible-' || true)" ]]; then
    echo "FAIL (exit $code)"; failures=$((failures + 1))
else
    echo "ok"
fi

echo
[[ $failures -eq 0 ]] && echo "All checks passed." || { echo "$failures problem(s)."; exit 1; }
