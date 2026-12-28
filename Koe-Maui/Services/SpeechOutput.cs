namespace Koe.Services;

public sealed class SpeechOutput(ISpeechPlayback native)
{
    public IReadOnlyList<PlaybackVoice> GetVoices(string code) => native.GetVoices(code);
    public Task SpeakAsync(string text, string code, string? voice)
    {
        native.Speak(text, code, voice);
        return Task.CompletedTask;
    }
    public void Stop() => native.Stop();
}
