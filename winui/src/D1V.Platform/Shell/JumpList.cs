using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using D1V.Platform.Activation;

namespace D1V.Platform.Shell;

/// <summary>A session as the shell integrations (jump list, tray) see it.</summary>
public sealed record RecentSession(string Id, string Title, string? Emoji, string Folder, DateTimeOffset UpdatedAt);

/// <summary>One jump list entry: it relaunches the app with <see cref="Arguments"/>.</summary>
public sealed record JumpListEntry(string Title, string Arguments, string? Description, int IconIndex = 0);

public sealed record JumpListContent(string RecentCategory, IReadOnlyList<JumpListEntry> Recent, IReadOnlyList<JumpListEntry> Tasks);

/// <summary>Builds the jump list from the sessions. Pure.</summary>
public static class JumpListModel
{
    public const int MaxRecent = 8;

    public static JumpListContent Build(IEnumerable<RecentSession> sessions, string recentCategory, string newSessionTitle,
        string backgroundTasksTitle, int maxRecent = MaxRecent)
    {
        var recent = sessions
            .Where(s => ActivationParser.IsValidSessionId(s.Id))
            .OrderByDescending(s => s.UpdatedAt)
            .Take(maxRecent)
            .Select(s => new JumpListEntry(Title(s), ActivationParser.SessionArguments(s.Id), s.Folder))
            .ToList();
        var tasks = new List<JumpListEntry>
        {
            new(newSessionTitle, "--new-session", null),
            new(backgroundTasksTitle, "--background-tasks", null),
        };
        return new JumpListContent(recentCategory, recent, tasks);
    }

    /// <summary>"🙂 Title", trimmed to what the jump list shows (260 characters max for the shell).</summary>
    public static string Title(RecentSession session)
    {
        var title = string.IsNullOrWhiteSpace(session.Title) ? FolderName(session.Folder) : session.Title.Trim();
        title = title.Replace('\r', ' ').Replace('\n', ' ');
        if (!string.IsNullOrEmpty(session.Emoji)) title = session.Emoji + " " + title;
        return title.Length > 120 ? title[..119] + "…" : title;
    }

    /// <summary>The last part of a Windows path (split by hand, so it behaves the same on every OS).</summary>
    public static string FolderName(string folder)
    {
        var trimmed = folder.TrimEnd('\\', '/');
        var index = trimmed.LastIndexOfAny(['\\', '/']);
        return index < 0 ? trimmed : trimmed[(index + 1)..];
    }
}

public interface IJumpListService
{
    void Update(JumpListContent content);
    void Clear();
}

/// <summary>
/// The taskbar jump list through ICustomDestinationList, which works packaged and unpackaged
/// (Windows.UI.StartScreen.JumpList needs package identity). Entries are shell links to this exe.
/// </summary>
public sealed class ShellJumpListService : IJumpListService
{
    private readonly string _executable;
    private readonly string? _appUserModelId;

    public ShellJumpListService(string executable, string? appUserModelId)
    {
        _executable = executable;
        _appUserModelId = appUserModelId;
    }

    public void Update(JumpListContent content)
    {
        try
        {
            var list = (ICustomDestinationList)new CDestinationList();
            if (_appUserModelId is not null) list.SetAppID(_appUserModelId);
            var iid = typeof(IObjectArray).GUID;
            list.BeginList(out _, ref iid, out _);
            if (content.Recent.Count > 0)
                list.AppendCategory(content.RecentCategory, Collection(content.Recent));
            if (content.Tasks.Count > 0)
                list.AddUserTasks(Collection(content.Tasks));
            list.CommitList();
        }
        catch (Exception e) when (e is COMException or InvalidCastException or UnauthorizedAccessException)
        {
            System.Diagnostics.Debug.WriteLine($"jump list: {e.Message}");
        }
    }

    public void Clear()
    {
        try
        {
            var list = (ICustomDestinationList)new CDestinationList();
            if (_appUserModelId is not null) list.SetAppID(_appUserModelId);
            list.DeleteList(_appUserModelId);
        }
        catch (COMException) { }
    }

    private IObjectArray Collection(IEnumerable<JumpListEntry> entries)
    {
        var collection = (IObjectCollection)new CEnumerableObjectCollection();
        foreach (var entry in entries) collection.AddObject(Link(entry));
        return (IObjectArray)collection;
    }

    private IShellLinkW Link(JumpListEntry entry)
    {
        var link = (IShellLinkW)new CShellLink();
        link.SetPath(_executable);
        link.SetArguments(entry.Arguments);
        link.SetIconLocation(_executable, entry.IconIndex);
        if (entry.Description is not null) link.SetDescription(entry.Description.Length > 250 ? entry.Description[..250] : entry.Description);
        var store = (IPropertyStore)link;
        var key = new PROPERTYKEY(new Guid("F29F85E0-4FF9-1068-AB91-08002B27B3D9"), 2); // PKEY_Title
        var value = new PROPVARIANT(entry.Title);
        try
        {
            store.SetValue(ref key, ref value);
            store.Commit();
        }
        finally
        {
            value.Clear();
        }
        return link;
    }

    // MARK: - COM

    [ComImport, Guid("77f10cf0-3db5-4966-b520-b7c54fd35ed6"), ClassInterface(ClassInterfaceType.None)]
    private class CDestinationList { }

    [ComImport, Guid("2d3468c1-36a7-43b6-ac24-d3f02fd9607a"), ClassInterface(ClassInterfaceType.None)]
    private class CEnumerableObjectCollection { }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046"), ClassInterface(ClassInterfaceType.None)]
    private class CShellLink { }

    [ComImport, Guid("6332debf-87b5-4670-90c0-5e57b408a49e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ICustomDestinationList
    {
        void SetAppID([MarshalAs(UnmanagedType.LPWStr)] string pszAppID);
        void BeginList(out uint pcMinSlots, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
        void AppendCategory([MarshalAs(UnmanagedType.LPWStr)] string pszCategory, [MarshalAs(UnmanagedType.Interface)] IObjectArray poa);
        void AppendKnownCategory(int category);
        void AddUserTasks([MarshalAs(UnmanagedType.Interface)] IObjectArray poa);
        void CommitList();
        void GetRemovedDestinations(ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
        void DeleteList([MarshalAs(UnmanagedType.LPWStr)] string? pszAppID);
        void AbortList();
    }

    [ComImport, Guid("92CA9DCD-5622-4bba-A805-5E9F541BD8C9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IObjectArray
    {
        void GetCount(out uint pcObjects);
        void GetAt(uint uiIndex, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
    }

    [ComImport, Guid("5632b1a4-e38a-400a-928a-d4cd63230295"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IObjectCollection
    {
        void GetCount(out uint pcObjects);
        void GetAt(uint uiIndex, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object ppv);
        void AddObject([MarshalAs(UnmanagedType.Interface)] object punk);
        void AddFromArray([MarshalAs(UnmanagedType.Interface)] IObjectArray poaSource);
        void RemoveObjectAt(uint uiIndex);
        void Clear();
    }

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszName, int cch);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszDir, int cch);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszArgs, int cch);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszIconPath, int cch, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
        void Resolve(IntPtr hwnd, uint fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        void GetCount(out uint cProps);
        void GetAt(uint iProp, out PROPERTYKEY pkey);
        void GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        void SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
        void Commit();
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct PROPERTYKEY(Guid fmtid, uint pid)
    {
        public Guid fmtid = fmtid;
        public uint pid = pid;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct PROPVARIANT
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr pointer;

        public PROPVARIANT(string value)
        {
            vt = 31; // VT_LPWSTR
            pointer = Marshal.StringToCoTaskMemUni(value);
        }

        public void Clear()
        {
            if (vt == 31 && pointer != IntPtr.Zero) Marshal.FreeCoTaskMem(pointer);
            pointer = IntPtr.Zero;
            vt = 0;
        }
    }
}
