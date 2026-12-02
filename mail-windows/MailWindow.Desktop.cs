using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace NeutboMail;

public partial class MailWindow
{
    private readonly record struct ReaderKey(string Account, string? Folder, uint Validity, long Id);
    private readonly Dictionary<ReaderKey, ReadMessageWindow> readers = new();
    private readonly Dictionary<Guid, ComposeWindow> editors = new();
    private bool closingWorkWindows;
    private bool signingOut;
    private bool rightClickOnMessage;

    private void MainWindow_Closing(object? sender, CancelEventArgs e) => e.Cancel = !CloseWorkWindows();

    private bool CloseWorkWindows()
    {
        if (editors.Values.Any(editor => editor.IsSending))
        {
            MailboxStatus.Text = "邮件正在发送，请等到显示发送结果。";
            return false;
        }
        if (!editors.Values.All(editor => editor.PreserveDraft()))
        {
            MailboxStatus.Text = "有草稿暂时无法保存。请先在写信窗口检查。";
            return false;
        }

        closingWorkWindows = true;
        try
        {
            foreach (var editor in editors.Values.ToArray()) editor.Close();
            foreach (var reader in readers.Values.ToArray()) reader.Close();
        }
        finally { closingWorkWindows = false; }
        return true;
    }

    private void EndWorkSession()
    {
        foreach (var reader in readers.Values.ToArray()) reader.Close();
        foreach (var editor in editors.Values)
            editor.SuspendSending("登录已结束。可以保存这封邮件为本机草稿。");
    }

    private void SuspendMailboxWindows(string address)
    {
        foreach (var entry in readers.Where(entry => entry.Key.Account.Equals(address, StringComparison.OrdinalIgnoreCase)).ToArray())
            entry.Value.Close();
        foreach (var editor in editors.Values.Where(editor => editor.SenderAddress.Equals(address, StringComparison.OrdinalIgnoreCase)))
            editor.SuspendSending("发件邮箱连接已变更。保存草稿后，从当前邮箱重新打开即可继续编辑。");
    }

    private void Messages_PreviewMouseRightButtonDown(object sender, MouseButtonEventArgs e)
    {
        var row = MessageRowAt(e.OriginalSource);
        rightClickOnMessage = row != null;
        if (row == null) return;
        if (!row.IsSelected) SelectOnlyRow(row);
        if (SingleSelection != null) row.Focus();
    }

    private void Messages_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        if (Messages.SelectedItem == null || (e.CursorLeft >= 0 && !rightClickOnMessage))
        {
            e.Handled = true;
            return;
        }
        UpdateDesktopCommands();
    }

    private void Messages_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || Keyboard.Modifiers != ModifierKeys.None || e.IsRepeat) return;
        e.Handled = true;
        OpenListItem(SingleSelection);
    }

    private void Messages_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount != 2 || IsSelectionCheckBox(e.OriginalSource) || MessageRowAt(e.OriginalSource) is not { } row) return;
        e.Handled = true;
        SelectOnlyRow(row);
        OpenListItem(Messages.ItemContainerGenerator.ItemFromContainer(row));
    }

    private ListBoxItem? MessageRowAt(object origin) =>
        origin is DependencyObject element ? ItemsControl.ContainerFromElement(Messages, element) as ListBoxItem : null;

    private void SelectOnlyRow(ListBoxItem row)
    {
        if (row.IsSelected && Messages.SelectedItems.Count == 1) return;
        Messages.SelectedItems.Clear();
        row.IsSelected = true;
    }

    private static bool IsSelectionCheckBox(object origin)
    {
        for (var visual = origin as Visual; visual != null; visual = VisualTreeHelper.GetParent(visual) as Visual)
        {
            if (visual is CheckBox) return true;
            if (visual is ListBoxItem) return false;
        }
        return false;
    }

    private void OpenMessage_Click(object sender, RoutedEventArgs e) => OpenListItem(SingleSelection);

    private void UpdateDesktopCommands()
    {
        if (OpenMessageButton == null) return;
        var item = SingleSelection;
        bool draft = item is MailDraft;
        bool mail = item is MailMessage;
        OpenMessageButton.IsEnabled = draft || mail;
        ReplyButton.IsEnabled = DesktopMailActions.CanReply(openedMessage);
        ForwardButton.IsEnabled = openedMessage != null;
        MenuOpenMessage.Header = draft ? "继续编辑" : "在新窗口打开";
        MenuOpenMessage.Visibility = draft || mail ? Visibility.Visible : Visibility.Collapsed;
        MenuReply.IsEnabled = ReplyButton.IsEnabled;
        MenuForward.IsEnabled = ForwardButton.IsEnabled;
        MenuReply.Visibility = MenuForward.Visibility = MenuMessageDivider.Visibility = mail ? Visibility.Visible : Visibility.Collapsed;
        MenuStar.Header = StarButton.Content;
        MenuStar.IsEnabled = StarButton.IsEnabled;
        MenuStar.Visibility = mail ? StarButton.Visibility : Visibility.Collapsed;
        MenuCopySender.Visibility = mail ? Visibility.Visible : Visibility.Collapsed;
        MenuCopySender.IsEnabled = !string.IsNullOrWhiteSpace(openedMessage?.SendEmail);
        UpdateTriageCommands();
    }

    private void OpenListItem(object? item)
    {
        if (closed || signingOut || account is not { } owner) return;
        if (item is MailDraft draft)
        {
            OpenComposer(draft);
            return;
        }
        if (item is not MailMessage message || CaptureSource(message) is not { } source) return;
        var key = new ReaderKey(source.Account.Email, message.ExternalFolder, message.ExternalUidValidity, message.EmailId);
        if (readers.TryGetValue(key, out var existing))
        {
            ActivateWorkWindow(existing);
            return;
        }
        var ready = ReferenceEquals(SingleSelection, message) ? openedMessage : null;
        var reader = new ReadMessageWindow(api, source, message, ready, session.Token, (detail, forward) =>
        {
            if (ReferenceEquals(account, owner))
                OpenComposer(MailDraft.FromMessage(detail, forward), source);
        })
        {
            ShowInTaskbar = ShowInTaskbar
        };
        readers.Add(key, reader);
        reader.MarkedRead += (_, _) =>
        {
            if (ReferenceEquals(SingleSelection, message) && openedMessage != null) openedMessage.Unread = 1;
            if (!closed) UpdateTriageCommands();
        };
        reader.Closed += (_, _) => readers.Remove(key);
        reader.Show();
    }

    private MailboxSource? CaptureSource(MailMessage message) =>
        message.Source ?? (ActiveAccount is { } active ? new MailboxSource(active, external) : null);

    private void OpenComposer(MailDraft draft, MailboxSource? source = null)
    {
        if (closed || signingOut || account is not { } owner || (source?.Account ?? ActiveAccount) is not { } sender) return;
        if (editors.TryGetValue(draft.Id, out var existing))
        {
            ActivateWorkWindow(existing);
            return;
        }
        var sendingMailbox = source == null ? external : source.Connection;
        var window = sendingMailbox == null
            ? new ComposeWindow(api, sender, draftStore, draft, session.Token)
            : new ComposeWindow(sendingMailbox.SendAsync, sender, draftStore, draft, session.Token);
        window.ShowInTaskbar = ShowInTaskbar;
        editors.Add(draft.Id, window);
        window.Closed += async (_, _) =>
        {
            editors.Remove(draft.Id);
            if (closed || closingWorkWindows || !ReferenceEquals(account, owner)) return;
            bool sameMailbox = ActiveAccount?.Email.Equals(sender.Email, StringComparison.OrdinalIgnoreCase) == true;
            if (sameMailbox && ((window.WasSent && folder == MailFolder.Sent) ||
                ((window.WasSent || window.DraftSaved) && folder == MailFolder.Drafts)))
                await LoadMessagesAsync(append: false);
            if (closed || !ReferenceEquals(account, owner)) return;
            if (window.WasSent)
            {
                MailboxStatus.Text = window.DeliveryNotice ?? "邮件已发送";
                if (window.DraftCleanupFailed) MailboxStatus.Text += "。此电脑的草稿暂未移除。";
            }
            else if (window.DraftSaved) MailboxStatus.Text = "草稿已保存在此电脑";
        };
        window.Show();
    }

    private static void ActivateWorkWindow(Window window)
    {
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
    }
}
