using System.Net.Http;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using ToodleDo.Core;

namespace ToodleDo;

public partial class MainWindow : Window
{
    private readonly Workspace workspace;
    private readonly HttpClient client = new(new HttpClientHandler { AllowAutoRedirect = false })
        { Timeout = TimeSpan.FromSeconds(15) };
    private readonly DispatcherTimer refresh = new() { Interval = TimeSpan.FromMinutes(1) };
    private readonly DispatcherTimer debounce = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly CancellationTokenSource closing = new();
    private string view = "today";
    private string lastSync = "Ready";
    private static readonly TaskList[] Views = [
        new("today", "My Day", "lagoon", "calendar"), new("important", "Important", "berry", "star"),
        new("planned", "Planned", "slate", "clock"), new("*", "All tasks", "lagoon", "checkmark")];

    public MainWindow(Workspace workspace)
    {
        this.workspace = workspace;
        InitializeComponent();
        Loaded += (_, _) =>
        {
            Refresh();
            refresh.Start();
            _ = Sync();
        };
        refresh.Tick += (_, _) => { if (IsEnabled) { Refresh(); _ = Sync(); } };
        debounce.Tick += (_, _) =>
        {
            if (!IsEnabled) return;
            debounce.Stop();
            _ = Sync();
        };
        Closed += (_, _) =>
        {
            refresh.Stop();
            debounce.Stop();
            closing.Cancel();
            client.Dispose();
        };
    }

    private void AfterEdit()
    {
        Refresh();
        debounce.Stop();
        debounce.Start();
    }

    private void Refresh()
    {
        Daybreak.Apply();
        if (Views.Concat(workspace.Data.Lists).All(l => l.Id != view)) view = "today";
        SetScene();
        SetProfile();
        Navigation.Children.Clear();
        foreach (var list in Views) NavigationRow(list, false);
        Navigation.Children.Add(new TextBlock
        {
            Text = "LISTS", Margin = new Thickness(12, 20, 0, 8), FontSize = 12,
            Foreground = Daybreak.Brush("Soft"), FontWeight = FontWeights.Bold
        });
        foreach (var list in workspace.Data.Lists) NavigationRow(list, true);
        ShowTasks();
        ShowStatus();
        ScheduleReminders();
    }

    private void NavigationRow(TaskList list, bool editable)
    {
        var row = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
        if (editable)
        {
            var settings = Form.Button("\uE713", () => EditList(list));
            settings.FontFamily = new FontFamily("Segoe MDL2 Assets");
            settings.Foreground = Daybreak.Brush("Soft");
            settings.ToolTip = list.Name + " settings";
            AutomationProperties.SetName(settings, list.Name + " settings");
            DockPanel.SetDock(settings, Dock.Right);
            row.Children.Add(settings);
        }
        var open = Form.Button(list.Name, () =>
        {
            view = list.Id;
            Search.Clear();
            Refresh();
        });
        AutomationProperties.SetName(open, list.Name);
        open.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        if (view == list.Id) open.Background = Daybreak.Brush("Mint");
        var label = new DockPanel();
        label.Children.Add(new TextBlock
        {
            Text = Daybreak.Glyph(list), FontFamily = new FontFamily("Segoe MDL2 Assets"), Foreground = Daybreak.Brush(list.Color),
            Margin = new Thickness(0, 0, 11, 0), FontSize = 18, VerticalAlignment = VerticalAlignment.Center
        });
        label.Children.Add(new TextBlock
        {
            Text = list.Name, Foreground = Daybreak.Brush("Ink"), TextTrimming = TextTrimming.CharacterEllipsis
        });
        open.Content = label;
        row.Children.Add(open);
        Navigation.Children.Add(row);
    }

    private void SetScene()
    {
        var h = DateTime.Now.Hour;
        var colors = h switch
        {
            < 5 or >= 20 => "182C4B F4F9FF FFF2C6 445C80 304966 203653 0C2039",
            < 9 => "CDEEEA 143733 FFC25E 95CEC0 54AA97 14766A 104F4B",
            < 17 => "C7EAFE 143733 FFCF4E 96C9DA 59B2AD 24887B 104F4B",
            _ => "FFDAC5 482638 FF9255 D3A4A9 A57991 735D80 403855"
        };
        var paint = colors.Split(' ').Select(x => (Brush)new BrushConverter().ConvertFromString("#" + x)!).ToArray();
        Hero.Background = Lake.Fill = Moon.Fill = paint[0];
        Heading.Foreground = Today.Foreground = Remaining.Foreground = paint[1];
        Sun.Fill = Shimmer.Stroke = paint[2];
        Far.Fill = paint[3];
        Mid.Fill = paint[4];
        Near.Fill = paint[5];
        Pines.Fill = Birds.Stroke = paint[6];
        Moon.Visibility = h is < 5 or >= 20 ? Visibility.Visible : Visibility.Hidden;
        Birds.Visibility = Moon.IsVisible ? Visibility.Hidden : Visibility.Visible;
        Today.Text = DateTime.Today.ToString("dddd, MMMM d");
    }

    private static int Rank(Todo task) => task.Priority switch
    {
        "urgent" => 0, "high" => 1, "low" => 3, _ => 2
    };

    private void ShowTasks()
    {
        if (!IsLoaded) return;
        var now = DateTimeOffset.Now;
        var term = Search.Text.Trim();
        Heading.Text = term.Length == 0 ? Views.Concat(workspace.Data.Lists).First(l => l.Id == view).Name : "Search";
        var found = workspace.Data.Tasks.Where(t => term.Length > 0 ? t.Matches(term) : t.Visible(view, now))
            .Where(t => Completed.IsChecked == true || !t.Done).OrderBy(t => t.Done);
        var ordered = Sort.SelectedIndex switch
        {
            1 => found.ThenBy(Rank),
            2 => found.ThenBy(t => t.Title),
            _ => found.ThenBy(t => t.DueAt?.LocalDateTime ?? t.DueDate?.ToDateTime(TimeOnly.MaxValue) ?? DateTime.MaxValue)
        };
        var rows = ordered.Select(t =>
        {
            var list = workspace.Data.Lists.FirstOrDefault(l => l.Id == t.ListId) ?? new TaskList(t.ListId, "Missing list", "slate");
            var detail = new List<string> { char.ToUpperInvariant(t.Priority[0]) + t.Priority[1..] };
            var due = t.DueAt?.LocalDateTime.ToString("g") ?? t.DueDate?.ToString("d");
            if (due != null) detail.Add((t.Overdue(now) ? "Overdue " : "Due ") + due);
            if (t.RemindAt != null) detail.Add("Reminder " + t.RemindAt.Value.LocalDateTime.ToString("g"));
            if (t.Steps.Length > 0) detail.Add($"{t.Steps.Count(s => s.Done)}/{t.Steps.Length} steps");
            return new TaskRow(t, Daybreak.Glyph(list), list.Name, Daybreak.Brush(list.Color),
                string.Join("  ·  ", detail), Daybreak.Brush(t.Overdue(now) || Rank(t) < 2 ? "Red" : "Soft"));
        }).ToArray();
        var selected = (Rows.SelectedItem as TaskRow)?.Item.Id;
        Rows.ItemsSource = rows;
        if (selected != null) Rows.SelectedItem = rows.FirstOrDefault(r => r.Item.Id == selected);
        Remaining.Text = $"{rows.Count(r => !r.Item.Done)} remaining";
        Empty.Text = rows.Length > 0 ? "" : term.Length > 0 ? "No matching tasks." : "All clear. Add a task above.";
    }

    private void QuickAdd(object sender, RoutedEventArgs e)
    {
        var destination = workspace.Data.Lists.FirstOrDefault(l => l.Id == view)
            ?? workspace.Data.Lists.FirstOrDefault(l => l.Id == workspace.Settings.DefaultList)
            ?? workspace.Data.Lists.FirstOrDefault();
        if (destination == null) { EditList(null); return; }
        var item = new Todo(Wire.Id(), destination.Id, Entry.Text.Trim())
        {
            Day = view == "today" ? DateOnly.FromDateTime(DateTime.Now) : null,
            Starred = view == "important"
        };
        if (item.Title.Length == 0 || view == "planned")
        {
            if (!EditTask(item, true)) return;
        }
        else if (!Change(null, item)) return;
        Entry.Clear();
        Search.Clear();
        Entry.Focus();
    }

    private bool Change(Entity? old, Entity? updated)
    {
        try { workspace.Edit(old, updated); }
        catch (Exception ex)
        {
            ShowTasks();
            MessageBox.Show(this, ex.Message, "Could not save", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
        AfterEdit();
        return true;
    }

    private static Todo Item(object sender) => ((TaskRow)((FrameworkElement)sender).DataContext).Item;
    private void ToggleTask(object sender, RoutedEventArgs e) => Change(Item(sender), Item(sender) with { Done = !Item(sender).Done });
    private void ToggleStar(object sender, RoutedEventArgs e) => Change(Item(sender), Item(sender) with { Starred = !Item(sender).Starred });
    private void OpenTask(object sender, RoutedEventArgs e) => EditTask(Item(sender));
    private void NewList(object sender, RoutedEventArgs e) => EditList(null);
    private void FilterChanged(object sender, TextChangedEventArgs e) => ShowTasks();
    private void ToggleCompleted(object sender, RoutedEventArgs e) => ShowTasks();
    private void SortChanged(object sender, SelectionChangedEventArgs e) => ShowTasks();
    private void EntryKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) { e.Handled = true; QuickAdd(sender, e); }
    }
    private void Shortcut(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.F5) SyncClicked(sender, e);
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.N) Entry.Focus();
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.F) { Search.Focus(); Search.SelectAll(); }
        else if (e.Key == Key.Escape && Search.IsKeyboardFocused) Search.Clear();
        else if (e.Key == Key.Enter && Keyboard.FocusedElement is ListBoxItem { DataContext: TaskRow row }) EditTask(row.Item);
        else return;
        e.Handled = true;
    }

    private void ShowStatus()
    {
        var connected = workspace.Settings.Token.Length > 0;
        var count = workspace.State.Pending.Length;
        Status.Text = (workspace.Conflict != null ? "Sync paused: review conflicting changes."
            : workspace.Syncing ? "Syncing…" : connected ? lastSync : "Local only") + (count > 0 ? $" · {count} queued" : "");
        SyncButton.Content = workspace.Conflict != null ? "Resolve" : connected ? "Sync now" : "Connect";
        SyncButton.IsEnabled = !workspace.Syncing;
    }

    private void SyncClicked(object sender, RoutedEventArgs e)
    {
        if (workspace.Conflict != null) ReviewConflict();
        else if (workspace.Settings.Token.Length == 0) Settings();
        else _ = Sync();
    }

    private async Task Sync()
    {
        if (workspace.Syncing || workspace.Settings.Token.Length == 0 || workspace.Conflict != null) return;
        try
        {
            var sync = workspace.Sync(new Api(client, workspace.Settings), closing.Token);
            ShowStatus();
            await sync;
            lastSync = $"Synced {DateTime.Now:t}";
        }
        catch (Exception ex) { lastSync = $"Offline · {ex.Message}"; }
        if (!closing.IsCancellationRequested) Refresh();
    }
}

internal sealed record TaskRow(Todo Item, string Glyph, string Source, Brush Color, string Detail, Brush Tone)
{
    public string CompleteLabel => (Item.Done ? "Reopen " : "Complete ") + Item.Title;
    public string StarLabel => (Item.Starred ? "Unstar " : "Star ") + Item.Title;
    public string Star => Item.Starred ? "★" : "☆";
    public TextDecorationCollection? Decoration => Item.Done ? TextDecorations.Strikethrough : null;
    public override string ToString() => Item.Title + ", " + Source + ", " + Detail;
}
