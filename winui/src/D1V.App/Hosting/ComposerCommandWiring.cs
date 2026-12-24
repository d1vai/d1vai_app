using System.Runtime.InteropServices;
using System.Text;
using D1V.Core.Composer;
using D1V.Core.Localization;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;

namespace D1V.App.Hosting;

/// <summary>
/// Assigns the platform side of the composer's built-in commands on <see cref="ComposerCenter"/>:
/// <c>/copy</c> (clipboard), <c>/export</c> (Save dialog) and <c>/new</c> (New Session page). Core
/// decides what each command does; this only performs it, in the window that owns the session's composer.
/// <see cref="WorkbenchHost"/> calls <see cref="Attach"/> once, and each composer calls <see cref="NoteOwner"/>.
/// </summary>
public static class ComposerCommandWiring
{
    // The window whose composer last showed each session (a session shown in two windows answers for the latest).
    private static readonly Dictionary<string, WeakReference<IShellContext>> Owners = new(StringComparer.Ordinal);

    /// <summary>Records the window whose composer shows <paramref name="sessionId"/>. UI thread only.</summary>
    public static void NoteOwner(string sessionId, IShellContext window) => Owners[sessionId] = new WeakReference<IShellContext>(window);

    /// <summary>Assigns all three handlers. Call once, on the UI thread, where the app builds its workbench.</summary>
    public static void Attach(ComposerCenter center)
    {
        center.CopyHandler = (_, text) => CopyToClipboard(text);
        center.ExportHandler = (sessionId, text, fileName) => SaveAsync(OwnerOf(sessionId), text, fileName);
        center.NewSessionHandler = (sessionId, folder) =>
            OwnerOf(sessionId).ShowNewSession(WorkbenchHost.MarkInternal(new NewSessionRequest(folder)));
    }

    /// <summary>
    /// The window of a session's composer; when none is known (the composer was not built by a view
    /// yet), the main window. Throws when there is no window at all.
    /// </summary>
    private static IShellContext OwnerOf(string sessionId)
    {
        if (Owners.TryGetValue(sessionId, out var reference) && reference.TryGetTarget(out var window)) return window;
        if (App.Current?.MainWindow is IShellContext main) return main;
        throw new InvalidOperationException(L.T("No window is open to show this."));
    }

    /// <summary>
    /// Puts the text on the clipboard. The clipboard is often locked by another app for a moment, so it
    /// is tried a few times; when it stays busy the caller is told so.
    /// </summary>
    private static void CopyToClipboard(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                Clipboard.SetContent(package);
                Clipboard.Flush();
                return;
            }
            catch (COMException) when (attempt < 3)
            {
                Thread.Sleep(50);
            }
            catch (COMException)
            {
                throw new InvalidOperationException(L.T("The clipboard is in use by another app. Try again."));
            }
        }
    }

    /// <summary>Shows the Save dialog parented to <paramref name="window"/>; false when the user cancelled it.</summary>
    private static async Task<bool> SaveAsync(IShellContext window, string text, string fileName)
    {
        var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) };
        picker.FileTypeChoices.Add("Markdown", [".md"]);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window.WindowHandle);
        var file = await picker.PickSaveFileAsync();
        if (file is null) return false;
        if (string.IsNullOrEmpty(file.Path)) throw new InvalidOperationException(L.T("The file could not be saved to this location."));
        await File.WriteAllTextAsync(file.Path, text, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        return true;
    }
}
