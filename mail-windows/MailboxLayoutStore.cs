using System.IO;
using System.Text.Json;

namespace NeutboMail;

internal sealed record MailboxLayout(bool ReaderBelow = false, bool CompactList = false,
    double ListWidth = 352, double ListHeight = 224)
{
    internal const double MinListWidth = 270;
    internal const double MaxListWidth = 620;
    internal const double MinListHeight = 144;
    internal const double MaxListHeight = 520;

    internal MailboxLayout Fit() => this with
    {
        ListWidth = Normalize(ListWidth, MinListWidth, MaxListWidth, 352),
        ListHeight = Normalize(ListHeight, MinListHeight, MaxListHeight, 224)
    };

    private static double Normalize(double value, double minimum, double maximum, double fallback) =>
        double.IsFinite(value) ? Math.Clamp(value, minimum, maximum) : fallback;
}

internal sealed class MailboxLayoutStore(string? path = null)
{
    private readonly string file = path ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        MailApi.LocalStorageFolder, "desktop-layout.json");

    internal MailboxLayout Load()
    {
        try
        {
            return (JsonSerializer.Deserialize<MailboxLayout>(File.ReadAllBytes(file)) ?? new MailboxLayout()).Fit();
        }
        catch (Exception error) when (DraftStore.IsStorageError(error) || error is JsonException)
        {
            return new MailboxLayout();
        }
    }

    internal bool Save(MailboxLayout layout)
    {
        string temporary = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(layout.Fit()));
            File.Move(temporary, file, overwrite: true);
            return true;
        }
        catch (Exception error) when (DraftStore.IsStorageError(error))
        {
            return false;
        }
        finally
        {
            try { File.Delete(temporary); }
            catch (Exception error) when (DraftStore.IsStorageError(error)) { }
        }
    }
}
