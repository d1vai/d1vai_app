using D1V.App.Services;
using D1V.Platform.Tray;
using D1V.Workbench.Settings;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace D1V.App.Settings;

/// <summary>
/// The global shortcut: a button showing it, which records the next combination when pressed.
/// Esc cancels, Backspace or the clear button removes it, and a combination that cannot be a
/// global shortcut is said to be so while recording goes on.
/// </summary>
internal sealed partial class ShortcutRecorder : UserControl
{
    private readonly Button _record = new() { MinWidth = 160 };
    private readonly Button _clear = new() { Padding = new Thickness(8), MinWidth = 32, MinHeight = 32 };
    private readonly TextBlock _note = new() { TextWrapping = TextWrapping.Wrap, MaxWidth = 260, Visibility = Visibility.Collapsed };
    private string _gesture;
    private bool _recording;

    /// <summary>A new shortcut, or "" for none.</summary>
    public event Action<string>? Changed;

    /// <summary>Recording began or ended (the current shortcut is not to fire while it is typed again).</summary>
    public event Action<bool>? RecordingChanged;

    public ShortcutRecorder(string gesture, Style? noteStyle)
    {
        _gesture = HotkeyGesture.Parse(gesture)?.ToString() ?? "";
        if (noteStyle is not null) _note.Style = noteStyle;
        _clear.Content = new FontIcon { Glyph = "\uE894", FontSize = 12 };
        ToolTipService.SetToolTip(_clear, Loc.Get("Hotkey_Clear"));
        AutomationProperties.SetName(_clear, Loc.Get("Hotkey_Clear"));
        _record.Click += (_, _) => { if (!_recording) Start(); };
        _record.PreviewKeyDown += OnKey;
        // Space and Enter press a button on the way up: recorded, they must not start over.
        _record.PreviewKeyUp += (_, e) => { if (_recording) e.Handled = true; };
        _record.LostFocus += (_, _) => Stop();
        _clear.Click += (_, _) => { Stop(); Set(""); _record.Focus(FocusState.Programmatic); };
        Unloaded += (_, _) => Stop();

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        row.Children.Add(_record);
        row.Children.Add(_clear);
        var column = new StackPanel { Spacing = 4 };
        column.Children.Add(row);
        column.Children.Add(_note);
        Content = column;
        Show();
    }

    public string Gesture => _gesture;

    private void Start()
    {
        _recording = true;
        RecordingChanged?.Invoke(true);
        Note("Hotkey_RecordHint");
        Show(Loc.Get("Hotkey_Record"));
    }

    private void Stop()
    {
        if (!_recording) return;
        _recording = false;
        Note(null);
        Show();
        RecordingChanged?.Invoke(false);
    }

    private void Set(string gesture)
    {
        if (gesture == _gesture) return;
        _gesture = gesture;
        Show();
        Changed?.Invoke(gesture);
    }

    private void Show(string? recording = null)
    {
        var text = recording ?? (_gesture.Length == 0 ? Loc.Get("Hotkey_None") : _gesture);
        _record.Content = text;
        AutomationProperties.SetName(_record, Loc.Get("Hotkey_InputName") + ", " + text);
        // The accent frame says the next keys go here.
        if (_recording && Application.Current.Resources.TryGetValue("AccentButtonStyle", out var accent)) _record.Style = (Style)accent;
        else _record.ClearValue(StyleProperty);
        _clear.IsEnabled = _gesture.Length > 0;
    }

    private void Note(string? key)
    {
        _note.Text = key is null ? "" : Loc.Get(key);
        _note.Visibility = key is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private static bool Down(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        if (!_recording) return;
        var press = ShortcutRecording.Press((int)e.Key, Down(VirtualKey.Control), Down(VirtualKey.Menu), Down(VirtualKey.Shift),
            Down(VirtualKey.LeftWindows) || Down(VirtualKey.RightWindows));
        if (press.Kind == ShortcutKeyKind.Leave)
        {
            Stop();
            return;
        }
        e.Handled = true;
        switch (press.Kind)
        {
            case ShortcutKeyKind.Pending:
                Show(press.Text.Length == 0 ? Loc.Get("Hotkey_Record") : press.Text + "+\u2026");
                break;
            case ShortcutKeyKind.Invalid:
                Note("Hotkey_Invalid");
                Show(Loc.Get("Hotkey_Record"));
                break;
            case ShortcutKeyKind.Cancel:
                Stop();
                break;
            case ShortcutKeyKind.Clear:
                Stop();
                Set("");
                break;
            case ShortcutKeyKind.Accept:
                _recording = false;
                Note(null);
                Set(press.Text);
                Show();
                RecordingChanged?.Invoke(false);
                break;
        }
    }
}
