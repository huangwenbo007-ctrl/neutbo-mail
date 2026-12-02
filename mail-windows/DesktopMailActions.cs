using System.IO;
using System.Windows;
using Microsoft.Win32;

namespace NeutboMail;

internal static class DesktopMailActions
{
    internal static string CopyAddress(string address)
    {
        try
        {
            Clipboard.SetText(address);
            return "已复制发件地址";
        }
        catch (System.Runtime.InteropServices.ExternalException)
        {
            return "剪贴板正忙，请重试。";
        }
    }

    internal static async Task<bool> SaveAttachmentAsync(Window window, MailAttachment attachment, MailApi api,
        IExternalMailbox? external, CancellationToken ct)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var name = string.Concat(attachment.DisplayName.Select(character => invalid.Contains(character) ? '_' : character));
        var dialog = new SaveFileDialog { FileName = name, Title = "保存邮件附件", OverwritePrompt = true };
        if (dialog.ShowDialog(window) != true) return false;

        var directory = Path.GetDirectoryName(dialog.FileName)!;
        var temporary = Path.Combine(directory, "." + Guid.NewGuid().ToString("N") + ".download");
        try
        {
            await using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, useAsync: true))
            {
                if (external == null) await api.DownloadAsync(attachment.Key, stream, ct);
                else await external.DownloadAsync(attachment.Key, stream, ct);
            }
            ct.ThrowIfCancellationRequested();
            File.Move(temporary, dialog.FileName, overwrite: true);
            return true;
        }
        finally
        {
            try { File.Delete(temporary); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    internal static bool CanReply(MailMessage? message) =>
        message is { Type: 0 } && !string.IsNullOrWhiteSpace(message.ReplyToEmail ?? message.SendEmail);
}
