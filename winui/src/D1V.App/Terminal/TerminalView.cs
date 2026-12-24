using D1V.App.Services;
using D1V.Platform.Settings;
using D1V.Platform.Terminal;
using D1V.Platform.Terminal.Vt;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace D1V.App.Terminal;

/// <summary>
/// The terminal pane: draws a <see cref="TerminalScreen"/> with Win2D and feeds keys, text (an
/// invisible TextBox at the cursor carries IME composition, so Chinese input works), paste, mouse
/// wheel and selection back to the shell. Scrollback scrolls with the wheel or the scroll bar;
/// new output snaps back to the bottom.
/// </summary>
public sealed partial class TerminalView : UserControl, IDisposable
{
    private const double Inset = 8;

    private readonly IAppSettingsStore _settings;
    private readonly CanvasControl _canvas;
    private readonly ScrollBar _scrollBar;
    private readonly TextBox _input;
    private readonly Grid _root;
    private readonly Border _exitBar;
    private TerminalSession? _terminal;
    private CanvasTextFormat? _format;
    private double _cellWidth = 8, _cellHeight = 16, _baseline;
    private int _scrollOffset; // lines above the live screen (0 = bottom)
    private BufferPoint? _selectionAnchor, _selectionEnd;
    private bool _selecting, _composing, _redrawQueued, _focused;
    private long _drawnVersion = -1;
    private Color[] _palette = Palette.Dark;
    private Color _foreground, _background, _cursorColor, _selectionColor;

    public TerminalView(IAppSettingsStore settings)
    {
        _settings = settings;
        _canvas = new CanvasControl { IsTabStop = false };
        _canvas.Draw += OnDraw;
        _canvas.CreateResources += (_, _) => _format = null;
        _scrollBar = new ScrollBar { Orientation = Orientation.Vertical, IndicatorMode = ScrollingIndicatorMode.MouseIndicator, HorizontalAlignment = HorizontalAlignment.Right, SmallChange = 1 };
        _scrollBar.Scroll += (_, e) => { _scrollOffset = (int)Math.Round(_scrollBar.Maximum - e.NewValue); Invalidate(); };
        _input = new TextBox
        {
            Width = 2, Height = 20, Opacity = 0.01, BorderThickness = new Thickness(0), Padding = new Thickness(0), MinWidth = 0, MinHeight = 0,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, IsSpellCheckEnabled = false,
            IsTextPredictionEnabled = false, AcceptsReturn = false, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(_input, Loc.Get("Pane_Terminal"));
        _input.PreviewKeyDown += OnKeyDown;
        _input.TextChanged += OnTextChanged;
        _input.TextCompositionStarted += (_, _) => _composing = true;
        _input.TextCompositionEnded += (_, _) => { _composing = false; FlushInput(); };
        _input.Paste += (_, e) => { e.Handled = true; _ = PasteAsync(); };
        _input.GotFocus += (_, _) => SetFocused(true);
        _input.LostFocus += (_, _) => SetFocused(false);

        var exitText = new TextBlock { VerticalAlignment = VerticalAlignment.Center, Text = Loc.Get("Terminal_Exited") };
        var restart = new Button { Content = Loc.Get("Terminal_Restart"), Margin = new Thickness(12, 0, 0, 0) };
        restart.Click += (_, _) => { _terminal?.Restart(); _exitBar!.Visibility = Visibility.Collapsed; FocusTerminal(); };
        var exitRow = new StackPanel { Orientation = Orientation.Horizontal };
        exitRow.Children.Add(exitText);
        exitRow.Children.Add(restart);
        _exitBar = new Border
        {
            Child = exitRow, Padding = new Thickness(12, 8, 12, 8), VerticalAlignment = VerticalAlignment.Bottom,
            Background = (Brush)Application.Current.Resources["WorkbenchSurfaceBrush"], Visibility = Visibility.Collapsed,
        };

        _root = new Grid { Background = (Brush)Application.Current.Resources["TerminalBackgroundBrush"] };
        _root.Children.Add(_canvas);
        _root.Children.Add(_input);
        _root.Children.Add(_scrollBar);
        _root.Children.Add(_exitBar);
        Content = _root;

        _root.PointerPressed += OnPointerPressed;
        _root.PointerMoved += OnPointerMoved;
        _root.PointerReleased += OnPointerReleased;
        _root.PointerWheelChanged += OnWheel;
        _root.DoubleTapped += OnDoubleTapped;
        _root.RightTapped += OnRightTapped;
        _root.SizeChanged += (_, _) => UpdateSize();
        ActualThemeChanged += (_, _) => { UpdateColors(); Invalidate(); };
        // A side panel tab that is switched away from unloads its pane; coming back loads it again.
        // Settings are watched only while on screen: the store outlives every pane.
        Loaded += (_, _) =>
        {
            if (_disposed) return;
            Subscribe();
            if (!_watchingSettings) { _settings.Changed += OnSettingsChanged; _watchingSettings = true; }
            UpdateColors(); UpdateSize(); Invalidate();
        };
        Unloaded += (_, _) => { Unsubscribe(); StopWatchingSettings(); };
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.IBeam);
    }

    public TerminalSession? Terminal => _terminal;

    public void Attach(TerminalSession terminal)
    {
        Unsubscribe();
        _terminal = terminal;
        Subscribe();
        UpdateSize();
        Invalidate();
    }

    private bool _subscribed, _watchingSettings, _disposed;

    private void StopWatchingSettings()
    {
        if (!_watchingSettings) return;
        _watchingSettings = false;
        _settings.Changed -= OnSettingsChanged;
    }

    /// <summary>
    /// The pane is gone for good (its tab closed, another session shown): lets go of the shell's
    /// events and the settings, and frees the Win2D canvas. The shell keeps running in the pool.
    /// </summary>
    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        Unsubscribe();
        StopWatchingSettings();
        _canvas.Draw -= OnDraw;
        _canvas.RemoveFromVisualTree();
        _format?.Dispose();
        _format = null;
    }

    private void Subscribe()
    {
        if (_subscribed || _terminal is not { } terminal) return;
        _subscribed = true;
        terminal.Updated += OnTerminalUpdated;
        terminal.Exited += OnTerminalExited;
        terminal.Screen.TitleChanged += OnTitleChanged;
        _exitBar.Visibility = terminal.IsRunning ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Unsubscribe()
    {
        if (!_subscribed || _terminal is null) return;
        _subscribed = false;
        _terminal.Updated -= OnTerminalUpdated;
        _terminal.Exited -= OnTerminalExited;
        _terminal.Screen.TitleChanged -= OnTitleChanged;
        // The shell keeps running in the pool; only the view goes.
    }

    public void FocusTerminal() => DispatcherQueue.TryEnqueue(() => _input.Focus(FocusState.Programmatic));

    private void OnSettingsChanged(AppSettings _) => DispatcherQueue.TryEnqueue(() => { _format = null; UpdateSize(); Invalidate(); });

    private void OnTitleChanged(string title) => DispatcherQueue.TryEnqueue(() => ToolTipService.SetToolTip(this, title));

    private void OnTerminalExited(int code) => DispatcherQueue.TryEnqueue(() => _exitBar.Visibility = Visibility.Visible);

    private void OnTerminalUpdated()
    {
        // Output from the reader thread: coalesce into one redraw per frame.
        if (_redrawQueued) return;
        _redrawQueued = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            _redrawQueued = false;
            if (_scrollOffset != 0 && _terminal is { } t && t.Screen.ScrollbackCount == 0) _scrollOffset = 0;
            UpdateScrollBar();
            Invalidate();
        });
    }

    private void Invalidate() => _canvas.Invalidate();

    // MARK: - Metrics

    private CanvasTextFormat Format()
    {
        if (_format is not null) return _format;
        var settings = _settings.Current;
        _format = new CanvasTextFormat
        {
            FontFamily = ResolveFontFamily(settings.TerminalFontFamily),
            FontSize = (float)Math.Clamp(settings.TerminalFontSize, 8, 32),
            WordWrapping = CanvasWordWrapping.NoWrap,
            Options = CanvasDrawTextOptions.EnableColorFont,
        };
        using var layout = new CanvasTextLayout(CanvasDevice.GetSharedDevice(), new string('M', 20), _format, 10000, 1000);
        _cellWidth = layout.LayoutBounds.Width / 20;
        _cellHeight = Math.Ceiling(layout.LayoutBounds.Height * 1.08);
        _baseline = (_cellHeight - layout.LayoutBounds.Height) / 2;
        return _format;
    }

    /// <summary>
    /// DirectWrite takes one family name, not a CSS-style list: use the first one installed, so the
    /// grid never falls back to a proportional font.
    /// </summary>
    private static string ResolveFontFamily(string? setting)
    {
        var installed = new HashSet<string>(CanvasTextFormat.GetSystemFontFamilies(), StringComparer.OrdinalIgnoreCase);
        var wanted = (string.IsNullOrWhiteSpace(setting) ? "Cascadia Mono, Consolas" : setting)
            .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Concat(["Cascadia Mono", "Consolas", "Courier New"]);
        return wanted.FirstOrDefault(installed.Contains) ?? "Consolas";
    }

    private void UpdateSize()
    {
        if (_terminal is null || ActualWidth <= 0 || ActualHeight <= 0 || !_canvas.IsLoaded) return;
        Format();
        var columns = Math.Max(10, (int)((ActualWidth - Inset * 2 - 12) / _cellWidth));
        var rows = Math.Max(3, (int)((ActualHeight - Inset * 2) / _cellHeight));
        _terminal.Resize(columns, rows);
        UpdateScrollBar();
    }

    private void UpdateScrollBar()
    {
        if (_terminal is null) return;
        var screen = _terminal.Screen;
        int scrollback, rows;
        lock (screen.SyncRoot) { scrollback = screen.ScrollbackCount; rows = screen.Rows; }
        _scrollOffset = Math.Clamp(_scrollOffset, 0, scrollback);
        _scrollBar.Visibility = scrollback > 0 ? Visibility.Visible : Visibility.Collapsed;
        _scrollBar.Minimum = 0;
        _scrollBar.Maximum = scrollback;
        _scrollBar.ViewportSize = rows;
        _scrollBar.LargeChange = rows;
        _scrollBar.Value = scrollback - _scrollOffset;
    }

    private void UpdateColors()
    {
        var dark = ActualTheme == ElementTheme.Dark;
        _palette = dark ? Palette.Dark : Palette.Light;
        // Looked up for this view's theme: the app-wide lookup keeps the theme the app started with.
        _root.Background = D1V.App.Shell.WindowChrome.ThemeResource<Brush>(this, "TerminalBackgroundBrush");
        if (_exitBar is not null) _exitBar.Background = D1V.App.Shell.WindowChrome.ThemeResource<Brush>(this, "CardBackgroundFillColorDefaultBrush");
        _background = ((SolidColorBrush)_root.Background).Color;
        _foreground = dark ? Color.FromArgb(255, 0xE6, 0xE6, 0xE6) : Color.FromArgb(255, 0x1F, 0x1F, 0x1F);
        var accent = (Color)Application.Current.Resources["SystemAccentColor"];
        _cursorColor = accent;
        _selectionColor = Color.FromArgb(0x66, accent.R, accent.G, accent.B);
        if (Application.Current.Resources.TryGetValue("TerminalBackgroundBrush", out var b) && b is SolidColorBrush brush) _background = brush.Color;
    }

    // MARK: - Drawing

    private void OnDraw(CanvasControl sender, CanvasDrawEventArgs args)
    {
        if (_terminal is null) return;
        var format = Format();
        var ds = args.DrawingSession;
        ds.Clear(_background);
        var screen = _terminal.Screen;
        lock (screen.SyncRoot)
        {
            _drawnVersion = screen.Version;
            var rows = screen.Rows;
            var firstLine = screen.ScrollbackCount - _scrollOffset;
            var (selStart, selEnd) = SelectionRange();
            for (var row = 0; row < rows; row++)
            {
                var index = firstLine + row;
                if (index < 0 || index >= screen.TotalLines) continue;
                DrawLine(ds, format, screen.GetLine(index), index, Inset + row * _cellHeight, selStart, selEnd, screen.ReverseVideo);
            }
            if (_scrollOffset == 0 && screen.CursorVisible)
            {
                var x = Inset + screen.CursorX * _cellWidth;
                var y = Inset + screen.CursorY * _cellHeight;
                var rect = new Rect(x, y, _cellWidth, _cellHeight);
                if (_focused) ds.FillRectangle(rect, Color.FromArgb(0xB0, _cursorColor.R, _cursorColor.G, _cursorColor.B));
                else ds.DrawRectangle(rect, _cursorColor, 1);
                // Keep the IME window next to the cursor.
                _input.Margin = new Thickness(x, y, 0, 0);
            }
        }
    }

    private void DrawLine(CanvasDrawingSession ds, CanvasTextFormat format, TerminalLine line, int lineIndex, double y,
        BufferPoint? selStart, BufferPoint? selEnd, bool reverseScreen)
    {
        var cells = line.Cells;
        var run = new System.Text.StringBuilder();
        var runStart = 0;
        Color runColor = default;
        CellFlags runFlags = 0;

        void FlushRun()
        {
            if (run.Length == 0) return;
            var text = run.ToString();
            if (!string.IsNullOrWhiteSpace(text))
            {
                using var layout = new CanvasTextLayout(ds, text, format, 100000, (float)_cellHeight);
                if ((runFlags & CellFlags.Bold) != 0) layout.SetFontWeight(0, text.Length, Microsoft.UI.Text.FontWeights.Bold);
                if ((runFlags & CellFlags.Italic) != 0) layout.SetFontStyle(0, text.Length, Windows.UI.Text.FontStyle.Italic);
                if ((runFlags & (CellFlags.Underline | CellFlags.DoubleUnderline)) != 0) layout.SetUnderline(0, text.Length, true);
                if ((runFlags & CellFlags.Strikethrough) != 0) layout.SetStrikethrough(0, text.Length, true);
                ds.DrawTextLayout(layout, (float)(Inset + runStart * _cellWidth), (float)(y + _baseline), runColor);
            }
            run.Clear();
        }

        for (var col = 0; col < cells.Length; col++)
        {
            var cell = cells[col];
            if ((cell.Flags & CellFlags.WideTrail) != 0) continue;
            var (fg, bg) = CellColors(cell, reverseScreen);
            var width = (cell.Flags & CellFlags.Wide) != 0 ? 2 : 1;
            var selected = selStart is { } s && selEnd is { } e && new BufferPoint(lineIndex, col) >= s && new BufferPoint(lineIndex, col) < e;
            if (bg != _background) ds.FillRectangle((float)(Inset + col * _cellWidth), (float)y, (float)(_cellWidth * width), (float)_cellHeight, bg);
            if (selected) ds.FillRectangle((float)(Inset + col * _cellWidth), (float)y, (float)(_cellWidth * width), (float)_cellHeight, _selectionColor);

            // Wide characters and anything outside ASCII get their own run so the grid stays aligned.
            var simple = width == 1 && cell.Code < 0x2500 && cell.Combining is null;
            var flags = cell.Flags & (CellFlags.Bold | CellFlags.Italic | CellFlags.Underline | CellFlags.DoubleUnderline | CellFlags.Strikethrough);
            if (!simple || fg != runColor || flags != runFlags || run.Length == 0)
            {
                FlushRun();
                runStart = col;
                runColor = fg;
                runFlags = flags;
            }
            run.Append((cell.Flags & CellFlags.Invisible) != 0 ? " " : cell.Text);
            if (!simple) FlushRun();
        }
        FlushRun();
    }

    private (Color Fg, Color Bg) CellColors(TerminalCell cell, bool reverseScreen)
    {
        var fg = Resolve(cell.Foreground, _foreground);
        var bg = Resolve(cell.Background, _background);
        if ((cell.Flags & CellFlags.Bold) != 0 && cell.Foreground.IsIndexed && cell.Foreground.Index < 8) fg = _palette[cell.Foreground.Index + 8];
        if ((cell.Flags & CellFlags.Dim) != 0) fg = Color.FromArgb(0xA0, fg.R, fg.G, fg.B);
        var inverse = ((cell.Flags & CellFlags.Inverse) != 0) ^ reverseScreen;
        return inverse ? (bg, fg) : (fg, bg);
    }

    private Color Resolve(TermColor color, Color fallback)
    {
        if (color.IsDefault) return fallback;
        if (color.IsRgb) return Color.FromArgb(255, color.R, color.G, color.B);
        var i = color.Index;
        if (i < 16) return _palette[i];
        if (i < 232)
        {
            i -= 16;
            static byte Level(int v) => (byte)(v == 0 ? 0 : 55 + v * 40);
            return Color.FromArgb(255, Level(i / 36), Level(i / 6 % 6), Level(i % 6));
        }
        var gray = (byte)(8 + (i - 232) * 10);
        return Color.FromArgb(255, gray, gray, gray);
    }

    // MARK: - Keyboard and text

    private static TerminalModifiers Modifiers()
    {
        static bool Down(VirtualKey key) => (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) != 0;
        var m = TerminalModifiers.None;
        if (Down(VirtualKey.Shift)) m |= TerminalModifiers.Shift;
        if (Down(VirtualKey.Control)) m |= TerminalModifiers.Control;
        if (Down(VirtualKey.Menu)) m |= TerminalModifiers.Alt;
        return m;
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (_terminal is null || _composing) return;
        var modifiers = Modifiers();
        var ctrl = (modifiers & TerminalModifiers.Control) != 0;
        var shift = (modifiers & TerminalModifiers.Shift) != 0;

        // Copy/paste: Ctrl+Shift+C/V always; Ctrl+C copies only when there is a selection (else it is ^C).
        if (ctrl && e.Key == VirtualKey.C && (shift || HasSelection)) { CopySelection(); e.Handled = true; return; }
        if (ctrl && e.Key == VirtualKey.V) { _ = PasteAsync(); e.Handled = true; return; }
        if (shift && e.Key == VirtualKey.Insert) { _ = PasteAsync(); e.Handled = true; return; }
        // Ctrl+Plus, Ctrl+Minus and Ctrl+0 change the font size: the same setting the Settings page edits.
        if (ctrl && e.Key is VirtualKey.Add or (VirtualKey)187) { ChangeFontSize(+1); e.Handled = true; return; }
        if (ctrl && e.Key is VirtualKey.Subtract or (VirtualKey)189) { ChangeFontSize(-1); e.Handled = true; return; }
        if (ctrl && e.Key is VirtualKey.Number0 or VirtualKey.NumberPad0) { ChangeFontSize(null); e.Handled = true; return; }
        // Leave app shortcuts (Ctrl+Tab, Ctrl+J, Ctrl+Shift+...) to the window. Ctrl+F6 is the way out of the
        // terminal by keyboard: Tab and F6 belong to the shell's programs.
        if (ctrl && (e.Key is VirtualKey.Tab or VirtualKey.F6 || (shift && e.Key is VirtualKey.D or VirtualKey.F))) return;
        if (shift && e.Key is VirtualKey.PageUp or VirtualKey.PageDown)
        {
            ScrollBy(e.Key == VirtualKey.PageUp ? _terminal.Screen.Rows - 1 : -(_terminal.Screen.Rows - 1));
            e.Handled = true;
            return;
        }

        var key = e.Key switch
        {
            VirtualKey.Up => TerminalKey.Up, VirtualKey.Down => TerminalKey.Down, VirtualKey.Left => TerminalKey.Left, VirtualKey.Right => TerminalKey.Right,
            VirtualKey.Home => TerminalKey.Home, VirtualKey.End => TerminalKey.End, VirtualKey.PageUp => TerminalKey.PageUp, VirtualKey.PageDown => TerminalKey.PageDown,
            VirtualKey.Insert => TerminalKey.Insert, VirtualKey.Delete => TerminalKey.Delete, VirtualKey.Back => TerminalKey.Backspace,
            VirtualKey.Tab => TerminalKey.Tab, VirtualKey.Enter => TerminalKey.Enter, VirtualKey.Escape => TerminalKey.Escape,
            >= VirtualKey.F1 and <= VirtualKey.F12 => TerminalKey.F1 + (e.Key - VirtualKey.F1),
            _ => TerminalKey.None,
        };
        string? sequence = null;
        if (key != TerminalKey.None) sequence = TerminalInput.EncodeKey(key, modifiers, _terminal.Screen.ApplicationCursorKeys);
        else if (ctrl || (modifiers & TerminalModifiers.Alt) != 0)
        {
            if (KeyChar(e.Key, shift) is { } ch) sequence = TerminalInput.EncodeControlChar(ch, modifiers);
        }
        if (sequence is null) return;
        Send(sequence);
        e.Handled = true;
    }

    private static char? KeyChar(VirtualKey key, bool shift) => key switch
    {
        >= VirtualKey.A and <= VirtualKey.Z => (char)('a' + (key - VirtualKey.A)),
        >= VirtualKey.Number0 and <= VirtualKey.Number9 => (char)('0' + (key - VirtualKey.Number0)),
        VirtualKey.Space => ' ',
        (VirtualKey)219 => shift ? '{' : '[',
        (VirtualKey)220 => shift ? '|' : '\\',
        (VirtualKey)221 => shift ? '}' : ']',
        (VirtualKey)189 => shift ? '_' : '-',
        (VirtualKey)191 => shift ? '?' : '/',
        _ => null,
    };

    private void OnTextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_composing) FlushInput();
    }

    /// <summary>Typed or committed (IME) text goes to the shell; the box is emptied again.</summary>
    private void FlushInput()
    {
        var text = _input.Text;
        if (string.IsNullOrEmpty(text)) return;
        _input.Text = "";
        Send(text);
    }

    private void Send(string text)
    {
        if (_terminal is null) return;
        _lastTypedUtc = DateTime.UtcNow;
        ClearSelection();
        if (_scrollOffset != 0) { _scrollOffset = 0; UpdateScrollBar(); }
        _terminal.Send(text);
    }

    private bool _confirmingPaste;

    private async Task PasteAsync()
    {
        if (_terminal is null || _confirmingPaste) return;
        string text;
        try
        {
            var content = Clipboard.GetContent();
            if (!content.Contains(StandardDataFormats.Text)) return;
            text = await content.GetTextAsync();
        }
        catch (Exception e)
        {
            // Another app holds the clipboard (CLIPBRD_E_CANT_OPEN): nothing is pasted.
            Diagnostics.Log($"terminal paste: {e.Message}");
            return;
        }
        if (_terminal is null) return;
        // Without bracketed paste every line break runs the line before it: ask first.
        if (TerminalInput.PasteNeedsConfirmation(text, _terminal.Screen.BracketedPaste) && !await ConfirmPasteAsync(text)) return;
        if (_terminal is null) return;
        Send(TerminalInput.EncodePaste(text, _terminal.Screen.BracketedPaste));
    }

    private async Task<bool> ConfirmPasteAsync(string text)
    {
        if (XamlRoot is null) return false;
        _confirmingPaste = true;
        try
        {
            var lines = text.Replace("\r\n", "\n").TrimEnd('\n', '\r').Split('\n', '\r');
            var preview = string.Join("\n", lines.Take(12)) + (lines.Length > 12 ? "\n…" : "");
            var dialog = new ContentDialog
            {
                Title = Loc.Format("Terminal_PasteTitle", lines.Length),
                Content = new StackPanel
                {
                    Spacing = 8,
                    Children =
                    {
                        new TextBlock { Text = Loc.Get("Terminal_PasteMessage"), TextWrapping = TextWrapping.Wrap },
                        new ScrollViewer
                        {
                            MaxHeight = 220,
                            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                            Content = new TextBlock { Text = preview, FontFamily = new FontFamily("Cascadia Mono, Consolas"), IsTextSelectionEnabled = true },
                        },
                    },
                },
                PrimaryButtonText = Loc.Get("Terminal_PasteConfirm"),
                CloseButtonText = Loc.Get("Terminal_PasteCancel"),
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
                RequestedTheme = ActualTheme,
            };
            return await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary;
        }
        catch (Exception e)
        {
            Diagnostics.Log($"terminal paste confirm: {e.Message}");
            return false;
        }
        finally
        {
            _confirmingPaste = false;
            FocusTerminal();
        }
    }

    private void SetFocused(bool focused)
    {
        _focused = focused;
        if (_terminal is not null && TerminalInput.EncodeFocus(_terminal.Screen, focused) is { } seq) _terminal.Send(seq);
        Invalidate();
    }

    // MARK: - Mouse, wheel, selection

    private BufferPoint PointAt(Point p)
    {
        var screen = _terminal!.Screen;
        var col = Math.Clamp((int)((p.X - Inset) / _cellWidth), 0, screen.Columns);
        var row = Math.Clamp((int)((p.Y - Inset) / _cellHeight), 0, screen.Rows - 1);
        return new BufferPoint(screen.ScrollbackCount - _scrollOffset + row, col);
    }

    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        FocusTerminal();
        if (_terminal is null) return;
        var point = e.GetCurrentPoint(_root);
        if (!point.Properties.IsLeftButtonPressed) return;
        lock (_terminal.Screen.SyncRoot) _selectionAnchor = _selectionEnd = PointAt(point.Position);
        _selecting = _root.CapturePointer(e.Pointer);
        Invalidate();
    }

    private void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_selecting || _terminal is null) return;
        var position = e.GetCurrentPoint(_root).Position;
        // Dragging past the edges scrolls the scrollback.
        if (position.Y < 0) ScrollBy(1);
        else if (position.Y > _root.ActualHeight) ScrollBy(-1);
        lock (_terminal.Screen.SyncRoot) _selectionEnd = PointAt(position);
        Invalidate();
    }

    private void OnPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_selecting) return;
        _selecting = false;
        _root.ReleasePointerCapture(e.Pointer);
        if (_selectionAnchor == _selectionEnd) ClearSelection();
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (_terminal is null) return;
        lock (_terminal.Screen.SyncRoot) (_selectionAnchor, _selectionEnd) = _terminal.Screen.WordAt(PointAt(e.GetPosition(_root)));
        Invalidate();
    }

    private void OnRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        var menu = new MenuFlyout();
        var copy = new MenuFlyoutItem { Text = Loc.Get("Terminal_Copy"), Icon = new FontIcon { Glyph = "" }, IsEnabled = HasSelection, KeyboardAcceleratorTextOverride = "Ctrl+Shift+C" };
        copy.Click += (_, _) => CopySelection();
        var paste = new MenuFlyoutItem { Text = Loc.Get("Terminal_Paste"), Icon = new FontIcon { Glyph = "" }, KeyboardAcceleratorTextOverride = "Ctrl+V" };
        paste.Click += (_, _) => _ = PasteAsync();
        var clear = new MenuFlyoutItem { Text = Loc.Get("Terminal_Clear"), Icon = new FontIcon { Glyph = "" }, IsEnabled = CanClearShell() };
        clear.Click += (_, _) => ClearScreen();
        menu.Items.Add(copy);
        menu.Items.Add(paste);
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(clear);
        menu.ShowAt(_root, e.GetPosition(_root));
        e.Handled = true;
    }

    private void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        if (_terminal is null) return;
        var point = e.GetCurrentPoint(_root);
        var delta = point.Properties.MouseWheelDelta;
        if (delta == 0) return;
        var up = delta > 0;
        var lines = Math.Max(1, Math.Abs(delta) / 40);
        string? sequence;
        lock (_terminal.Screen.SyncRoot)
        {
            var cell = PointAt(point.Position);
            sequence = TerminalInput.EncodeWheel(_terminal.Screen, up, cell.Column, cell.Line - (_terminal.Screen.ScrollbackCount - _scrollOffset), lines);
        }
        if (sequence is not null) _terminal.Send(sequence);
        else ScrollBy(up ? lines : -lines);
        e.Handled = true;
    }

    private void ScrollBy(int lines)
    {
        if (_terminal is null) return;
        var max = _terminal.Screen.ScrollbackCount;
        var next = Math.Clamp(_scrollOffset + lines, 0, max);
        if (next == _scrollOffset) return;
        _scrollOffset = next;
        UpdateScrollBar();
        Invalidate();
    }

    private (BufferPoint?, BufferPoint?) SelectionRange()
    {
        if (_selectionAnchor is not { } a || _selectionEnd is not { } b || a == b) return (null, null);
        return a < b ? (a, b) : (b, a);
    }

    private bool HasSelection => SelectionRange().Item1 is not null;

    private void ClearSelection()
    {
        if (_selectionAnchor is null) return;
        _selectionAnchor = _selectionEnd = null;
        Invalidate();
    }

    /// <summary>When the user last sent keys to the shell: a clear is not sent right after typing.</summary>
    private DateTime _lastTypedUtc = DateTime.MinValue;

    /// <summary>The clear input now, or null when it must not be sent (see <see cref="TerminalClear.ClearInputWhenIdle"/>).</summary>
    private string? ClearInput()
    {
        if (_terminal is not { ProcessId: { } pid } terminal) return null;
        var recentlyTyped = DateTime.UtcNow - _lastTypedUtc < TimeSpan.FromSeconds(1);
        return TerminalClear.ClearInputWhenIdle(terminal.Screen, terminal.ShellExecutable, ChildProcesses.HasAny(pid, terminal.ShellExecutable), recentlyTyped);
    }

    private bool CanClearShell() => ClearInput() is not null;

    /// <summary>
    /// Clear (context menu): the shell clears its own screen and scrollback (Ctrl+L in PowerShell and Git Bash,
    /// <c>cls</c> in cmd), then our scrollback is dropped once that output has arrived. The screen is never
    /// cleared on its own: ConPTY keeps its own screen and cursor, and a clear only here leaves the next output
    /// at the wrong row. Not offered while a program runs under the shell, so input never reaches it.
    /// </summary>
    private void ClearScreen()
    {
        // Checked again here: the user may have typed since the menu opened.
        if (_terminal is not { } terminal || ClearInput() is not { } input) return;
        ClearSelection();
        terminal.Send(input);
        // The shell's clear is output that arrives after the keys; our scrollback goes once it has settled.
        var settle = DispatcherQueue.CreateTimer();
        settle.Interval = TimeSpan.FromMilliseconds(300);
        settle.IsRepeating = false;
        settle.Tick += (_, _) =>
        {
            TerminalClear.DropScrollback(terminal.Screen);
            _scrollOffset = 0;
            UpdateScrollBar();
            Invalidate();
        };
        settle.Start();
    }

    /// <summary>Changes the font size by <paramref name="step"/> points, or resets it to the default when null. Kept within 8 to 32.</summary>
    private void ChangeFontSize(int? step)
    {
        var defaultSize = new AppSettings().TerminalFontSize;
        _settings.Update(s => s.TerminalFontSize = step is { } delta
            ? Math.Clamp(Math.Round(s.TerminalFontSize) + delta, 8, 32)
            : defaultSize);
    }

    private void CopySelection()
    {
        if (_terminal is null || SelectionRange() is not ({ } start, { } end)) return;
        string text;
        lock (_terminal.Screen.SyncRoot) text = _terminal.Screen.GetText(start, end);
        var package = new DataPackage();
        package.SetText(text.Replace("\n", "\r\n"));
        Clipboard.SetContent(package);
        ClearSelection();
    }
}

/// <summary>The 16 ANSI colours (Campbell, as in Windows Terminal; a lighter set for light mode).</summary>
internal static class Palette
{
    private static Color C(uint rgb) => Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    public static readonly Color[] Dark =
    [
        C(0x0C0C0C), C(0xC50F1F), C(0x13A10E), C(0xC19C00), C(0x0037DA), C(0x881798), C(0x3A96DD), C(0xCCCCCC),
        C(0x767676), C(0xE74856), C(0x16C60C), C(0xF9F1A5), C(0x3B78FF), C(0xB4009E), C(0x61D6D6), C(0xF2F2F2),
    ];

    public static readonly Color[] Light =
    [
        C(0x000000), C(0xC50F1F), C(0x107C10), C(0x9A6700), C(0x0037DA), C(0x881798), C(0x0E7490), C(0x6E6E6E),
        C(0x5E5E5E), C(0xD13438), C(0x13A10E), C(0x8A6A00), C(0x3B78FF), C(0xB4009E), C(0x0891B2), C(0x1F1F1F),
    ];
}
