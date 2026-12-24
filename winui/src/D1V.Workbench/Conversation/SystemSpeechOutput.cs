using D1V.Core.Workbench;
using Microsoft.UI.Dispatching;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.SpeechSynthesis;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Reads answers aloud with Windows.Media.SpeechSynthesis. The voice follows the answer's own
/// language (Core's <see cref="AnswerSpeaker.GuessLanguage"/>: Chinese, Japanese or Korean script),
/// else the system voice. Code blocks and table rules are left out by Core before it gets here.
/// One answer at a time: <see cref="Shared"/> is the app's speaker.
/// </summary>
public sealed class SystemSpeechOutput : ISpeechOutput
{
    private static AnswerSpeaker? _shared;
    private readonly DispatcherQueue _dispatcher;
    private SpeechSynthesizer? _synthesizer;
    private MediaPlayer? _player;
    private int _generation;

    private SystemSpeechOutput(DispatcherQueue dispatcher) => _dispatcher = dispatcher;

    /// <summary>The app's speaker; create it on the UI thread. Null when the system has no voice.</summary>
    public static AnswerSpeaker? Shared
    {
        get
        {
            if (_shared is not null) return _shared;
            if (!IsAvailable || DispatcherQueue.GetForCurrentThread() is not { } queue) return null;
            var output = new SystemSpeechOutput(queue);
            _shared = new AnswerSpeaker(output);
            output.Speaker = _shared;
            return _shared;
        }
    }

    public static bool IsAvailable
    {
        get
        {
            try { return SpeechSynthesizer.AllVoices.Count > 0; }
            catch (Exception) { return false; }
        }
    }

    private AnswerSpeaker? Speaker { get; set; }

    /// <summary>The voice for <paramref name="language"/> (a BCP 47 tag), or the default voice.</summary>
    public static VoiceInformation? Voice(string? language)
    {
        var voices = SpeechSynthesizer.AllVoices;
        if (language is { Length: > 0 })
        {
            var prefix = language.Split('-')[0];
            var match = voices.FirstOrDefault(v => string.Equals(v.Language, language, StringComparison.OrdinalIgnoreCase))
                ?? voices.FirstOrDefault(v => v.Language.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
            if (match is not null) return match;
        }
        return SpeechSynthesizer.DefaultVoice;
    }

    public async void Speak(string text, string? language)
    {
        var generation = ++_generation;
        try
        {
            _synthesizer ??= new SpeechSynthesizer();
            if (Voice(language) is { } voice) _synthesizer.Voice = voice;
            var stream = await _synthesizer.SynthesizeTextToStreamAsync(text);
            if (generation != _generation) return;
            _player ??= CreatePlayer();
            _player.Source = MediaSource.CreateFromStream(stream, stream.ContentType);
            _player.Play();
        }
        catch (Exception error)
        {
            // Read aloud that says nothing must say why.
            D1V.Controls.AsyncHandler.Report(error);
            if (generation == _generation) Finished();
        }
    }

    public void Stop()
    {
        _generation++;
        try
        {
            _player?.Pause();
            if (_player is not null) _player.Source = null;
        }
        catch (Exception) { }
    }

    private MediaPlayer CreatePlayer()
    {
        var player = new MediaPlayer { AudioCategory = MediaPlayerAudioCategory.Speech };
        player.MediaEnded += (_, _) => Finished();
        player.MediaFailed += (_, e) =>
        {
            _dispatcher.TryEnqueue(() => D1V.Controls.AsyncHandler.Report(new InvalidOperationException("Speech playback failed: " + e.ErrorMessage)));
            Finished();
        };
        return player;
    }

    private void Finished()
    {
        var generation = _generation;
        _dispatcher.TryEnqueue(() =>
        {
            if (generation == _generation) Speaker?.Finished();
        });
    }
}
