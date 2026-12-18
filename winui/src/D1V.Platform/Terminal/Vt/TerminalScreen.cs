using System.Text;

namespace D1V.Platform.Terminal.Vt;

public enum MouseTrackingMode { None, Click, Drag, Any }

/// <summary>A position in the whole buffer: <see cref="Line"/> counts scrollback lines first.</summary>
public readonly record struct BufferPoint(int Line, int Column) : IComparable<BufferPoint>
{
    public int CompareTo(BufferPoint other) => Line != other.Line ? Line.CompareTo(other.Line) : Column.CompareTo(other.Column);
    public static bool operator <(BufferPoint a, BufferPoint b) => a.CompareTo(b) < 0;
    public static bool operator >(BufferPoint a, BufferPoint b) => a.CompareTo(b) > 0;
    public static bool operator <=(BufferPoint a, BufferPoint b) => a.CompareTo(b) <= 0;
    public static bool operator >=(BufferPoint a, BufferPoint b) => a.CompareTo(b) >= 0;
}

/// <summary>
/// The terminal's state: primary screen with scrollback, alternate screen, cursor, modes and
/// attributes. Driven by a <see cref="VtParser"/>; read by the renderer under <see cref="SyncRoot"/>.
/// Covers the xterm subset that shells, PowerShell/PSReadLine, git, vim/less and ConPTY emit.
/// </summary>
public sealed class TerminalScreen : IVtHandler
{
    private readonly List<TerminalLine> _scrollback = [];
    private TerminalLine[] _primary;
    private TerminalLine[] _alternate;
    private TerminalLine[] _lines;
    private bool[] _tabStops;

    private TerminalCell _pen; // current attributes (Code unused)
    private int _cursorX, _cursorY;
    private bool _pendingWrap;
    private int _top, _bottom; // scroll region, inclusive
    private SavedCursor _savedPrimary, _savedAlternate;
    private int _lastPrinted = -1;

    private record struct SavedCursor(int X, int Y, TerminalCell Pen, bool OriginMode, bool Valid);

    public TerminalScreen(int columns, int rows, int scrollbackLimit = 5000)
    {
        Columns = Math.Max(1, columns);
        Rows = Math.Max(1, rows);
        ScrollbackLimit = scrollbackLimit;
        _primary = NewScreen(Columns, Rows);
        _alternate = NewScreen(Columns, Rows);
        _lines = _primary;
        _tabStops = NewTabStops(Columns);
        _bottom = Rows - 1;
    }

    /// <summary>Guards every read and write; the renderer locks it while drawing a frame.</summary>
    public object SyncRoot { get; } = new();

    public int Columns { get; private set; }
    public int Rows { get; private set; }
    public int ScrollbackLimit { get; }
    public int CursorX => Math.Min(_cursorX, Columns - 1);
    public int CursorY => _cursorY;
    public bool CursorVisible { get; private set; } = true;
    public bool IsAlternateScreen => _lines == _alternate;
    public bool ApplicationCursorKeys { get; private set; }
    public bool ApplicationKeypad { get; private set; }
    public bool BracketedPaste { get; private set; }
    public bool AutoWrap { get; private set; } = true;
    public bool OriginMode { get; private set; }
    public bool InsertMode { get; private set; }
    public bool FocusReporting { get; private set; }
    public bool ReverseVideo { get; private set; }
    public MouseTrackingMode MouseTracking { get; private set; }
    public bool SgrMouse { get; private set; }
    /// <summary>DEC 1007: wheel sends arrow keys on the alternate screen.</summary>
    public bool AlternateScroll { get; private set; } = true;
    public string Title { get; private set; } = "";
    /// <summary>From OSC 7 / OSC 9;9 (the shell's working directory), when the shell reports it.</summary>
    public string? WorkingDirectory { get; private set; }

    /// <summary>Lines above the screen (none while the alternate screen is shown).</summary>
    public int ScrollbackCount => IsAlternateScreen ? 0 : _scrollback.Count;

    /// <summary>Scrollback plus screen rows.</summary>
    public int TotalLines => ScrollbackCount + Rows;

    /// <summary>Incremented on every change; the renderer redraws when it moved.</summary>
    public long Version { get; private set; }

    /// <summary>Bytes the terminal must send back to the program (DSR/DA replies).</summary>
    public event Action<string>? Reply;
    public event Action? Bell;
    public event Action<string>? TitleChanged;

    /// <summary>A line of the whole buffer (see <see cref="BufferPoint"/>).</summary>
    public TerminalLine GetLine(int index)
    {
        var sb = ScrollbackCount;
        return index < sb ? _scrollback[index] : _lines[Math.Clamp(index - sb, 0, Rows - 1)];
    }

    /// <summary>The screen row <paramref name="row"/> (0 = top of the screen).</summary>
    public TerminalLine GetScreenLine(int row) => _lines[row];

    // MARK: - Resize

    public void Resize(int columns, int rows)
    {
        columns = Math.Max(1, columns);
        rows = Math.Max(1, rows);
        if (columns == Columns && rows == Rows) return;

        var wasAlternate = IsAlternateScreen;
        // Keep the cursor's line on screen when shrinking: lines above it go to scrollback.
        if (rows < Rows && !wasAlternate)
        {
            var excess = Math.Max(0, _cursorY - (rows - 1));
            if (excess > 0)
            {
                for (var i = 0; i < excess; i++) PushScrollback(_primary[i], primaryOnly: true);
                _primary = _primary.Skip(excess).Concat(Enumerable.Range(0, excess).Select(_ => new TerminalLine(Columns))).ToArray();
                _cursorY -= excess;
            }
        }
        _primary = ResizeScreen(_primary, columns, rows);
        _alternate = ResizeScreen(_alternate, columns, rows);
        _lines = wasAlternate ? _alternate : _primary;
        Columns = columns;
        Rows = rows;
        _tabStops = NewTabStops(columns);
        _top = 0;
        _bottom = rows - 1;
        _cursorX = Math.Min(_cursorX, columns - 1);
        _cursorY = Math.Clamp(_cursorY, 0, rows - 1);
        _pendingWrap = false;
        Changed();
    }

    private TerminalLine[] ResizeScreen(TerminalLine[] screen, int columns, int rows)
    {
        var result = new TerminalLine[rows];
        for (var i = 0; i < rows; i++)
        {
            var line = i < screen.Length ? screen[i] : new TerminalLine(columns);
            line.Resize(columns);
            result[i] = line;
        }
        return result;
    }

    // MARK: - IVtHandler

    public void Print(int cp)
    {
        var width = CharWidth.Of(cp);
        if (width == 0)
        {
            AppendCombining(cp);
            return;
        }
        if (_pendingWrap)
        {
            if (AutoWrap)
            {
                _lines[_cursorY].Wrapped = true;
                NewLine();
                _cursorX = 0;
            }
            _pendingWrap = false;
        }
        if (width == 2 && _cursorX == Columns - 1)
        {
            // No room for a wide character on this row: wrap first.
            if (AutoWrap)
            {
                _lines[_cursorY].Cells[_cursorX] = TerminalCell.Blank(_pen.Background);
                _lines[_cursorY].Wrapped = true;
                NewLine();
                _cursorX = 0;
            }
            else return;
        }
        var line = _lines[_cursorY];
        if (InsertMode) ShiftRight(line, _cursorX, width);
        ClearWideNeighbours(line, _cursorX, width);
        ref var cell = ref line.Cells[_cursorX];
        cell = _pen;
        cell.Code = cp;
        cell.Combining = null;
        cell.Flags = (_pen.Flags & ~(CellFlags.Wide | CellFlags.WideTrail)) | (width == 2 ? CellFlags.Wide : 0);
        if (width == 2)
        {
            ref var trail = ref line.Cells[_cursorX + 1];
            trail = _pen;
            trail.Code = 0;
            trail.Combining = null;
            trail.Flags = (_pen.Flags & ~CellFlags.Wide) | CellFlags.WideTrail;
        }
        _lastPrinted = cp;
        _cursorX += width;
        if (_cursorX >= Columns)
        {
            _cursorX = Columns - 1;
            _pendingWrap = true;
        }
        Changed();
    }

    private void AppendCombining(int cp)
    {
        var x = _pendingWrap ? _cursorX : _cursorX - 1;
        if (x < 0) return;
        var line = _lines[_cursorY];
        if ((line.Cells[x].Flags & CellFlags.WideTrail) != 0 && x > 0) x--;
        ref var cell = ref line.Cells[x];
        if (cell.Code == 0) return;
        cell.Combining = (cell.Combining ?? "") + char.ConvertFromUtf32(cp);
        Changed();
    }

    private void ClearWideNeighbours(TerminalLine line, int x, int width)
    {
        // Overwriting half of a wide character blanks the other half.
        if ((line.Cells[x].Flags & CellFlags.WideTrail) != 0 && x > 0) line.Cells[x - 1] = TerminalCell.Blank(_pen.Background);
        var end = x + width - 1;
        if (end < Columns && (line.Cells[end].Flags & CellFlags.Wide) != 0 && end + 1 < Columns)
            line.Cells[end + 1] = TerminalCell.Blank(_pen.Background);
    }

    public void Execute(int c)
    {
        switch (c)
        {
            case 0x07: Bell?.Invoke(); break;
            case 0x08: // BS
                if (_pendingWrap) _pendingWrap = false;
                else if (_cursorX > 0) _cursorX--;
                break;
            case 0x09: TabForward(1); break;
            case 0x0A: case 0x0B: case 0x0C: NewLine(); break;
            case 0x0D: _cursorX = 0; _pendingWrap = false; break;
        }
        Changed();
    }

    public void EscDispatch(string intermediates, char final)
    {
        if (intermediates.Length == 0)
        {
            switch (final)
            {
                case '7': SaveCursor(); break;
                case '8': RestoreCursor(); break;
                case 'D': NewLine(); break; // IND
                case 'E': NewLine(); _cursorX = 0; break; // NEL
                case 'H': _tabStops[Math.Min(_cursorX, Columns - 1)] = true; break; // HTS
                case 'M': ReverseIndex(); break; // RI
                case 'c': FullReset(); break; // RIS
                case '=': ApplicationKeypad = true; break;
                case '>': ApplicationKeypad = false; break;
            }
        }
        else if (intermediates == "#" && final == '8')
        {
            // DECALN: fill the screen with E.
            foreach (var line in _lines)
                for (var i = 0; i < Columns; i++) line.Cells[i] = new TerminalCell { Code = 'E' };
        }
        // Character set designations (ESC ( B etc.) are accepted and ignored: UTF-8 only.
        Changed();
    }

    public void OscDispatch(string data)
    {
        var semicolon = data.IndexOf(';');
        var command = semicolon < 0 ? data : data[..semicolon];
        var argument = semicolon < 0 ? "" : data[(semicolon + 1)..];
        switch (command)
        {
            case "0":
            case "2":
                Title = argument;
                TitleChanged?.Invoke(argument);
                break;
            case "7":
                WorkingDirectory = ParseFileUri(argument) ?? WorkingDirectory;
                break;
            case "9":
                // ConEmu/Windows Terminal: OSC 9;9;"C:\path" reports the working directory.
                if (argument.StartsWith("9;", StringComparison.Ordinal)) WorkingDirectory = argument[2..].Trim('"');
                break;
        }
        Changed();
    }

    internal static string? ParseFileUri(string text)
    {
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || !uri.IsFile) return null;
        var path = Uri.UnescapeDataString(uri.AbsolutePath);
        // file:///C:/x → C:\x on Windows-style paths (AbsolutePath keeps or drops the leading '/' depending on the OS).
        if (path.Length >= 3 && path[0] == '/' && char.IsAsciiLetter(path[1]) && path[2] == ':') path = path[1..];
        if (path.Length >= 2 && char.IsAsciiLetter(path[0]) && path[1] == ':') path = path.Replace('/', '\\');
        return path;
    }

    public void CsiDispatch(VtParams p, char marker, string intermediates, char final)
    {
        if (marker == '?')
        {
            if (final is 'h' or 'l') SetDecModes(p, final == 'h');
            Changed();
            return;
        }
        if (marker == '>')
        {
            if (final == 'c') Reply?.Invoke("\x1b[>0;10;1c"); // secondary DA
            return;
        }
        if (marker != '\0') return;
        if (intermediates.Length > 0)
        {
            if (intermediates == " " && final == 'q') { /* DECSCUSR cursor style: ignored */ }
            else if (intermediates == "!" && final == 'p') SoftReset();
            Changed();
            return;
        }

        switch (final)
        {
            case 'A': MoveCursor(0, -p.Get(0, 1), clampToRegion: true); break; // CUU
            case 'B': MoveCursor(0, p.Get(0, 1), clampToRegion: true); break; // CUD
            case 'C': case 'a': MoveCursor(p.Get(0, 1), 0, false); break; // CUF / HPR
            case 'D': MoveCursor(-p.Get(0, 1), 0, false); break; // CUB
            case 'E': MoveCursor(0, p.Get(0, 1), true); _cursorX = 0; break; // CNL
            case 'F': MoveCursor(0, -p.Get(0, 1), true); _cursorX = 0; break; // CPL
            case 'G': case '`': SetCursorX(p.Get(0, 1) - 1); break; // CHA / HPA
            case 'H': case 'f': SetCursor(p.Get(1, 1) - 1, p.Get(0, 1) - 1); break; // CUP / HVP
            case 'd': SetCursor(_cursorX, p.Get(0, 1) - 1); break; // VPA
            case 'e': MoveCursor(0, p.Get(0, 1), false); break; // VPR
            case 'I': TabForward(p.Get(0, 1)); break; // CHT
            case 'Z': TabBackward(p.Get(0, 1)); break; // CBT
            case 'J': EraseInDisplay(p.GetOrDefault(0, 0)); break;
            case 'K': EraseInLine(p.GetOrDefault(0, 0)); break;
            case 'X': // ECH
                ClampPendingWrap();
                _lines[_cursorY].Clear(_cursorX, _cursorX + p.Get(0, 1), _pen.Background);
                break;
            case '@': ClampPendingWrap(); ShiftRight(_lines[_cursorY], _cursorX, p.Get(0, 1)); break; // ICH
            case 'P': ClampPendingWrap(); DeleteChars(p.Get(0, 1)); break; // DCH
            case 'L': InsertLines(p.Get(0, 1)); break; // IL
            case 'M': DeleteLines(p.Get(0, 1)); break; // DL
            case 'S': ScrollUp(p.Get(0, 1)); break; // SU
            case 'T': ScrollDown(p.Get(0, 1)); break; // SD
            case 'b': // REP
                if (_lastPrinted >= 0) for (int i = 0, n = Math.Min(p.Get(0, 1), 65535); i < n; i++) Print(_lastPrinted);
                break;
            case 'g': // TBC
                if (p.GetOrDefault(0, 0) == 0) _tabStops[Math.Min(_cursorX, Columns - 1)] = false;
                else if (p.GetOrDefault(0, 0) == 3) Array.Fill(_tabStops, false);
                break;
            case 'h': case 'l':
                if (p.GetOrDefault(0, 0) == 4) InsertMode = final == 'h';
                break;
            case 'm': SelectGraphicRendition(p); break;
            case 'n': // DSR
                if (p.GetOrDefault(0, 0) == 5) Reply?.Invoke("\x1b[0n");
                else if (p.GetOrDefault(0, 0) == 6)
                    Reply?.Invoke($"\x1b[{_cursorY - (OriginMode ? _top : 0) + 1};{Math.Min(_cursorX, Columns - 1) + 1}R");
                break;
            case 'c': if (p.GetOrDefault(0, 0) == 0) Reply?.Invoke("\x1b[?61;6;22c"); break; // primary DA: VT500-ish, ANSI colour
            case 'r': // DECSTBM
            {
                var top = p.Get(0, 1) - 1;
                var bottom = p.Get(1, Rows) - 1;
                if (top < bottom && bottom < Rows) { _top = top; _bottom = bottom; }
                else { _top = 0; _bottom = Rows - 1; }
                SetCursor(0, 0);
                break;
            }
            case 's': SaveCursor(); break;
            case 'u': RestoreCursor(); break;
            case 't': break; // window manipulation: ignored
        }
        Changed();
    }

    // MARK: - Modes

    private void SetDecModes(VtParams p, bool on)
    {
        for (var i = 0; i < p.Count; i++)
        {
            switch (p[i])
            {
                case 1: ApplicationCursorKeys = on; break;
                case 5: ReverseVideo = on; break;
                case 6: OriginMode = on; SetCursor(0, 0); break;
                case 7: AutoWrap = on; break;
                case 25: CursorVisible = on; break;
                case 1000: MouseTracking = on ? MouseTrackingMode.Click : MouseTrackingMode.None; break;
                case 1002: MouseTracking = on ? MouseTrackingMode.Drag : MouseTrackingMode.None; break;
                case 1003: MouseTracking = on ? MouseTrackingMode.Any : MouseTrackingMode.None; break;
                case 1004: FocusReporting = on; break;
                case 1006: SgrMouse = on; break;
                case 1007: AlternateScroll = on; break;
                case 47:
                case 1047:
                    SwitchScreen(on, saveCursor: false);
                    break;
                case 1048: if (on) SaveCursor(); else RestoreCursor(); break;
                case 1049: SwitchScreen(on, saveCursor: true); break;
                case 2004: BracketedPaste = on; break;
            }
        }
    }

    private void SwitchScreen(bool alternate, bool saveCursor)
    {
        if (alternate == IsAlternateScreen) return;
        if (alternate)
        {
            if (saveCursor) SaveCursor();
            _lines = _alternate;
            foreach (var line in _alternate) { line.Clear(0, Columns, TermColor.Default); line.Wrapped = false; }
        }
        else
        {
            _lines = _primary;
            if (saveCursor) RestoreCursor();
        }
        _top = 0;
        _bottom = Rows - 1;
        _pendingWrap = false;
    }

    // MARK: - SGR

    private void SelectGraphicRendition(VtParams p)
    {
        if (p.Count == 0) { ResetPen(); return; }
        for (var i = 0; i < p.Count; i++)
        {
            var code = p[i] < 0 ? 0 : p[i];
            switch (code)
            {
                case 0: ResetPen(); break;
                case 1: _pen.Flags |= CellFlags.Bold; break;
                case 2: _pen.Flags |= CellFlags.Dim; break;
                case 3: _pen.Flags |= CellFlags.Italic; break;
                case 4:
                    _pen.Flags &= ~(CellFlags.Underline | CellFlags.DoubleUnderline);
                    // 4:0 means no underline, 4:2 double; other styles draw as a plain underline.
                    if (p.IsSubParameter(i + 1)) { var style = p[++i]; if (style == 2) _pen.Flags |= CellFlags.DoubleUnderline; else if (style > 0) _pen.Flags |= CellFlags.Underline; }
                    else _pen.Flags |= CellFlags.Underline;
                    break;
                case 5: case 6: _pen.Flags |= CellFlags.Blink; break;
                case 7: _pen.Flags |= CellFlags.Inverse; break;
                case 8: _pen.Flags |= CellFlags.Invisible; break;
                case 9: _pen.Flags |= CellFlags.Strikethrough; break;
                case 21: _pen.Flags |= CellFlags.DoubleUnderline; break;
                case 22: _pen.Flags &= ~(CellFlags.Bold | CellFlags.Dim); break;
                case 23: _pen.Flags &= ~CellFlags.Italic; break;
                case 24: _pen.Flags &= ~(CellFlags.Underline | CellFlags.DoubleUnderline); break;
                case 25: _pen.Flags &= ~CellFlags.Blink; break;
                case 27: _pen.Flags &= ~CellFlags.Inverse; break;
                case 28: _pen.Flags &= ~CellFlags.Invisible; break;
                case 29: _pen.Flags &= ~CellFlags.Strikethrough; break;
                case >= 30 and <= 37: _pen.Foreground = TermColor.Indexed(code - 30); break;
                case 38: _pen.Foreground = ExtendedColor(p, ref i); break;
                case 39: _pen.Foreground = TermColor.Default; break;
                case >= 40 and <= 47: _pen.Background = TermColor.Indexed(code - 40); break;
                case 48: _pen.Background = ExtendedColor(p, ref i); break;
                case 49: _pen.Background = TermColor.Default; break;
                case 58: ExtendedColor(p, ref i); break; // underline colour: ignored
                case >= 90 and <= 97: _pen.Foreground = TermColor.Indexed(code - 90 + 8); break;
                case >= 100 and <= 107: _pen.Background = TermColor.Indexed(code - 100 + 8); break;
            }
        }
    }

    /// <summary>38;5;n, 38;2;r;g;b, and the colon forms 38:5:n, 38:2::r:g:b / 38:2:r:g:b.</summary>
    private static TermColor ExtendedColor(VtParams p, ref int i)
    {
        var kind = p[i + 1];
        if (kind == 5 && i + 2 < p.Count)
        {
            var index = p[i + 2];
            i += 2;
            return index is >= 0 and <= 255 ? TermColor.Indexed(index) : TermColor.Default;
        }
        if (kind == 2)
        {
            // Colon form may carry a colour-space id: 38:2:<id>:r:g:b.
            var colon = p.IsSubParameter(i + 1);
            var remaining = p.Count - (i + 2);
            var skip = colon && remaining >= 4 ? 1 : 0;
            if (remaining < 3 + skip) { i = p.Count; return TermColor.Default; }
            var r = Math.Max(0, p[i + 2 + skip]);
            var g = Math.Max(0, p[i + 3 + skip]);
            var b = Math.Max(0, p[i + 4 + skip]);
            i += 4 + skip;
            return TermColor.Rgb(r, g, b);
        }
        i += 1;
        return TermColor.Default;
    }

    private void ResetPen() => _pen = default;

    // MARK: - Cursor and editing

    private void ClampPendingWrap()
    {
        _pendingWrap = false;
        if (_cursorX >= Columns) _cursorX = Columns - 1;
    }

    private void SetCursorX(int x)
    {
        _cursorX = Math.Clamp(x, 0, Columns - 1);
        _pendingWrap = false;
    }

    private void SetCursor(int x, int y)
    {
        _cursorX = Math.Clamp(x, 0, Columns - 1);
        if (OriginMode) _cursorY = Math.Clamp(y + _top, _top, _bottom);
        else _cursorY = Math.Clamp(y, 0, Rows - 1);
        _pendingWrap = false;
    }

    private void MoveCursor(int dx, int dy, bool clampToRegion)
    {
        _cursorX = Math.Clamp(_cursorX + dx, 0, Columns - 1);
        var y = _cursorY + dy;
        if (clampToRegion && _cursorY >= _top && _cursorY <= _bottom) y = Math.Clamp(y, _top, _bottom);
        _cursorY = Math.Clamp(y, 0, Rows - 1);
        _pendingWrap = false;
    }

    private void NewLine()
    {
        if (_cursorY == _bottom) ScrollUp(1);
        else if (_cursorY < Rows - 1) _cursorY++;
        _pendingWrap = false;
    }

    private void ReverseIndex()
    {
        if (_cursorY == _top) ScrollDown(1);
        else if (_cursorY > 0) _cursorY--;
        _pendingWrap = false;
    }

    private void ScrollUp(int count)
    {
        count = Math.Min(count, _bottom - _top + 1);
        for (var n = 0; n < count; n++)
        {
            var removed = _lines[_top];
            if (_top == 0 && !IsAlternateScreen) PushScrollback(removed, primaryOnly: false);
            for (var y = _top; y < _bottom; y++) _lines[y] = _lines[y + 1];
            _lines[_bottom] = new TerminalLine(Columns, _pen.Background);
        }
    }

    private void ScrollDown(int count)
    {
        count = Math.Min(count, _bottom - _top + 1);
        for (var n = 0; n < count; n++)
        {
            for (var y = _bottom; y > _top; y--) _lines[y] = _lines[y - 1];
            _lines[_top] = new TerminalLine(Columns, _pen.Background);
        }
    }

    private void PushScrollback(TerminalLine line, bool primaryOnly)
    {
        if (ScrollbackLimit <= 0) return;
        _scrollback.Add(line);
        // Trim in batches so a long stream does not shift the list on every line.
        if (_scrollback.Count > ScrollbackLimit + 256) _scrollback.RemoveRange(0, _scrollback.Count - ScrollbackLimit);
        ScrollbackTrimmed();
    }

    /// <summary>Raised when lines were added to scrollback (the viewport may need to follow).</summary>
    public event Action? ScrollbackChanged;

    private void ScrollbackTrimmed() => ScrollbackChanged?.Invoke();

    private void InsertLines(int count)
    {
        if (_cursorY < _top || _cursorY > _bottom) return;
        count = Math.Min(count, _bottom - _cursorY + 1);
        for (var n = 0; n < count; n++)
        {
            for (var y = _bottom; y > _cursorY; y--) _lines[y] = _lines[y - 1];
            _lines[_cursorY] = new TerminalLine(Columns, _pen.Background);
        }
        _cursorX = 0;
        _pendingWrap = false;
    }

    private void DeleteLines(int count)
    {
        if (_cursorY < _top || _cursorY > _bottom) return;
        count = Math.Min(count, _bottom - _cursorY + 1);
        for (var n = 0; n < count; n++)
        {
            for (var y = _cursorY; y < _bottom; y++) _lines[y] = _lines[y + 1];
            _lines[_bottom] = new TerminalLine(Columns, _pen.Background);
        }
        _cursorX = 0;
        _pendingWrap = false;
    }

    private void ShiftRight(TerminalLine line, int x, int count)
    {
        count = Math.Min(count, Columns - x);
        if (count <= 0) return;
        Array.Copy(line.Cells, x, line.Cells, x + count, Columns - x - count);
        for (var i = x; i < x + count; i++) line.Cells[i] = TerminalCell.Blank(_pen.Background);
    }

    private void DeleteChars(int count)
    {
        var line = _lines[_cursorY];
        count = Math.Min(count, Columns - _cursorX);
        Array.Copy(line.Cells, _cursorX + count, line.Cells, _cursorX, Columns - _cursorX - count);
        line.Clear(Columns - count, Columns, _pen.Background);
    }

    private void EraseInDisplay(int mode)
    {
        switch (mode)
        {
            case 0:
                EraseInLine(0);
                for (var y = _cursorY + 1; y < Rows; y++) { _lines[y].Clear(0, Columns, _pen.Background); _lines[y].Wrapped = false; }
                break;
            case 1:
                EraseInLine(1);
                for (var y = 0; y < _cursorY; y++) { _lines[y].Clear(0, Columns, _pen.Background); _lines[y].Wrapped = false; }
                break;
            case 2:
                foreach (var line in _lines) { line.Clear(0, Columns, _pen.Background); line.Wrapped = false; }
                break;
            case 3:
                _scrollback.Clear();
                ScrollbackTrimmed();
                break;
        }
    }

    private void EraseInLine(int mode)
    {
        var line = _lines[_cursorY];
        var x = Math.Min(_cursorX, Columns - 1);
        switch (mode)
        {
            case 0: line.Clear(x, Columns, _pen.Background); line.Wrapped = false; break;
            case 1: line.Clear(0, x + 1, _pen.Background); break;
            case 2: line.Clear(0, Columns, _pen.Background); line.Wrapped = false; break;
        }
        _pendingWrap = false;
    }

    private void TabForward(int count)
    {
        for (var n = 0; n < count && _cursorX < Columns - 1; n++)
        {
            do _cursorX++; while (_cursorX < Columns - 1 && !_tabStops[_cursorX]);
        }
        _pendingWrap = false;
    }

    private void TabBackward(int count)
    {
        for (var n = 0; n < count && _cursorX > 0; n++)
        {
            do _cursorX--; while (_cursorX > 0 && !_tabStops[_cursorX]);
        }
        _pendingWrap = false;
    }

    private void SaveCursor()
    {
        var saved = new SavedCursor(_cursorX, _cursorY, _pen, OriginMode, true);
        if (IsAlternateScreen) _savedAlternate = saved; else _savedPrimary = saved;
    }

    private void RestoreCursor()
    {
        var saved = IsAlternateScreen ? _savedAlternate : _savedPrimary;
        if (!saved.Valid) { _cursorX = 0; _cursorY = 0; ResetPen(); return; }
        _cursorX = Math.Clamp(saved.X, 0, Columns - 1);
        _cursorY = Math.Clamp(saved.Y, 0, Rows - 1);
        _pen = saved.Pen;
        OriginMode = saved.OriginMode;
        _pendingWrap = false;
    }

    private void SoftReset()
    {
        CursorVisible = true;
        OriginMode = false;
        AutoWrap = true;
        InsertMode = false;
        ApplicationCursorKeys = false;
        _top = 0;
        _bottom = Rows - 1;
        ResetPen();
    }

    private void FullReset()
    {
        SoftReset();
        _lines = _primary;
        foreach (var line in _primary) { line.Clear(0, Columns, TermColor.Default); line.Wrapped = false; }
        _scrollback.Clear();
        _cursorX = _cursorY = 0;
        BracketedPaste = false;
        MouseTracking = MouseTrackingMode.None;
        SgrMouse = false;
        _tabStops = NewTabStops(Columns);
        ScrollbackTrimmed();
    }

    private void Changed() => Version++;

    private static TerminalLine[] NewScreen(int columns, int rows) => Enumerable.Range(0, rows).Select(_ => new TerminalLine(columns)).ToArray();

    private static bool[] NewTabStops(int columns)
    {
        var stops = new bool[columns];
        for (var i = 8; i < columns; i += 8) stops[i] = true;
        return stops;
    }

    // MARK: - Text and selection

    /// <summary>The text between two buffer points (inclusive start, exclusive end column), soft-wrapped lines joined.</summary>
    public string GetText(BufferPoint start, BufferPoint end)
    {
        if (end < start) (start, end) = (end, start);
        var sb = new StringBuilder();
        var last = Math.Min(end.Line, TotalLines - 1);
        for (var y = Math.Max(0, start.Line); y <= last; y++)
        {
            var line = GetLine(y);
            var from = y == start.Line ? start.Column : 0;
            var to = y == end.Line ? end.Column : line.Length;
            sb.Append(line.ToText(from, to));
            if (y < last && !line.Wrapped) sb.Append("\r\n");
        }
        return sb.ToString();
    }

    /// <summary>The word around a point (for double-click selection): letters, digits and path characters.</summary>
    public (BufferPoint Start, BufferPoint End) WordAt(BufferPoint point)
    {
        var line = GetLine(point.Line);
        if (point.Column >= line.Length) return (point, point);
        static bool IsWord(in TerminalCell c) => c.Code != 0 && (char.IsLetterOrDigit(char.ConvertFromUtf32(c.Code), 0) || "-_./\\:~@+%#=".Contains((char)c.Code));
        if (!IsWord(line.Cells[point.Column]) && (line.Cells[point.Column].Flags & CellFlags.WideTrail) == 0)
            return (point, point with { Column = point.Column + 1 });
        var start = point.Column;
        while (start > 0 && (IsWord(line.Cells[start - 1]) || (line.Cells[start - 1].Flags & CellFlags.WideTrail) != 0)) start--;
        var end = point.Column;
        while (end < line.Length && (IsWord(line.Cells[end]) || (line.Cells[end].Flags & CellFlags.WideTrail) != 0)) end++;
        return (point with { Column = start }, point with { Column = end });
    }

    /// <summary>The whole screen as text, for tests and debugging.</summary>
    public string ScreenText() => string.Join("\n", _lines.Select(l => l.ToText()));
}
