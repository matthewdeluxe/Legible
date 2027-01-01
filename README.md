<img src="src/Legible.App/Assets/Legible.png" alt="" width="96" align="right">

# Legible

Make scanned PDFs searchable on Windows and macOS. Queue PDFs or whole folders, and get back PDFs with an invisible text layer you can search, select and copy. Everything runs locally; nothing is uploaded anywhere.

Product page: [apps.mjsparadigm.com/legible](https://apps.mjsparadigm.com/legible/)

![Legible with five scanned PDFs processed, showing the queue on the left and output and OCR settings on the right](docs/screenshot.png)

There are two apps with the same features:

- **[Windows](#windows):** a WinUI 3 app with a C# OCR engine built on Tesseract. A build is one self-contained folder; there is nothing else to install.
- **[macOS](#macos):** a native SwiftUI app in [`macOS/`](macOS/), which recognizes text with Apple's built-in Vision framework. It's about 1 MB and downloads nothing.

## Windows

### Requirements

- **To run:** Windows 10 version 1809 or later, x64.
- **To build:** the same, plus the [.NET 10 SDK](https://dotnet.microsoft.com/download) or newer, and an internet connection for the first build.

### Get started

```powershell
git clone https://github.com/matthewdeluxe/Legible.git C:\src\Legible
cd C:\src\Legible
powershell -ExecutionPolicy Bypass -File Build.ps1
.\Legible-App\Legible.exe
```

Clone to a short path like the one above. The WinUI XAML compiler and native DLL loading fail when paths pass Windows' 260-character limit.

The first build downloads the English OCR model, the page-orientation model and Tesseract's glyphless PDF font into `tessdata/` (about 15 MB). It also copies the Visual C++ runtime DLLs from the build machine into `vcruntime/` so they ship next to the app. The output in `Legible-App/` is about 280 MB, most of it the bundled .NET and Windows App SDK runtimes. Pass `-OutputDirectory <folder>` to build somewhere else. No Python, Ghostscript, Tesseract or Visual C++ redistributable needs to be installed.

To share a build, zip the whole `Legible-App` folder. The recipient unzips it and runs `Legible.exe`.

### Using the app

1. **Add PDFs to the queue.** Drag PDFs or folders onto the window, or use **Add** for files (Ctrl+O), a folder including its subfolders, or pasted paths.
2. **Choose the output** in the panel on the right: save next to the original with a suffix, save to a folder, or replace the original. Then choose how to treat pages that already have text, and whether to auto-rotate and deskew.
3. Select **Run OCR** (Ctrl+Enter). Each file shows its own progress, page by page, and ends as **Done** with an **Open** button or **Failed** with the reason. The taskbar button shows overall progress, and Windows shows a notification if the batch finishes while Legible is in the background.

Right-click a file to show it or its OCR'd copy in File Explorer. Press Delete to remove selected files, and use **Clear** to remove finished files or everything. Running again processes only the files that aren't done. The detailed log is under **Log** at the bottom.

You can also pass PDFs on the command line, for example `Legible.exe "C:\Scans\letter.pdf"`, or drop them on a Legible shortcut. They are added to the queue.

### How it works

For each page that needs OCR, Legible renders the page, detects orientation and skew, recognizes the text with Tesseract, and lays the invisible text over the original page. Outside Force OCR mode the original page content is not changed, so image quality is preserved. Pages are processed in parallel.

| Folder | Contents |
| --- | --- |
| `src/Legible.App/` | The WinUI 3 desktop app. |
| `src/Legible.Core/` | The OCR engine, a C# library. |
| `src/Legible.Cli/` | A command-line front end to the same engine. |
| `Build.ps1` | Downloads OCR data and builds the app into `Legible-App/`. |

Built on [Tesseract](https://github.com/tesseract-ocr/tesseract) through the [Tesseract .NET wrapper](https://github.com/charlesw/tesseract), [PDFium](https://pdfium.googlesource.com/pdfium/) through [PDFtoImage](https://github.com/sungaila/PDFtoImage) and [SkiaSharp](https://github.com/mono/SkiaSharp), [PDFsharp](https://github.com/empira/PDFsharp) and [PdfPig](https://github.com/UglyToad/PdfPig).

### Command line

Run `Build.ps1` once first so `tessdata/` exists. Then, from the repository folder:

```powershell
dotnet run --project src/Legible.Cli -- input.pdf output.pdf
dotnet run --project src/Legible.Cli -- --mode force --no-deskew input.pdf output.pdf
```

| Option | Meaning |
| --- | --- |
| `--mode skip\|force\|redo\|strict` | How to treat pages that already have text (default `skip`). |
| `--no-deskew` | Don't correct skew. |
| `--no-rotate` | Don't auto-rotate pages. |
| `-l`, `--lang <codes>` | Tesseract languages, such as `eng+deu`. Each one needs its `.traineddata` file in `tessdata/`; only English is downloaded. |
| `-j`, `--jobs <n>` | Pages processed in parallel (default: half the CPU cores, up to 4). |
| `--dpi <n>` | Render resolution for OCR (default 300). |
| `--tessdata <folder>` | Use OCR data from another folder. |
| `-q`, `--quiet` | Print errors only. |

Exit codes: `0` success, `1` failed, `2` invalid arguments, `130` cancelled with Ctrl+C.

### Troubleshooting

| Symptom | Likely cause and fix |
| --- | --- |
| Windows SmartScreen warns about the app | Builds aren't code-signed. Select **More info**, then **Run anyway**, if you built or trust the copy. |
| App won't start | Look for `startup-error.txt` next to `Legible.exe`, and keep the whole `Legible-App` folder together. |
| "OCR data folder not found" or "Missing OCR data" | The `tessdata` folder next to the exe is missing or incomplete. Rebuild, or copy that folder from another build. |
| "Failed to find library leptonica-1.82.0.dll" | The `x64` folder is missing, or the app is in a folder with a very long path. Move it to a shorter path. |
| "Cannot open PDF (encrypted or damaged?)" | The file is password-protected or corrupt. |
| Build fails with "Xaml compiler error" or "Input JSON file doesn't exist" | The repository path is too long. Clone to a short path. |
| Build fails with "Could not resolve SDK Microsoft.NET.Sdk" | A stale `MSBuildSDKsPath` environment variable points at a removed SDK. `Build.ps1` ignores it; for other builds, delete the variable. |

## macOS

![Legible for macOS with five scanned PDFs processed, showing the queue and the options inspector](docs/screenshot-macos.png)

### Requirements

- **To run:** macOS 14 Sonoma or later, Apple silicon or Intel.
- **To build:** the same, plus the Xcode Command Line Tools (`xcode-select --install`) or Xcode. No internet connection or other downloads are needed.

### Get started

```bash
git clone https://github.com/matthewdeluxe/Legible.git
cd Legible/macOS
./build-app.sh --dmg
open dist/Legible.app
```

`build-app.sh` compiles a release build, draws the icon, assembles `dist/Legible.app`, signs it ad hoc and builds the `legible` command-line tool next to it. `--dmg` also makes `dist/Legible-<version>.dmg`, a disk image with the app and an Applications shortcut for installing or sharing. The version is in `macOS/VERSION`. The app is built for the Mac you build on (Apple silicon or Intel).

The app and disk image are not notarized. If macOS says Legible "can't be opened" on another Mac, Control-click the app and choose **Open**, or allow it under **System Settings › Privacy & Security**.

### Using the app

1. **Add PDFs to the queue.** Drag PDFs or folders onto the window or onto Legible's Dock icon, use **Open With › Legible** in Finder, or click **+** in the toolbar (⌘O). Click and hold **+** to add a folder including its subfolders (⇧⌘O) or pasted paths.
2. **Choose the output** in the options inspector on the right (⌥⌘I shows or hides it): save next to the original with a suffix, save to a folder, or replace the original. Then choose how to treat pages that already have text, whether to auto-rotate and deskew, and the recognition language.
3. Click **Run OCR** (⌘↩). Each file shows a first-page thumbnail and its own progress, page by page, and ends as **Done** with an **Open** button or **Failed** with the reason. The Dock icon shows overall progress, and macOS shows a notification if the batch finishes while Legible is in the background.

Press Space to Quick Look the selected file (its OCR'd copy once it's done), double-click to open it, or Control-click for **Show in Finder**. Press Delete to remove selected files, and use **Clear** to remove finished files or everything. Running again processes only the files that aren't done. The detailed log is in its own window: click **Log** in the status bar or press ⌥⌘L.

### How it's different from the Windows app

The macOS app follows Mac conventions rather than copying the Windows layout:

- **Toolbar and inspector.** Add, Remove, Clear and Run OCR are in the window toolbar, and the options are in a collapsible inspector, so the queue can use the full window.
- **More useful queue rows.** Each file shows a thumbnail of its first page, and pages that need OCR are recognized whether they're upright, sideways or upside down.
- **Finished results stay in view.** A banner at the bottom summarizes each batch, with **Show in Finder**. The status bar shows the overall progress.
- **The log has its own window.** Collapsing it doesn't take space from the queue.
- **Any language Vision supports.** The default is **Automatic**, which detects the language on each page. You can also pick one, such as German, French, Spanish, Chinese, Japanese or Korean. The Windows app is English only.
- **Dock and Finder integration.** Drop files on the Dock icon or use Open With, and see progress on the Dock icon.

### How it works

Each page that needs OCR is rendered with Core Graphics and read with Apple's Vision framework, which returns each word and its outline. Vision reads text in any orientation, so the direction of the lines tells Legible which way is up for auto-rotate. Each word is drawn as invisible text over its outline on the page, and PDFKit writes the result. Annotations, links, bookmarks and document metadata are kept. Pages are processed in parallel.

- **Deskew.** Outside Force OCR, the hidden text follows the angle of each scanned line, so the page doesn't need straightening and is left as scanned. In Force OCR and Redo OCR, the re-rendered page is visibly straightened.
- **Redo OCR.** A page qualifies when all of its text is an earlier invisible OCR layer, whether from either version of Legible or from another OCR tool. Because PDFKit can't remove only that text, the page is re-rendered as an image and OCR'd again, as in Force OCR.

| Folder | Contents |
| --- | --- |
| `macOS/Sources/Legible/` | The SwiftUI app. |
| `macOS/Sources/LegibleCore/` | The OCR engine, built on Vision, PDFKit and Core Graphics. |
| `macOS/Sources/legible-cli/` | A command-line front end to the same engine. |
| `macOS/Scripts/make-icon.swift` | Draws the app icon. |
| `macOS/Scripts/check.sh` | Runs sample PDFs through the CLI in every mode and checks the output. |
| `macOS/build-app.sh` | Builds and signs `Legible.app`, the `legible` tool and, with `--dmg`, a disk image. |

### Command line

After `./build-app.sh`, run `dist/legible`, or `swift run legible-cli` from `macOS/`:

```bash
dist/legible input.pdf output.pdf
dist/legible --mode force --no-deskew -l de-DE input.pdf output.pdf
```

The options and exit codes match the Windows tool, except:

| Option | Meaning |
| --- | --- |
| `-l`, `--lang <codes>` | Vision languages such as `en-US` or `en-US+de-DE`. Without it, the language is detected automatically. |
| `--list-languages` | Print the languages this Mac can recognize. |

There is no `--tessdata` option, because there's no OCR data to point to.

To check a build, put some sample PDFs (skewed, sideways, upside-down, rotated, mixed text and scans) in a folder and run `Scripts/check.sh <folder>` from `macOS/`. It runs each file in all four modes, checks the results with `qpdf --check` and reports any failure. You still need to open a few results to confirm the text lines up with the scan.

### Troubleshooting

| Symptom | Likely cause and fix |
| --- | --- |
| "Legible can't be opened" or "is damaged" | The build isn't notarized. Control-click the app and choose **Open**, or run `xattr -dr com.apple.quarantine /Applications/Legible.app` if you trust the copy. |
| The first file takes much longer than the rest | macOS loads Vision's recognition models the first time they're used. Later files are fast. |
| "Cannot open PDF (password-protected)" | Remove the password first, for example in Preview with **File › Export as PDF**. |
| Build fails with "no such module" or "xcrun: error" | The Command Line Tools are missing or outdated. Run `xcode-select --install`. |

## Text handling

Both apps offer the same choices for pages that already have text:

| Mode | What it does |
| --- | --- |
| **Skip** (default) | OCRs only pages without text. Pages that already have text are left alone. |
| **Force OCR** | OCRs every page. Each page is replaced by an image of itself plus the OCR text, so existing text and vector graphics become part of the image. |
| **Redo OCR** | Replaces text that Legible added in an earlier run. Pages with other text are skipped. On macOS, see [How it works](#how-it-works-1). |
| **Strict** | Stops with an error if any page already has text. |

### Other options

- **Auto-rotate** detects sideways and upside-down pages and sets the page's rotation so it displays upright. The page content itself is not resampled.
- **Deskew** corrects slightly tilted scans. In Force OCR mode the page is visibly straightened. In the other modes the page is left as scanned and the hidden text is tilted to match, so selecting text still lines up.

## Safety notes

- Each file is written to a temporary file first and moved into place only after it succeeds. Failed or cancelled files leave originals untouched.
- Existing output files and duplicate output names are rejected rather than overwritten.
- Replace mode asks for confirmation on every batch and keeps a `.pdf.bak` copy of each original by default. If a `.bak` already exists, the new backup is named `.bak2`, `.bak3` and so on, so an earlier backup is never overwritten. It is always off when the app starts.
- Force OCR changes a document more than the other modes. Try new settings on copies first.
- On Windows, settings are stored in `%LOCALAPPDATA%\Legible\settings.json`. Settings from the earlier OCRmyPDF front end are picked up on first run. On macOS, settings are in the app's preferences (`com.matthewdeluxe.Legible`).

## Limitations

- On Windows, OCR is English only in the app.
- Password-protected PDFs can't be opened. Remove the password first.
- No PDF/A output, size optimization (pngquant, jbig2), unpaper cleaning or background removal, which the earlier OCRmyPDF-based version offered. Force OCR output can be larger than the input.
- On macOS, PDFKit rewrites each page's drawing when saving. Images are kept as they are, but accessibility tags (tagged-PDF structure) aren't carried over.

## Licensing

Legible is MIT licensed. See [LICENSE](LICENSE).

Third-party components in the Windows app: Tesseract, its OCR data and PdfPig are Apache-2.0. PDFtoImage, SkiaSharp and PDFsharp are MIT. PDFium is BSD-3-Clause and Apache-2.0. The Visual C++ runtime DLLs are redistributed under Microsoft's Visual C++ redistributable terms.

PDFsharp is pinned to 6.2.4, its last MIT release. PDFsharp 6.5 and later are AGPL-3.0, so don't upgrade it without reviewing the license.

The macOS app uses only frameworks built into macOS (SwiftUI, Vision, PDFKit and Core Graphics) and bundles no third-party code.
