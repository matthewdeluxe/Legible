using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Legible.Core;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.Storage;
using Windows.Storage.Pickers;

namespace Legible;

public sealed partial class MainWindow : Window
{
    static readonly string[] ModeKeys = ["skip-text", "force-ocr", "redo-ocr", "strict"];
    static readonly string[] ModeHints =
    [
        "Only pages without text are OCR'd. Pages that already have text are left as they are.",
        "Every page is OCR'd and replaced by an image of itself, so existing text and vector graphics become part of the image. Output can be larger.",
        "Replaces text that Legible added in an earlier run. Pages with other text are skipped.",
        "Stops with an error if any page already has text.",
    ];
    const int Beside = 0, ToFolder = 1, ReplaceOriginal = 2;
    const int DefaultWidth = 1100, DefaultHeight = 760, MaxLogChars = 400_000;

    static readonly string AppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    readonly string config = Path.Combine(AppData, "Legible", "settings.json");
    readonly ObservableCollection<QueueItem> items = [];
    readonly StringBuilder logBuffer = new();
    readonly Taskbar taskbar;
    readonly nint hwnd;
    bool logFlushQueued, closing, foreground = true;
    CancellationTokenSource? cts;
    string? lastFolder;
    RectInt32? normalBounds;

    public MainWindow()
    {
        InitializeComponent();
        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        taskbar = new Taskbar(hwnd);

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "Legible.ico"));
        TitleIcon.Source = new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "Legible.png"))) { DecodePixelWidth = 40 };
        if (AppWindow.Presenter is OverlappedPresenter presenter) { presenter.PreferredMinimumWidth = Scale(760); presenter.PreferredMinimumHeight = Scale(560); }

        QueueList.ItemsSource = items;
        items.CollectionChanged += (_, _) => UpdateQueueState();
        QueueList.SelectionChanged += (_, _) => RemoveButton.IsEnabled = cts == null && QueueList.SelectedItems.Count > 0;
        QueueList.KeyDown += (_, e) => { if (e.Key == Windows.System.VirtualKey.Delete && cts == null) { RemoveSelected(); e.Handled = true; } };

        OutputChoice.SelectionChanged += (_, _) => UpdateOutputControls();
        OutputFolder.TextChanged += (_, _) => UpdateOutputHint();
        Suffix.TextChanged += (_, _) => UpdateOutputHint();
        Backup.Checked += (_, _) => UpdateOutputHint();
        Backup.Unchecked += (_, _) => UpdateOutputHint();
        Mode.SelectionChanged += (_, _) => ModeHint.Text = ModeHints[Math.Max(0, Mode.SelectedIndex)];

        Root.DragOver += Root_DragOver;
        Root.DragLeave += (_, _) => DropOverlay.Visibility = Visibility.Collapsed;
        Root.Drop += Root_Drop;
        Root.ActualThemeChanged += (_, _) => { foreach (var item in items) item.RefreshTheme(); };
        LogExpander.Expanding += (_, _) => DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, ScrollLogToEnd);

        Activated += (_, e) => foreground = e.WindowActivationState != WindowActivationState.Deactivated;
        AppWindow.Changed += (_, e) =>
        {
            if ((e.DidPositionChange || e.DidSizeChange) && AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Restored })
                normalBounds = new RectInt32(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
        };
        AppWindow.Closing += async (_, e) =>
        {
            if (cts == null || closing) return;
            e.Cancel = true;
            if (await Confirm("Close while OCR is running?", "The current batch will be cancelled. Originals are not changed.", "Close")) { closing = true; cts?.Cancel(); Close(); }
        };
        Closed += (_, _) => { cts?.Cancel(); SaveSettings(); taskbar.Clear(); };

        LoadSettings();
        ModeHint.Text = ModeHints[Math.Max(0, Mode.SelectedIndex)];
        UpdateOutputControls();
        UpdateQueueState();
        AddPaths(Environment.GetCommandLineArgs().Skip(1).Where(a => File.Exists(a) && IsPdf(a)).Select(Path.GetFullPath));
    }

    /// <summary>Brings the window forward, for example when its notification is clicked.</summary>
    public void BringToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } p) p.Restore();
        Activate();
    }

    // ---- Queue -------------------------------------------------------------------------------

    static bool IsPdf(string path) => Path.GetExtension(path).Equals(".pdf", StringComparison.OrdinalIgnoreCase);
    static bool SamePath(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
    static string Plural(int n, string word) => $"{n} {word}{(n == 1 ? "" : "s")}";

    int AddPaths(IEnumerable<string> paths)
    {
        var added = new List<QueueItem>();
        foreach (var path in paths)
        {
            if (items.Any(i => SamePath(i.Path, path)) || added.Any(i => SamePath(i.Path, path))) continue;
            var item = new QueueItem(path);
            items.Add(item);
            added.Add(item);
        }
        if (added.Count > 0) { HideNotice(); _ = CountPagesAsync(added); }
        return added.Count;
    }

    async Task CountPagesAsync(List<QueueItem> added)
    {
        foreach (var item in added)
        {
            var count = await Task.Run(() => PdfOcr.CountPages(item.Path));
            if (item.PageCount == null) item.SetPageCount(count);
        }
    }

    /// The next unused backup name (.bak, .bak2, .bak3, ...), so an earlier backup is never overwritten.
    static string FreeBackupName(string path)
    {
        var backup = path + ".bak";
        for (int n = 2; File.Exists(backup); n++) backup = path + ".bak" + n;
        return backup;
    }

    static Task<string[]> FindPdfs(string folder) => Task.Run(() => Directory
        .EnumerateFiles(folder, "*.pdf", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, MatchCasing = MatchCasing.CaseInsensitive })
        .Order(StringComparer.OrdinalIgnoreCase).ToArray());

    void UpdateQueueState()
    {
        int pending = items.Count(i => i.IsPending), done = items.Count - pending;
        bool idle = cts == null;
        EmptyState.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        QueueCount.Text = items.Count == 0 ? "" : Plural(items.Count, "PDF");
        ClearButton.IsEnabled = idle && items.Count > 0;
        RemoveButton.IsEnabled = idle && QueueList.SelectedItems.Count > 0;
        if (idle)
        {
            RunButton.IsEnabled = pending > 0;
            FooterStatus.Text = items.Count == 0 ? "Add PDFs to get started."
                : pending == 0 ? "Everything in the queue is done."
                : Plural(pending, "PDF") + " ready to OCR" + (done > 0 ? $" · {done} done" : "");
        }
        UpdateOutputHint();
    }

    void RemoveSelected() { foreach (var item in QueueList.SelectedItems.Cast<QueueItem>().ToList()) items.Remove(item); }
    void Remove_Click(object sender, RoutedEventArgs e) => RemoveSelected();
    void ClearFinished_Click(object sender, RoutedEventArgs e) { foreach (var item in items.Where(i => i.IsDone).ToList()) items.Remove(item); HideNotice(); }
    void ClearAll_Click(object sender, RoutedEventArgs e) { items.Clear(); HideNotice(); }

    void InitPicker(object picker) => WinRT.Interop.InitializeWithWindow.Initialize(picker, hwnd);

    async void AddFiles_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker(); InitPicker(picker); picker.FileTypeFilter.Add(".pdf");
            AddPaths((await picker.PickMultipleFilesAsync()).Select(f => f.Path));
        }
        catch (Exception ex) { ShowError("Couldn't add files", ex.Message); }
    }

    async void AddFolder_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var folder = await PickFolder();
            if (folder == null) return;
            var found = await FindPdfs(folder);
            if (found.Length == 0) ShowNotice(InfoBarSeverity.Informational, "No PDFs found", $"There are no PDFs in {folder} or its subfolders.");
            else AddPaths(found);
        }
        catch (Exception ex) { ShowError("Couldn't add the folder", ex.Message); }
    }

    async void PastePaths_Click(object sender, RoutedEventArgs e)
    {
        var entry = new TextBox { AcceptsReturn = true, MinHeight = 120, PlaceholderText = "One PDF path per line", TextWrapping = TextWrapping.NoWrap };
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = "Add PDF paths", Content = entry, PrimaryButtonText = "Add", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        try
        {
            var paths = entry.Text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries).Select(p => p.Trim().Trim('"')).Where(p => p.Length > 0).Select(Path.GetFullPath).ToArray();
            var bad = paths.Where(p => !File.Exists(p) || !IsPdf(p)).ToArray();
            AddPaths(paths.Except(bad));
            if (bad.Length > 0) ShowError("Some paths weren't added", "These aren't existing PDF files: " + string.Join(", ", bad.Take(3).Select(Path.GetFileName)) + (bad.Length > 3 ? $" and {bad.Length - 3} more" : ""));
        }
        catch (Exception ex) { ShowError("Couldn't add the paths", ex.Message); }
    }

    void AddFiles_Invoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs e)
    {
        e.Handled = true;
        if (cts == null) AddFiles_Click(sender, new RoutedEventArgs());
    }

    void Root_DragOver(object sender, DragEventArgs e)
    {
        if (cts != null || !e.DataView.Contains(StandardDataFormats.StorageItems)) { e.AcceptedOperation = DataPackageOperation.None; return; }
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = "Add to queue";
        DropOverlay.Visibility = Visibility.Visible;
    }

    async void Root_Drop(object sender, DragEventArgs e)
    {
        DropOverlay.Visibility = Visibility.Collapsed;
        if (cts != null || !e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        IReadOnlyList<IStorageItem> dropped;
        var deferral = e.GetDeferral();
        try { dropped = await e.DataView.GetStorageItemsAsync(); }
        catch (Exception ex) { ShowError("Couldn't add the dropped items", ex.Message); return; }
        finally { deferral.Complete(); }
        try
        {
            var paths = new List<string>();
            foreach (var item in dropped)
            {
                if (item is StorageFolder folder) paths.AddRange(await FindPdfs(folder.Path));
                else if (IsPdf(item.Path)) paths.Add(item.Path);
            }
            if (paths.Count == 0) ShowNotice(InfoBarSeverity.Informational, "No PDFs found", "Only PDF files, and folders that contain them, can be added.");
            else AddPaths(paths);
        }
        catch (Exception ex) { ShowError("Couldn't add the dropped items", ex.Message); }
    }

    // ---- Output settings ---------------------------------------------------------------------

    async Task<string?> PickFolder() { var p = new FolderPicker(); InitPicker(p); p.FileTypeFilter.Add("*"); return (await p.PickSingleFolderAsync())?.Path; }

    async void BrowseOutput_Click(object sender, RoutedEventArgs e)
    {
        try { var folder = await PickFolder(); if (folder != null) OutputFolder.Text = folder; }
        catch (Exception ex) { ShowError("Couldn't choose the folder", ex.Message); }
    }

    void UpdateOutputControls()
    {
        int choice = OutputChoice.SelectedIndex;
        FolderPanel.Visibility = choice == ToFolder ? Visibility.Visible : Visibility.Collapsed;
        Suffix.Visibility = choice == ReplaceOriginal ? Visibility.Collapsed : Visibility.Visible;
        Backup.Visibility = choice == ReplaceOriginal ? Visibility.Visible : Visibility.Collapsed;
        UpdateOutputHint();
    }

    void UpdateOutputHint()
    {
        string example = items.FirstOrDefault()?.Name ?? "scan.pdf";
        string renamed = Path.GetFileNameWithoutExtension(example) + Suffix.Text.Trim() + ".pdf";
        OutputHint.Text = OutputChoice.SelectedIndex switch
        {
            ToFolder => string.IsNullOrWhiteSpace(OutputFolder.Text) ? "Choose where to save the OCR'd PDFs." : $"{example} is saved as {renamed} in the folder above.",
            ReplaceOriginal => "Originals are replaced only after you confirm each batch. " + (Backup.IsChecked == true ? $"The original is kept as {example}.bak." : "Without a backup, the originals can't be recovered."),
            _ => string.IsNullOrWhiteSpace(Suffix.Text) ? "Add a suffix so the original isn't overwritten." : $"{example} is saved as {renamed} in the same folder.",
        };
    }

    // ---- Running -----------------------------------------------------------------------------

    void Run_Invoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs e)
    {
        e.Handled = true;
        if (RunButton.IsEnabled && RunButton.Visibility == Visibility.Visible) Run_Click(sender, new RoutedEventArgs());
    }

    void Cancel_Click(object sender, RoutedEventArgs e)
    {
        cts?.Cancel();
        CancelButton.IsEnabled = false;
        FooterStatus.Text = "Cancelling…";
    }

    async void Run_Click(object sender, RoutedEventArgs e)
    {
        if (cts != null) return;
        HideNotice();
        var pending = items.Where(i => i.IsPending).ToList();
        if (pending.Count == 0) return;

        int choice = OutputChoice.SelectedIndex;
        string suffix = Suffix.Text.Trim(), folder = OutputFolder.Text.Trim();
        bool replace = choice == ReplaceOriginal, keepBackup = Backup.IsChecked == true;
        if (!replace && suffix.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) { ShowError("Can't start", "The filename suffix contains characters that can't be used in filenames."); return; }
        if (choice == Beside && suffix.Length == 0) { ShowError("Can't start", "Add a filename suffix so the originals aren't overwritten, or choose Replace the original."); return; }
        if (choice == ToFolder && folder.Length == 0) { ShowError("Can't start", "Choose an output folder, or save next to the originals."); return; }
        if (replace && !await Confirm("Replace original PDFs?",
                $"{Plural(pending.Count, "PDF")} will be replaced by the OCR'd version. " + (keepBackup ? "Each original is kept as a .bak file." : "No backups will be kept.") + " Failed or cancelled files are left untouched.",
                "Replace")) return;

        var options = new OcrOptions { Mode = (TextMode)Mode.SelectedIndex, Deskew = DeskewSwitch.IsOn, AutoRotate = RotateSwitch.IsOn };
        cts = new CancellationTokenSource();
        var token = cts.Token;
        lastFolder = null;
        SetRunning(true);
        SaveSettings();
        foreach (var item in pending) item.Reset();

        var log = new LogProgress(Append);
        var targets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        int succeeded = 0, failed = 0, completed = 0;
        for (int n = 0; n < pending.Count && !token.IsCancellationRequested; n++)
        {
            var item = pending[n];
            int index = n;
            FooterStatus.Text = $"Processing {index + 1} of {pending.Count}: {item.Name}";
            SetOverall(index, 0, pending.Count);
            string? temporary = null;
            try
            {
                string output = replace ? item.Path : Path.GetFullPath(Path.Combine(choice == ToFolder ? folder : item.Folder, Path.GetFileNameWithoutExtension(item.Path) + suffix + ".pdf"));
                if (!File.Exists(item.Path)) throw new IOException("The file no longer exists.");
                if (!targets.Add(output)) throw new IOException("Another PDF in this batch has the same output name. Use separate batches or output folders.");
                if (!replace && (items.Any(i => SamePath(i.Path, output)) || File.Exists(output))) throw new IOException($"{Path.GetFileName(output)} already exists. Move or rename it, or change the suffix.");

                item.Start();
                Directory.CreateDirectory(Path.GetDirectoryName(output)!);
                temporary = Path.Combine(Path.GetDirectoryName(output)!, ".legible-" + Guid.NewGuid().ToString("N") + ".pdf");
                Append("\n=== " + item.Name + " ===");
                var pages = new Progress<OcrProgress>(p => { item.Report(p); if (item.IsWorking) SetOverall(index, item.Fraction, pending.Count); });
                var result = await PdfOcr.ProcessAsync(item.Path, temporary, options, log, token, pages);
                if (!File.Exists(temporary) || new FileInfo(temporary).Length == 0) throw new IOException("No output PDF was produced.");
                if (replace) File.Replace(temporary, output, keepBackup ? FreeBackupName(output) : null);
                else File.Move(temporary, output, overwrite: false);
                item.Complete(output, result);
                succeeded++;
                lastFolder = Path.GetDirectoryName(output);
                Append("Saved: " + output);
            }
            catch (Exception ex) when (token.IsCancellationRequested || ex is OperationCanceledException)
            {
                item.Cancel();
                break;
            }
            catch (Exception ex)
            {
                string message = ex is OcrException ? ex.Message : ex.GetBaseException().Message;
                item.Fail(message);
                failed++;
                Append($"FAILED: {item.Name}: {message}");
            }
            finally
            {
                try { if (temporary != null && File.Exists(temporary)) File.Delete(temporary); }
                catch (Exception ex) { Append("Temporary file cleanup: " + ex.Message); }
            }
            completed++;
        }

        bool cancelled = token.IsCancellationRequested;
        if (cancelled) foreach (var item in pending.Where(i => i.State == ItemState.Waiting)) item.Cancel();
        int notRun = pending.Count(i => i.State == ItemState.Cancelled);
        cts.Dispose();
        cts = null;
        SetRunning(false);
        UpdateQueueState();

        var parts = new List<string> { $"{succeeded} done" };
        if (failed > 0) parts.Add($"{failed} failed");
        if (notRun > 0) parts.Add($"{notRun} cancelled");
        string summary = string.Join(", ", parts) + ".";
        string title = cancelled ? "Cancelled" : failed > 0 ? "Finished with errors" : "Finished";
        FooterStatus.Text = $"{title}: {summary}";
        Append(FooterStatus.Text);
        var folderToOpen = lastFolder;
        ShowNotice(cancelled || failed > 0 ? InfoBarSeverity.Warning : InfoBarSeverity.Success, title, summary,
            folderToOpen == null ? null : ("Open output folder", () => Launch(folderToOpen)));
        if (!foreground && !closing) Notify(title, summary);
    }

    void SetRunning(bool running)
    {
        SettingsScroll.IsEnabled = !running;
        AddButton.IsEnabled = EmptyAddFiles.IsEnabled = EmptyAddFolder.IsEnabled = !running;
        RemoveButton.IsEnabled = !running && QueueList.SelectedItems.Count > 0;
        ClearButton.IsEnabled = !running && items.Count > 0;
        RunButton.Visibility = running ? Visibility.Collapsed : Visibility.Visible;
        CancelButton.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        CancelButton.IsEnabled = true;
        OverallProgress.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        OverallProgress.Value = 0;
        if (running) taskbar.SetValue(0); else taskbar.Clear();
    }

    void SetOverall(int index, double fraction, int total)
    {
        double value = (index + Math.Clamp(fraction, 0, 1)) / total;
        OverallProgress.Value = value * 100;
        taskbar.SetValue(value);
    }

    static void Launch(string path) { try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose(); } catch (Exception) { } }

    static void Notify(string title, string body)
    {
        if (!App.NotificationsReady) return;
        try { AppNotificationManager.Default.Show(new AppNotificationBuilder().AddText("Legible: " + title).AddText(body).BuildNotification()); }
        catch (Exception) { /* notifications are optional */ }
    }

    // ---- Messages ----------------------------------------------------------------------------

    void ShowNotice(InfoBarSeverity severity, string title, string message, (string Text, Action Click)? action = null)
    {
        Notice.Severity = severity;
        Notice.Title = title;
        Notice.Message = message;
        if (action is { } a)
        {
            var button = new Button { Content = a.Text };
            button.Click += (_, _) => a.Click();
            Notice.ActionButton = button;
        }
        else Notice.ActionButton = null;
        Notice.IsOpen = true;
    }

    void ShowError(string title, string message) => ShowNotice(InfoBarSeverity.Error, title, message);
    void HideNotice() => Notice.IsOpen = false;

    async Task<bool> Confirm(string title, string message, string confirm) =>
        await new ContentDialog { XamlRoot = Root.XamlRoot, Title = title, Content = message, PrimaryButtonText = confirm, CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close }.ShowAsync() == ContentDialogResult.Primary;

    // ---- Log ---------------------------------------------------------------------------------

    sealed class LogProgress(Action<string> write) : IProgress<string> { public void Report(string value) => write(value); }

    void Append(string text) => DispatcherQueue.TryEnqueue(() =>
    {
        // Batch lines and flush at low priority; appending to the text per line is quadratic on big batches.
        logBuffer.Append(text).Append(Environment.NewLine);
        if (logFlushQueued) return;
        logFlushQueued = true;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            logFlushQueued = false;
            var combined = LogText.Text + logBuffer.ToString();
            logBuffer.Clear();
            LogText.Text = combined.Length > MaxLogChars ? combined[^MaxLogChars..] : combined;
            if (LogExpander.IsExpanded) ScrollLogToEnd();
        });
    });

    void ScrollLogToEnd() { LogScroll.UpdateLayout(); LogScroll.ChangeView(null, LogScroll.ScrollableHeight, null, disableAnimation: true); }
    void ClearLog_Click(object sender, RoutedEventArgs e) => LogText.Text = "";

    async void SaveLog_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileSavePicker { SuggestedFileName = "Legible log" }; InitPicker(picker);
            picker.FileTypeChoices.Add("Text", new List<string> { ".txt" });
            var file = await picker.PickSaveFileAsync();
            if (file != null) await File.WriteAllTextAsync(file.Path, LogText.Text);
        }
        catch (Exception ex) { ShowError("Couldn't save the log", ex.Message); }
    }

    // ---- Settings and window placement -------------------------------------------------------

    [DllImport("user32.dll")] static extern uint GetDpiForWindow(nint hwnd);
    int Scale(int dip) => (int)Math.Round(dip * GetDpiForWindow(hwnd) / 96.0);

    void LoadSettings()
    {
        bool placed = false;
        try
        {
            // Fall back to settings from the earlier OCRmyPDF front end so existing users keep their choices.
            var path = new[] { config, Path.Combine(AppData, "OCRmyPDF WinUI", "settings.json"), Path.Combine(AppData, "OCRmyPDF GUI", "settings.json") }.FirstOrDefault(File.Exists);
            if (path != null)
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(path));
                var s = doc.RootElement;
                string Text(string key, string fallback) => s.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : fallback;
                bool Bool(string key, bool fallback) => s.TryGetProperty(key, out var v) && v.ValueKind is JsonValueKind.True or JsonValueKind.False ? v.GetBoolean() : fallback;

                OutputFolder.Text = Text("output_dir", "");
                Suffix.Text = Text("suffix", "_ocr");
                // Replace is never restored, so the app always starts in a non-destructive mode.
                OutputChoice.SelectedIndex = Text("output_mode", OutputFolder.Text.Length > 0 ? "folder" : "beside") == "folder" ? ToFolder : Beside;
                Mode.SelectedIndex = Math.Max(0, Array.IndexOf(ModeKeys, Text("mode", "skip-text")));
                DeskewSwitch.IsOn = Bool("deskew", true);
                RotateSwitch.IsOn = Bool("rotate", true);
                Backup.IsChecked = Bool("keep_backup", true);

                if (s.TryGetProperty("window", out var w) && w.ValueKind == JsonValueKind.Object)
                {
                    var rect = new RectInt32(w.GetProperty("x").GetInt32(), w.GetProperty("y").GetInt32(), w.GetProperty("width").GetInt32(), w.GetProperty("height").GetInt32());
                    // Only restore onto a display that is still connected.
                    if (rect.Width > 200 && rect.Height > 200 && DisplayArea.GetFromRect(rect, DisplayAreaFallback.None) is not null)
                    {
                        AppWindow.MoveAndResize(rect);
                        normalBounds = rect;
                        placed = true;
                        if (Bool("maximized", false) && AppWindow.Presenter is OverlappedPresenter p) p.Maximize();
                    }
                }
            }
        }
        catch (Exception ex) { Append("Settings: using defaults. " + ex.Message); }

        if (!placed)
        {
            var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
            int width = Math.Min(Scale(DefaultWidth), area.Width), height = Math.Min(Scale(DefaultHeight), area.Height);
            AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
        }
    }

    void SaveSettings()
    {
        try
        {
            var settings = new JsonObject
            {
                ["output_dir"] = OutputFolder.Text,
                ["output_mode"] = OutputChoice.SelectedIndex == ToFolder ? "folder" : "beside",
                ["suffix"] = Suffix.Text,
                ["mode"] = ModeKeys[Math.Max(0, Mode.SelectedIndex)],
                ["deskew"] = DeskewSwitch.IsOn,
                ["rotate"] = RotateSwitch.IsOn,
                ["keep_backup"] = Backup.IsChecked == true,
                ["maximized"] = AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Maximized },
            };
            if (normalBounds is { } b) settings["window"] = new JsonObject { ["x"] = b.X, ["y"] = b.Y, ["width"] = b.Width, ["height"] = b.Height };
            Directory.CreateDirectory(Path.GetDirectoryName(config)!);
            File.WriteAllText(config, settings.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        }
        catch (Exception ex) { Append("Could not save settings: " + ex.Message); }
    }

    // ---- Taskbar progress --------------------------------------------------------------------

    sealed class Taskbar
    {
        readonly ITaskbarList3? list;
        readonly nint hwnd;

        public Taskbar(nint hwnd)
        {
            this.hwnd = hwnd;
            try { list = (ITaskbarList3)new TaskbarListClass(); list.HrInit(); }
            catch (Exception) { list = null; }
        }

        public void SetValue(double fraction)
        {
            try { list?.SetProgressState(hwnd, 2 /* normal */); list?.SetProgressValue(hwnd, (ulong)(Math.Clamp(fraction, 0, 1) * 1000), 1000); }
            catch (Exception) { }
        }

        public void Clear() { try { list?.SetProgressState(hwnd, 0 /* none */); } catch (Exception) { } }

        [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface ITaskbarList3
        {
            void HrInit();
            void AddTab(nint hwnd);
            void DeleteTab(nint hwnd);
            void ActivateTab(nint hwnd);
            void SetActiveAlt(nint hwnd);
            void MarkFullscreenWindow(nint hwnd, [MarshalAs(UnmanagedType.Bool)] bool fullscreen);
            void SetProgressValue(nint hwnd, ulong completed, ulong total);
            void SetProgressState(nint hwnd, int flags);
        }

        [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
        class TaskbarListClass { }
    }
}
