using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace NeutboMail;

public partial class MailWindow
{
    private readonly MailboxLayoutStore layoutStore;
    private MailboxLayout layout = new();

    public bool CompactMessageList
    {
        get => (bool)GetValue(CompactMessageListProperty);
        private set => SetValue(CompactMessageListProperty, value);
    }

    public static readonly DependencyProperty CompactMessageListProperty = DependencyProperty.Register(
        nameof(CompactMessageList), typeof(bool), typeof(MailWindow), new PropertyMetadata(false));

    private void ViewMenu_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { ContextMenu: { } menu } button) return;
        menu.PlacementTarget = button;
        menu.Placement = PlacementMode.Bottom;
        menu.IsOpen = true;
    }

    private void ReaderRight_Click(object sender, RoutedEventArgs e) => ChangeReaderPlacement(false);
    private void ReaderBelow_Click(object sender, RoutedEventArgs e) => ChangeReaderPlacement(true);

    private void ChangeReaderPlacement(bool below)
    {
        CapturePaneSize();
        layout = layout with { ReaderBelow = below };
        ApplyLayout();
        SaveLayout();
    }

    private void CompactList_Click(object sender, RoutedEventArgs e)
    {
        layout = layout with { CompactList = CompactListOption.IsChecked };
        CompactMessageList = layout.CompactList;
        CapturePaneSize();
        SaveLayout();
    }

    private void ApplyLayout()
    {
        bool below = layout.ReaderBelow;
        CompactMessageList = layout.CompactList;
        ReaderRightOption.IsChecked = !below;
        ReaderBelowOption.IsChecked = below;
        CompactListOption.IsChecked = layout.CompactList;

        MessageListColumn.MinWidth = below ? 0 : MailboxLayout.MinListWidth;
        ReaderColumn.MinWidth = below ? 0 : 304;
        MessageListRow.MinHeight = below ? MailboxLayout.MinListHeight : 0;
        ReaderRow.MinHeight = below ? 255 : 0;
        MessageListColumn.MaxWidth = below ? double.PositiveInfinity : MailboxLayout.MaxListWidth;
        MessageListRow.MaxHeight = below ? MailboxLayout.MaxListHeight : double.PositiveInfinity;
        MessageListColumn.Width = below ? new GridLength(1, GridUnitType.Star) : new GridLength(layout.ListWidth);
        SashColumn.Width = new GridLength(below ? 0 : 10);
        ReaderColumn.Width = below ? new GridLength(0) : new GridLength(1, GridUnitType.Star);
        MessageListRow.Height = below ? new GridLength(layout.ListHeight) : new GridLength(1, GridUnitType.Star);
        SashRow.Height = new GridLength(below ? 8 : 0);
        ReaderRow.Height = below ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        Grid.SetRow(ReadingPanel, below ? 2 : 0);
        Grid.SetColumn(ReadingPanel, below ? 0 : 2);
        Grid.SetRow(ReadingSash, below ? 1 : 0);
        Grid.SetColumn(ReadingSash, below ? 0 : 1);
        Grid.SetColumnSpan(SenderCard, below ? 1 : 2);
        Grid.SetRow(ReaderActions, below ? 0 : 1);
        Grid.SetColumn(ReaderActions, below ? 1 : 0);
        Grid.SetColumnSpan(ReaderActions, below ? 1 : 2);
        ReaderActions.Margin = below ? new Thickness(7, 0, 0, 0) : new Thickness(0, 4, 0, 0);
        ReadingSash.ResizeDirection = below ? GridResizeDirection.Rows : GridResizeDirection.Columns;
        ReadingSash.Margin = below ? new Thickness(0, 1, 0, 1) : new Thickness(1, 0, 1, 0);
        FitPaneBounds();
    }

    private void Workspace_LayoutUpdated(object? sender, EventArgs e) => FitPaneBounds();

    private void FitPaneBounds()
    {
        if (Workspace == null || ReadingSash == null) return;
        // The arranged grid can be larger than its slot when its child minimums exceed the window.
        var slot = LayoutInformation.GetLayoutSlot(Workspace);
        var width = slot.Width - Workspace.Margin.Left - Workspace.Margin.Right;
        var height = slot.Height - Workspace.Margin.Top - Workspace.Margin.Bottom;
        if (width > 0 && !layout.ReaderBelow)
        {
            var limit = Math.Clamp(width - ReaderColumn.MinWidth - SashColumn.Width.Value,
                MailboxLayout.MinListWidth, MailboxLayout.MaxListWidth);
            if (MessageListColumn.MaxWidth != limit) MessageListColumn.MaxWidth = limit;
        }
        if (height > 0 && layout.ReaderBelow)
        {
            var limit = Math.Clamp(height - ReaderRow.MinHeight - SashRow.Height.Value,
                MailboxLayout.MinListHeight, MailboxLayout.MaxListHeight);
            if (MessageListRow.MaxHeight != limit) MessageListRow.MaxHeight = limit;
        }
    }

    private void CapturePaneSize()
    {
        layout = (layout.ReaderBelow
            ? layout with { ListHeight = MessageListRow.Height.Value }
            : layout with { ListWidth = MessageListColumn.Width.Value }).Fit();
    }

    private void PaneResize_Completed(object sender, DragCompletedEventArgs e)
    {
        if (e.Canceled) return;
        CapturePaneSize();
        SaveLayout();
    }

    private void PaneResize_KeyUp(object sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.Left or Key.Right or Key.Up or Key.Down)) return;
        CapturePaneSize();
        SaveLayout();
    }

    private void SaveLayout()
    {
        if (!layoutStore.Save(layout)) MailboxStatus.Text = "无法保存本机视图设置。";
    }
}
