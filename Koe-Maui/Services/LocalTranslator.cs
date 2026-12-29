using System.Runtime.InteropServices;
using System.Text;

namespace Koe.Services;

public sealed class LocalTranslator
{
    static readonly SemaphoreSlim Worker = new(1, 1);

    public async Task<TranslationResult> TranslateAsync(string text, ConversationLanguage source,
        ConversationLanguage target, CancellationToken ct, ImageAttachment? image = null,
        Action<TranslationPreview>? preview = null, bool readings = true)
    {
#if IOS
        await Worker.WaitAsync(ct);
        try
        {
            return await Task.Run(() =>
            {
                string Reading(string value, ConversationLanguage language)
                {
                    if (!readings || !value.Any(c => char.IsLetter(c) && c >= 0x370)) return "";
                    ct.ThrowIfCancellationRequested();
                    bool japanese = string.Equals(language.Code.Split('-')[0], "ja", StringComparison.OrdinalIgnoreCase);
                    var pointer = japanese ? koe_japanese_reading(value) : koe_latin_reading(value);
                    var reading = pointer == IntPtr.Zero ? "" : Take(pointer);

                    return IsLatinReading(value, reading) ? reading : "";
                }

                string Translate(string value, ConversationLanguage from, ConversationLanguage to, Action<string> report)
                    => Run($"You are a professional {from.Name} ({from.Code}) to {to.Name} ({to.Code}) translator. " +
                        $"Preserve the source meaning and tone. Write only the {to.Name} translation.\n" +
                        $"Translate the following {from.Name} text into {to.Name}:\n\n{EscapePromptText(value)}", report, ct);

                ImageTextTranslation? photo = null;
                if (image is not null)
                {
                    ct.ThrowIfCancellationRequested();
                    var raw = Take(koe_ocr(image.Bytes, image.Bytes.Length, source.Culture));
                    if (raw.Length > 0)
                    {
                        var code = ConversationLanguage.ResolveSelectedCode(Take(koe_language(raw)), source, target);
                        var (from, to) = code == target.Code ? (target, source) : (source, target);
                        var result = Translate(raw, from, to, part => preview?.Invoke(new("", part)));
                        photo = new(from.Code, to.Code, raw, result, Reading(raw, from), Reading(result, to));
                    }
                }
                if (string.IsNullOrWhiteSpace(text)) return new TranslationResult("", "", "", "", photo);
                var output = Translate(text, source, target, part => preview?.Invoke(new(part, photo?.Translation ?? "")));
                preview?.Invoke(new(output, photo?.Translation ?? ""));
                var corrected = text;
                if (!IsSingleLatinWord(text))
                {
                    try
                    {
                        corrected = Run($"Proofread this {source.Name} text. Correct spelling and grammar only. " +
                            $"Keep the same language, meaning, names and numbers. Return only the text.\n\n{EscapePromptText(text)}", null, ct);
                        var detected = Take(koe_language(corrected));
                        if (detected.Length > 0 && !detected.Split('-')[0].Equals(source.Code.Split('-')[0], StringComparison.OrdinalIgnoreCase))
                            corrected = text;
                    }
                    catch (InvalidOperationException)
                    {
                        // A failed proofreading pass should not discard a successful translation.
                        corrected = text;
                    }
                }
                return new TranslationResult(output, Reading(corrected, source), Reading(output, target), corrected, photo);
            }, ct);
        }
        finally { Worker.Release(); }
#else
        throw new PlatformNotSupportedException("Local translation requires the iOS build.");
#endif
    }

    // Readings may contain punctuation and numbers. Every letter must be Latin.
    internal static bool IsLatinReading(string original, string reading)
    {
        if (string.IsNullOrWhiteSpace(reading) || string.Equals(original.Trim(), reading.Trim(), StringComparison.OrdinalIgnoreCase))
            return false;

        bool hasLetters = false;
        foreach (var rune in reading.EnumerateRunes())
        {
            if (!Rune.IsLetter(rune)) continue;
            hasLetters = true;
            if (rune.Value is not (>= 'A' and <= 'Z' or >= 'a' and <= 'z' or
                >= 0x00C0 and <= 0x02AF or >= 0x1D00 and <= 0x1DBF or >= 0x1E00 and <= 0x1EFF or
                >= 0x2C60 and <= 0x2C7F or >= 0xA720 and <= 0xA7FF or >= 0xAB30 and <= 0xAB6F))
                return false;
        }
        return hasLetters;
    }

#if IOS
    static bool IsSingleLatinWord(string text)
    {
        var word = text.Trim().TrimEnd('.', '!', '?');
        return word.All(char.IsLetter) && IsLatinReading("", word);
    }

    static string EscapePromptText(string input) => input
        .Replace("\0", " ")
        .Replace("<start_of_turn>", "‹start_of_turn›")
        .Replace("<end_of_turn>", "‹end_of_turn›")
        .Replace("<start_of_image>", "‹start_of_image›")
        .Replace("<end_of_image>", "‹end_of_image›")
        .Replace("<bos>", "‹bos›").Replace("<eos>", "‹eos›");

    static string Run(string request, Action<string>? preview, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        var path = Foundation.NSBundle.MainBundle.PathForResource("koe", "gguf")
            ?? throw new InvalidOperationException("The local model is missing from this build.");
        var prompt = $"<bos><start_of_turn>user\n{request}<end_of_turn>\n<start_of_turn>model\n";
        var session = koe_open(path, prompt, out int error);
        if (session == IntPtr.Zero)
            throw new InvalidOperationException(error == -2 ? "Please split this message or crop the photo." : "Cannot load the local translation model.");
        try
        {
            using var output = new MemoryStream();
            byte[] piece = new byte[1024];
            for (int i = 0; i < 640;)
            {
                ct.ThrowIfCancellationRequested();
                int n = koe_step(session, piece, piece.Length);
                if (n == -2) continue;
                if (n == 0 && output.Length > 0)
                {
                    var result = Encoding.UTF8.GetString(output.ToArray()).Trim();
                    if (result.Length > 0) return result;
                }
                if (n <= 0) throw new InvalidOperationException("Local generation failed. Please retry.");
                output.Write(piece, 0, n);
                if (++i % 4 == 0 && preview != null)
                    preview(Encoding.UTF8.GetString(output.GetBuffer(), 0, (int)output.Length).TrimEnd('�'));
            }
            throw new InvalidOperationException("The translation was too long. Please split your message.");
        }
        finally { koe_close(session); }
    }

    static string Take(IntPtr pointer)
    {
        if (pointer == IntPtr.Zero) throw new InvalidOperationException("Could not read this photo.");
        try { return Marshal.PtrToStringUTF8(pointer)?.Trim() ?? ""; }
        finally { koe_free(pointer); }
    }

    [DllImport("__Internal")] static extern IntPtr koe_open(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string path, [MarshalAs(UnmanagedType.LPUTF8Str)] string prompt, out int error);
    [DllImport("__Internal")] static extern int koe_step(IntPtr session, [Out] byte[] piece, int capacity);
    [DllImport("__Internal")] static extern void koe_close(IntPtr session);
    [DllImport("__Internal")] static extern IntPtr koe_ocr(byte[] bytes, int length, [MarshalAs(UnmanagedType.LPUTF8Str)] string language);
    [DllImport("__Internal")] static extern IntPtr koe_language([MarshalAs(UnmanagedType.LPUTF8Str)] string text);
    [DllImport("__Internal")] static extern IntPtr koe_japanese_reading([MarshalAs(UnmanagedType.LPUTF8Str)] string text);
    [DllImport("__Internal")] static extern IntPtr koe_latin_reading([MarshalAs(UnmanagedType.LPUTF8Str)] string text);
    [DllImport("__Internal")] static extern void koe_free(IntPtr pointer);
#endif
}
