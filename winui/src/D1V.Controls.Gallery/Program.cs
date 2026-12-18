using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace D1V.Controls.Gallery;

/// <summary>Command line: --screenshot &lt;dir&gt;, --perf &lt;file&gt;, --page &lt;id&gt;, --lang &lt;tag&gt;, --theme light|dark.</summary>
public sealed record GalleryOptions(string? ScreenshotDirectory, string? PerfFile, string? Page, string? Language, ElementTheme Theme)
{
    public bool Automated => ScreenshotDirectory is not null || PerfFile is not null;

    public static GalleryOptions Parse(string[] args)
    {
        string? Value(string name)
        {
            var i = Array.FindIndex(args, a => string.Equals(a, name, StringComparison.OrdinalIgnoreCase));
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
        }
        var theme = Value("--theme")?.ToLowerInvariant() switch
        {
            "light" => ElementTheme.Light,
            "dark" => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
        return new GalleryOptions(Value("--screenshot"), Value("--perf"), Value("--page"), Value("--lang"), theme);
    }
}

internal static class GalleryLog
{
    public static string? Path { get; set; }

    public static void Write(string line)
    {
        System.Diagnostics.Debug.WriteLine(line);
        if (Path is null) return;
        try { File.AppendAllText(Path, $"{DateTime.Now:HH:mm:ss.fff} {line}{Environment.NewLine}"); } catch { }
    }
}

public static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        var options = GalleryOptions.Parse(args);
        if (options.ScreenshotDirectory is { } dir)
        {
            Directory.CreateDirectory(dir);
            GalleryLog.Path = System.IO.Path.Combine(dir, "gallery.log");
        }
        else if (options.PerfFile is { } perf)
        {
            GalleryLog.Path = perf + ".log";
        }
        // Screenshots and perf runs are in English unless a language is given; interactive runs follow Windows.
        if (options.Language is { } language) Strings.Language = language;
        else if (options.Automated) Strings.Language = "en-US";
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(callback =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App(options);
        });
    }
}
