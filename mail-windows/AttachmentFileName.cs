namespace NeutboMail;

internal static class AttachmentFileName
{
    private const int MaximumLength = 255;
    private const string InvalidCharacters = "<>:\"/\\|?*";

    internal static string Suggest(string displayName)
    {
        var cleaned = string.Concat(displayName.Where(character => !IsDirectionControl(character))
            .Select(character => char.IsControl(character) || InvalidCharacters.Contains(character) ? '_' : character));
        cleaned = LimitLength(cleaned.Trim().TrimEnd(' ', '.'));
        if (cleaned.Length == 0) return "附件";

        int dot = cleaned.IndexOf('.');
        string stem = (dot < 0 ? cleaned : cleaned[..dot]).TrimEnd(' ').ToUpperInvariant();
        return IsDeviceName(stem) ? LimitLength("_" + cleaned) : cleaned;
    }

    private static string LimitLength(string name)
    {
        if (name.Length <= MaximumLength) return name;
        int dot = name.LastIndexOf('.');
        string extension = dot > 0 && name.Length - dot <= MaximumLength - 2 ? name[dot..] : "";
        int end = MaximumLength - extension.Length;
        if (char.IsHighSurrogate(name[end - 1]) && char.IsLowSurrogate(name[end])) end--;
        return name[..end].TrimEnd(' ', '.') + extension;
    }

    private static bool IsDeviceName(string stem) =>
        stem is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$" ||
        (stem.Length == 4 && stem[..3] is ("COM" or "LPT") && "123456789¹²³".Contains(stem[3]));

    private static bool IsDirectionControl(char character) =>
        character is '\u061c' or '\u200e' or '\u200f' or (>= '\u202a' and <= '\u202e') or (>= '\u2066' and <= '\u2069');
}
