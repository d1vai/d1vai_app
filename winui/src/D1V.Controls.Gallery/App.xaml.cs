using Microsoft.UI.Xaml;

namespace D1V.Controls.Gallery;

public partial class App : Application
{
    private readonly GalleryOptions _options;
    private GalleryWindow? _window;

    public App(GalleryOptions options)
    {
        _options = options;
        InitializeComponent();
        UnhandledException += (_, e) =>
        {
            GalleryLog.Write("Unhandled: " + e.Exception);
            if (_options.Automated) Exit();
        };
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _window = new GalleryWindow(_options);
        _window.Activate();
    }
}
