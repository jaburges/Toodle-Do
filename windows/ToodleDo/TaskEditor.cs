using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using ToodleDo.Core;

namespace ToodleDo;

public partial class MainWindow
{
    private ComboBox ListChoice(Form form, string title, string selected) =>
        form.Input(title, new ComboBox
        {
            DisplayMemberPath = nameof(TaskList.Name), SelectedValuePath = nameof(TaskList.Id),
            ItemsSource = workspace.Data.Lists, SelectedValue = selected
        });

    private static string Format(DateTimeOffset? value) =>
        value?.LocalDateTime.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) ?? "";

    private static DateTimeOffset? Instant(TextBox box, DateTimeOffset? original) =>
        box.Text == Format(original) ? original : LocalTime.Parse(box.Text, TimeZoneInfo.Local);

    private static string[] Split(TextBox box, string[] original) =>
        box.Text == string.Join(", ", original) ? original :
        box.Text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).Distinct().ToArray();

    private bool EditTask(Todo item, bool create = false)
    {
        var form = new Form(this, create ? "Add task" : "Task details", 830);
        var title = form.Text("Title", item.Title);
        title.MaxLength = 4096;
        var list = ListChoice(form, "List", item.ListId);
        var priority = form.Choice("Priority", ["low", "normal", "high", "urgent"], item.Priority);
        var starred = form.Check("Starred · Important", item.Starred);
        var done = form.Check("Completed", item.Done);
        var day = form.Input("My Day · optional date", new DatePicker { SelectedDate = item.Day?.ToDateTime(TimeOnly.MinValue) });
        form.Add(Form.Button("Select today", () => day.SelectedDate = DateTime.Today));
        var notes = form.Text("Notes", item.Notes, true);
        var tags = form.Text("Tags · comma separated", string.Join(", ", item.Tags));
        var categories = form.Text("Categories · comma separated", string.Join(", ", item.Categories));
        var steps = Steps(form, item.Steps);

        form.Note("Schedule", true);
        form.Note($"Times in {TimeZoneInfo.Local.DisplayName}. Use yyyy-MM-dd HH:mm or leave blank.");
        var date = form.Input("All-day deadline", new DatePicker { SelectedDate = item.DueDate?.ToDateTime(TimeOnly.MinValue) });
        var due = form.Text("Or timed deadline", Format(item.DueAt));
        var start = form.Text("Start", Format(item.StartAt));
        var alert = form.Text("Reminder", Format(item.RemindAt));
        if (!workspace.Settings.Notifications) form.Note("Windows alerts are off. Enable them under your avatar → Notifications.");
        var repeat = form.Choice("Repeat after completion", ["none", "daily", "weekly", "monthly", "yearly"], item.RepeatRule ?? "none");
        var zone = form.Text("Repeat time zone · IANA name, blank for server default", item.TimeZone);
        var fields = TaskFields(form, item);
        var references = References(form, item.Links);

        if (!create) form.Command("Delete", () =>
        {
            if (!Confirm(form, $"Delete “{item.Title}” from Toodle-Do?")) return;
            workspace.Edit(item, null);
            form.DialogResult = true;
        });
        var saved = form.Run(() =>
        {
            if (date.SelectedDate != null && !string.IsNullOrWhiteSpace(due.Text))
                throw new ArgumentException("Use either an all-day deadline or a timed deadline.");
            if (list.SelectedValue is not string listId) throw new ArgumentException("Select a list.");
            var timeZone = zone.Text.Trim();
            if (timeZone.Length > 0 && timeZone != item.TimeZone && timeZone != "UTC" &&
                !TimeZoneInfo.TryConvertIanaIdToWindowsId(timeZone, out _))
                throw new ArgumentException("Use an IANA time zone such as America/Los_Angeles.");
            var updated = item with
            {
                Title = Form.Required(title, "a title"), ListId = listId, Notes = notes.Text,
                Starred = starred.IsChecked == true, Done = done.IsChecked == true,
                Priority = (string)priority.SelectedItem,
                Day = day.SelectedDate is DateTime d ? DateOnly.FromDateTime(d) : null,
                DueDate = date.SelectedDate is DateTime deadline ? DateOnly.FromDateTime(deadline) : null,
                DueAt = Instant(due, item.DueAt), StartAt = Instant(start, item.StartAt),
                RemindAt = Instant(alert, item.RemindAt),
                RepeatRule = repeat.SelectedIndex == 0 ? null : (string)repeat.SelectedItem,
                TimeZone = timeZone.Length > 0 ? timeZone : null,
                Tags = Split(tags, item.Tags), Categories = Split(categories, item.Categories),
                Steps = steps(), Fields = fields(), Links = references.ToArray()
            };
            workspace.Edit(create ? null : item, updated);
        }, create ? "Add task" : "Save");
        if (saved) AfterEdit();
        return saved;
    }

    private static Func<Step[]> Steps(Form form, Step[] steps)
    {
        form.Note("Steps", true);
        var controls = new StackPanel();
        var rows = new List<(string Id, TextBox Title, CheckBox Done)>();
        form.Add(controls);
        void Append(Step step)
        {
            var row = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
            var title = new TextBox { Text = step.Title, MaxLength = 4096, VerticalContentAlignment = VerticalAlignment.Center };
            var done = new CheckBox { IsChecked = step.Done, VerticalAlignment = VerticalAlignment.Center };
            System.Windows.Automation.AutomationProperties.SetName(title, "Step title");
            System.Windows.Automation.AutomationProperties.SetName(done, "Step completed");
            rows.Add((step.Id, title, done));
            row.Children.Add(done);
            var remove = Form.Button("Remove", () =>
            {
                rows.RemoveAll(r => r.Id == step.Id);
                controls.Children.Remove(row);
            });
            DockPanel.SetDock(remove, Dock.Right);
            row.Children.Add(remove);
            row.Children.Add(title);
            controls.Children.Add(row);
            if (form.IsLoaded) title.Focus();
        }
        foreach (var step in steps) Append(step);
        form.Add(Form.Button("＋ Add step", () => Append(new Step(Wire.Id(), ""))));
        return () => rows.Select(r => new Step(r.Id, Form.Required(r.Title, "a step title"), r.Done.IsChecked == true)).ToArray();
    }

    private Func<Dictionary<string, string>> TaskFields(Form form, Todo item)
    {
        form.Note("Custom fields", true);
        if (workspace.Data.Fields.Length == 0) form.Note("Create a reusable field in the avatar menu.");
        var inputs = new Dictionary<Field, Func<string>>();
        foreach (var field in workspace.Data.Fields)
        {
            var value = item.Fields.GetValueOrDefault(field.Id, "");
            if (field.Kind == "checkbox")
            {
                var box = form.Choice(field.Name, ["unset", "true", "false"], value == "" ? "unset" : value);
                inputs[field] = () => box.SelectedIndex == 0 ? "" : (string)box.SelectedItem;
            }
            else
            {
                var box = form.Text($"{field.Name} · {field.Kind}", value);
                inputs[field] = () => box.Text;
            }
        }
        return () =>
        {
            var fields = new Dictionary<string, string>(item.Fields);
            foreach (var (field, input) in inputs)
            {
                var value = input();
                if (value == "") fields.Remove(field.Id);
                else if (!field.Valid(value)) throw new ArgumentException($"Check {field.Name}: expected {field.Kind}.");
                else fields[field.Id] = value;
            }
            return fields;
        };
    }

    private static List<Reference> References(Form form, Reference[] original)
    {
        form.Note("Connected records", true);
        form.Note("Store IDs only, never credentials. Removing a link does not change the external record.");
        var records = original.ToList();
        var rows = new StackPanel();
        form.Add(rows);
        void Draw()
        {
            rows.Children.Clear();
            foreach (var record in records)
            {
                var button = Form.Button($"{record.Provider} · {record.Account} · {record.ObjectType} {record.ObjectId}", () => Edit(record));
                button.ToolTip = record.ContainerId;
                rows.Children.Add(button);
            }
        }
        void Edit(Reference? current)
        {
            var editor = new Form(form, "Connected record", 710);
            var provider = editor.Text("Provider", current?.Provider);
            var account = editor.Text("Account", current?.Account);
            var container = editor.Text("Container ID", current?.ContainerId);
            var type = editor.Text("Object type", current?.ObjectType);
            var id = editor.Text("Object ID", current?.ObjectId);
            var url = editor.Text("HTTP(S) link · optional", current?.Url);
            if (current != null) editor.Command("Remove link", () =>
            {
                records.Remove(current);
                editor.DialogResult = true;
            });
            if (editor.Run(() =>
            {
                var link = url.Text.Trim();
                if (link.Length > 0 && !Field.WebUrl(link)) throw new ArgumentException("Enter an HTTP(S) URL without credentials.");
                var record = new Reference(Form.Required(provider, "a provider"), Form.Required(account, "an account"),
                    Form.Required(container, "a container ID"), Form.Required(type, "an object type"),
                    Form.Required(id, "an object ID"), link.Length == 0 ? null : link);
                if (records.Any(r => r != current && (r with { Url = null }) == (record with { Url = null })))
                    throw new ArgumentException("This record is already linked.");
                if (current == null) records.Add(record);
                else records[records.IndexOf(current)] = record;
            })) Draw();
        }
        Draw();
        form.Add(Form.Button("＋ Link a record", () => Edit(null)));
        return records;
    }
}
