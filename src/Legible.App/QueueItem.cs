using System.ComponentModel;
using System.Diagnostics;
using Legible.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace Legible;

public enum ItemState { Waiting, Working, Done, Failed, Cancelled }

/// <summary>One PDF in the queue and its status, shown as a row in the queue list.</summary>
public sealed partial class QueueItem(string path) : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    public string Path { get; } = path;
    public string Name { get; } = System.IO.Path.GetFileName(path);
    public string Folder { get; } = System.IO.Path.GetDirectoryName(path) ?? "";
    public int? PageCount { get; private set; }
    public string Details => PageCount is int n ? $"{n} page{(n == 1 ? "" : "s")} · {Folder}" : Folder;

    public ItemState State { get; private set; } = ItemState.Waiting;
    public string StatusText { get; private set; } = "Waiting";
    public string? OutputPath { get; private set; }
    public double Progress { get; private set; }
    public bool Indeterminate { get; private set; }
    public bool IsWorking => State == ItemState.Working;
    public bool IsDone => State == ItemState.Done;
    public bool IsPending => State != ItemState.Done;
    /// <summary>Share of this file's OCR that is finished, 0 to 1.</summary>
    public double Fraction => State == ItemState.Done ? 1 : Progress / 100;

    public string StatusGlyph => State switch
    {
        ItemState.Working => "",
        ItemState.Done => "",
        ItemState.Failed => "",
        ItemState.Cancelled => "",
        _ => "",
    };

    public Brush StatusBrush => (Brush)Application.Current.Resources[State switch
    {
        ItemState.Working => "AccentTextFillColorPrimaryBrush",
        ItemState.Done => "SystemFillColorSuccessBrush",
        ItemState.Failed => "SystemFillColorCriticalBrush",
        ItemState.Cancelled => "SystemFillColorCautionBrush",
        _ => "TextFillColorSecondaryBrush",
    }];

    int pagesDone;

    public void SetPageCount(int? count) { PageCount = count; Changed(); }

    public void Start() => Set(ItemState.Working, "Starting…", 0, indeterminate: true);

    public void Report(OcrProgress p)
    {
        if (State != ItemState.Working) return; // a late report after the file finished
        PageCount = p.PageCount;
        pagesDone = Math.Max(pagesDone, p.PagesDone);
        if (p.PagesToOcr == 0) Set(ItemState.Working, "No pages need OCR", 0, indeterminate: true);
        else if (pagesDone >= p.PagesToOcr) Set(ItemState.Working, "Saving…", 100, indeterminate: false);
        else Set(ItemState.Working, $"Page {pagesDone + 1} of {p.PagesToOcr}", 100.0 * pagesDone / p.PagesToOcr, indeterminate: false);
    }

    public void Complete(string output, OcrResult result)
    {
        OutputPath = output;
        PageCount = result.PageCount;
        Set(ItemState.Done, result.OcrPages == 0 ? "Done · no pages needed OCR" : $"Done · {result.OcrPages} page{(result.OcrPages == 1 ? "" : "s")} OCR'd", 100, false);
    }

    public void Fail(string message) => Set(ItemState.Failed, "Failed: " + message, 0, false);
    public void Cancel() => Set(ItemState.Cancelled, "Cancelled", 0, false);
    public void Reset() { if (State != ItemState.Done) Set(ItemState.Waiting, "Waiting", 0, false); }
    public void RefreshTheme() => Changed();

    public void Open() { if (OutputPath != null) Launch(new ProcessStartInfo(OutputPath) { UseShellExecute = true }); }
    public void ShowInFolder() { if (OutputPath != null) Launch(new ProcessStartInfo("explorer.exe", $"/select,\"{OutputPath}\"")); }
    public void ShowOriginal() => Launch(new ProcessStartInfo("explorer.exe", $"/select,\"{Path}\""));

    static void Launch(ProcessStartInfo info) { try { Process.Start(info)?.Dispose(); } catch (Exception) { /* no app for PDFs, or the file moved */ } }

    void Set(ItemState state, string text, double progress, bool indeterminate)
    {
        if (state == ItemState.Waiting || state == ItemState.Working && State != ItemState.Working) pagesDone = 0;
        State = state; StatusText = text; Progress = progress; Indeterminate = indeterminate;
        Changed();
    }

    // An empty name tells x:Bind that every property changed.
    void Changed() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(string.Empty));
}
