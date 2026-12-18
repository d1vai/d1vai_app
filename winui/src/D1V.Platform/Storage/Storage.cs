using D1V.Platform.Native;
using Microsoft.Win32;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;

namespace D1V.Platform.Storage;

// MARK: - Folder hints

public enum FolderHint
{
    /// <summary>The path is long and Win32 long paths are off: tools such as git or npm may fail deep inside it.</summary>
    LongPathsDisabled,
    /// <summary>A Dev Drive exists but this folder is not on it; builds there are faster (Defender performance mode).</summary>
    DevDriveAvailable,
    /// <summary>The folder is on a network share.</summary>
    NetworkLocation,
}

public sealed record VolumeFacts(string? FileSystem, bool IsDevDrive, bool IsNetwork);

/// <summary>Gentle hints about a folder a session is about to use. Never blocks anything.</summary>
public interface IFolderAdvisor
{
    IReadOnlyList<FolderHint> Analyze(string folder);
}

public sealed class FolderAdvisor : IFolderAdvisor
{
    /// <summary>Paths longer than this leave little room for nested build output under MAX_PATH (260).</summary>
    public const int LongPathThreshold = 160;

    private readonly Func<bool> _longPathsEnabled;
    private readonly Func<string, VolumeFacts?> _volume;
    private readonly Func<bool> _anyDevDrive;

    public FolderAdvisor(Func<bool>? longPathsEnabled = null, Func<string, VolumeFacts?>? volume = null, Func<bool>? anyDevDrive = null)
    {
        _longPathsEnabled = longPathsEnabled ?? LongPathsEnabled;
        _volume = volume ?? QueryVolume;
        _anyDevDrive = anyDevDrive ?? AnyDevDrive;
    }

    public IReadOnlyList<FolderHint> Analyze(string folder) => Decide(folder, _longPathsEnabled(), _volume(folder), _anyDevDrive);

    /// <summary>The decision, separate from the system queries so it can be tested.</summary>
    public static IReadOnlyList<FolderHint> Decide(string folder, bool longPathsEnabled, VolumeFacts? volume, Func<bool> anyDevDrive)
    {
        var hints = new List<FolderHint>();
        if (folder.StartsWith(@"\\", StringComparison.Ordinal) || volume?.IsNetwork == true) hints.Add(FolderHint.NetworkLocation);
        if (!longPathsEnabled && folder.Length > LongPathThreshold) hints.Add(FolderHint.LongPathsDisabled);
        if (volume is { IsDevDrive: false, IsNetwork: false } && anyDevDrive()) hints.Add(FolderHint.DevDriveAvailable);
        return hints;
    }

    public static bool LongPathsEnabled()
    {
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\FileSystem");
            return key?.GetValue("LongPathsEnabled") is int value && value != 0;
        }
        catch (Exception) { return false; }
    }

    public static VolumeFacts? QueryVolume(string folder)
    {
        try
        {
            var root = new char[260];
            if (!Win32.GetVolumePathNameW(folder, root, root.Length)) return null;
            var rootPath = new string(root).TrimEnd('\0');
            var fs = new char[64];
            if (!Win32.GetVolumeInformationW(rootPath, null, 0, out _, out _, out _, fs, fs.Length)) return null;
            var fileSystem = new string(fs).TrimEnd('\0');
            var isNetwork = new DriveInfo(rootPath).DriveType == DriveType.Network;
            return new VolumeFacts(fileSystem, fileSystem == "ReFS" && IsDevVolume(rootPath), isNetwork);
        }
        catch (Exception) { return null; }
    }

    /// <summary>FSCTL_QUERY_PERSISTENT_VOLUME_STATE on the volume root: the Dev Drive flag.</summary>
    private static bool IsDevVolume(string root)
    {
        using var handle = Win32.CreateFileW(root, 0, Win32.FILE_SHARE_READ | Win32.FILE_SHARE_WRITE | Win32.FILE_SHARE_DELETE, IntPtr.Zero,
            Win32.OPEN_EXISTING, Win32.FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero);
        if (handle.IsInvalid) return false;
        var input = new Win32.FILE_FS_PERSISTENT_VOLUME_INFORMATION { Version = 1, FlagMask = Win32.PERSISTENT_VOLUME_STATE_DEV_VOLUME };
        if (!Win32.DeviceIoControl(handle, Win32.FSCTL_QUERY_PERSISTENT_VOLUME_STATE, ref input, 16, out var output, 16, out _, IntPtr.Zero)) return false;
        return (output.VolumeFlags & Win32.PERSISTENT_VOLUME_STATE_DEV_VOLUME) != 0;
    }

    private static bool AnyDevDrive()
    {
        try
        {
            return DriveInfo.GetDrives().Any(d => d.IsReady && d.DriveType == DriveType.Fixed && d.DriveFormat == "ReFS" && IsDevVolume(d.RootDirectory.FullName));
        }
        catch (Exception) { return false; }
    }
}

// MARK: - Drops and paste

/// <summary>What was dropped or pasted: files and folders, images (saved as PNG files), text.</summary>
public sealed record DropPayload(IReadOnlyList<string> Files, IReadOnlyList<string> Folders, IReadOnlyList<string> Images, string? Text)
{
    public static DropPayload Empty { get; } = new([], [], [], null);
    public bool IsEmpty => Files.Count == 0 && Folders.Count == 0 && Images.Count == 0 && string.IsNullOrEmpty(Text);
}

/// <summary>
/// Reads drag-and-drop and clipboard data for the composer (the composer UI is the workbench's;
/// it calls this from its DragOver/Drop and paste handlers). Pasted bitmaps are written to
/// <c>%LOCALAPPDATA%\D1V\attachments</c> so they can be attached as files.
/// </summary>
public interface IDropService
{
    bool CanAccept(DataPackageView data);
    Task<DropPayload> ReadAsync(DataPackageView data);
    Task<DropPayload> ReadClipboardAsync();
}

public sealed class DropService : IDropService
{
    private readonly string _attachmentDirectory;

    public DropService(string attachmentDirectory) => _attachmentDirectory = attachmentDirectory;

    public bool CanAccept(DataPackageView data) =>
        data.Contains(StandardDataFormats.StorageItems) || data.Contains(StandardDataFormats.Bitmap) || data.Contains(StandardDataFormats.Text);

    public Task<DropPayload> ReadClipboardAsync() => ReadAsync(Clipboard.GetContent());

    public async Task<DropPayload> ReadAsync(DataPackageView data)
    {
        var files = new List<string>();
        var folders = new List<string>();
        var images = new List<string>();
        string? text = null;
        if (data.Contains(StandardDataFormats.StorageItems))
        {
            foreach (var item in await data.GetStorageItemsAsync())
            {
                if (string.IsNullOrEmpty(item.Path)) continue; // virtual items (e.g. from a zip) have no path
                if (item.IsOfType(StorageItemTypes.Folder)) folders.Add(item.Path);
                else files.Add(item.Path);
            }
        }
        if (data.Contains(StandardDataFormats.Bitmap))
        {
            var reference = await data.GetBitmapAsync();
            using var stream = await reference.OpenReadAsync();
            images.Add(await SaveImageAsync(stream, stream.ContentType));
        }
        if (data.Contains(StandardDataFormats.Text)) text = await data.GetTextAsync();
        return new DropPayload(files, folders, images, text);
    }

    private async Task<string> SaveImageAsync(IRandomAccessStream stream, string? contentType)
    {
        Directory.CreateDirectory(_attachmentDirectory);
        var extension = contentType switch { "image/jpeg" => ".jpg", "image/gif" => ".gif", "image/bmp" => ".bmp", _ => ".png" };
        var path = Path.Combine(_attachmentDirectory, $"pasted-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid().ToString("N")[..6]}{extension}");
        await using var file = File.Create(path);
        await stream.AsStreamForRead().CopyToAsync(file);
        return path;
    }
}

// MARK: - Pickers

public interface IFilePickerService
{
    Task<string?> PickFolderAsync(IntPtr window);
    Task<IReadOnlyList<string>> PickFilesAsync(IntPtr window);
}

/// <summary>The system pickers, parented to a window (InitializeWithWindow, as desktop apps must).</summary>
public sealed class FilePickerService : IFilePickerService
{
    public async Task<string?> PickFolderAsync(IntPtr window)
    {
        var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, ViewMode = PickerViewMode.List };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window);
        var folder = await picker.PickSingleFolderAsync();
        return folder?.Path;
    }

    public async Task<IReadOnlyList<string>> PickFilesAsync(IntPtr window)
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, ViewMode = PickerViewMode.List };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window);
        var files = await picker.PickMultipleFilesAsync();
        return files?.Select(f => f.Path).Where(p => !string.IsNullOrEmpty(p)).ToList() ?? [];
    }
}
