using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using ToodleDo.Core;

namespace ToodleDo;

public partial class MainWindow
{
    private static bool Confirm(Window owner, string question) =>
        MessageBox.Show(owner, question, "Toodle-Do", MessageBoxButton.YesNo, MessageBoxImage.Question,
            MessageBoxResult.No) == MessageBoxResult.Yes;

    private void ShowAccount(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = Account, Placement = PlacementMode.Top, MinWidth = 220 };
        void Option(string title, Action open)
        {
            var item = new MenuItem { Header = title, Padding = new Thickness(10, 7, 10, 7) };
            item.Click += (_, _) => open();
            menu.Items.Add(item);
        }
        Option("Profile", Profile);
        Option("General settings", Settings);
        Option("Custom fields", Fields);
        Option("Notifications", Notifications);
        Option("Privacy & encryption", Privacy);
        Option("Keyboard shortcuts", Shortcuts);
        menu.IsOpen = true;
    }

    private void SetProfile()
    {
        var profile = workspace.Settings;
        OwnerName.Text = profile.Name;
        Initials.Text = string.Concat(profile.Name.Split(' ', StringSplitOptions.RemoveEmptyEntries)
            .Take(2).Select(s => System.Globalization.StringInfo.GetNextTextElement(s))).ToUpperInvariant();
        Avatar.Fill = new SolidColorBrush(Color.FromRgb(255, 225, 183));
        if (profile.Photo == null) return;
        using var stream = new MemoryStream(Convert.FromBase64String(profile.Photo));
        var photo = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        Avatar.Fill = new ImageBrush(photo) { Stretch = Stretch.UniformToFill };
        Initials.Text = "";
    }

    private static string Thumbnail(string path)
    {
        if (new FileInfo(path).Length > 5 * 1024 * 1024) throw new ArgumentException("Choose a photo under 5 MB.");
        var bitmap = new BitmapImage();
        bitmap.BeginInit();
        bitmap.CacheOption = BitmapCacheOption.OnLoad;
        bitmap.UriSource = new Uri(path);
        bitmap.DecodePixelWidth = 128;
        bitmap.EndInit();
        var pixels = new WriteableBitmap(bitmap);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(pixels, null, null, null));
        using var stream = new MemoryStream();
        encoder.Save(stream);
        return Convert.ToBase64String(stream.ToArray());
    }

    private void Profile()
    {
        var form = new Form(this, "Profile", 420);
        var name = form.Text("Display name", workspace.Settings.Name);
        var photo = workspace.Settings.Photo;
        var note = form.Note("Profile and photo stay on this PC. JPG or PNG, up to 5 MB.");
        form.Add(Form.Button("Choose or replace photo", () =>
        {
            var dialog = new OpenFileDialog { Filter = "Photo|*.jpg;*.jpeg;*.png" };
            if (dialog.ShowDialog(form) != true) return;
            try { photo = Thumbnail(dialog.FileName); note.Text = "New photo ready to save."; }
            catch (Exception ex) { note.Text = ex.Message; }
        }));
        form.Add(Form.Button("Remove photo", () => { photo = null; note.Text = "Use initials."; }));
        if (form.Run(() => workspace.Configure(workspace.Settings with
            { Name = Form.Required(name, "a name"), Photo = photo }))) Refresh();
    }

    private void Settings()
    {
        var current = workspace.Settings;
        var form = new Form(this, "General settings", 760);
        var list = ListChoice(form, "Default list for quick capture", current.DefaultList);
        form.Note("Owner connection", true);
        form.Note("Sync sends queued changes to this server. Use HTTPS or http://localhost:8765, without /v1. " +
            "This workspace stays tied to the first server you save.");
        var address = form.Text("Server base URL", current.Endpoint);
        address.IsReadOnly = current.Endpoint != "";
        var token = form.Input(current.Token == "" ? "Owner token" : "New owner token · blank keeps current", new PasswordBox());
        form.Note("Cloudflare Access (optional)", true);
        form.Note("Only if the server is behind Cloudflare Access: enter a service token's Client ID and Client Secret. " +
            "Leave both blank otherwise. Clear the Client ID to stop sending the token.");
        var accessId = form.Text("Access Client ID", current.AccessClientId);
        var accessSecret = form.Input(current.AccessClientSecret == ""
            ? "Access Client Secret" : "New Access Client Secret · blank keeps current", new PasswordBox());
        if (current.Token != "") form.Command("Disconnect", () =>
        {
            workspace.Configure(current with { Token = "", AccessClientId = "", AccessClientSecret = "" });
            form.DialogResult = true;
        });
        var version = typeof(MainWindow).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        form.Note($"Toodle-Do {version}");
        if (form.Run(() =>
        {
            var value = token.Password.Trim();
            if (value == "") value = current.Token;
            var endpoint = address.Text.Trim() == "" && value == "" ? "" : Wire.Endpoint(address.Text).AbsoluteUri;
            if (endpoint != "" && value.Length == 0 && current.Endpoint == "")
                throw new ArgumentException("Enter the owner token to connect.");
            if (value.Length > 0 && (value.Length < 32 || value.Any(char.IsWhiteSpace)))
                throw new ArgumentException("Enter an owner token of at least 32 characters, without spaces.");
            var id = accessId.Text.Trim();
            var secret = accessSecret.Password.Trim();
            if (id.Length > 0 && secret.Length == 0 && id == current.AccessClientId) secret = current.AccessClientSecret;
            var access = Wire.Access(id, secret);
            workspace.Configure(current with
            {
                Endpoint = endpoint, Token = value, AccessClientId = access.Id, AccessClientSecret = access.Secret,
                DefaultList = list.SelectedValue as string ?? current.DefaultList
            });
        })) AfterEdit();
    }

    private void Notifications()
    {
        var form = new Form(this, "Notifications", 430);
        form.Note("Choose one device to deliver reminders to avoid duplicates. Windows schedules the next 64 future alerts. " +
            "Reopen the app to pick up remote edits. Snooze changes the synced reminder by 10 minutes.");
        var enabled = form.Check("Schedule reminders on this PC", workspace.Settings.Notifications);
        var titles = form.Check("Show task titles in Windows notifications", workspace.Settings.ShowTitles);
        form.Note("Titles can be visible on the lock screen. Leave previews off for privacy.");
        if (form.Run(() => workspace.Configure(workspace.Settings with
            { Notifications = enabled.IsChecked == true, ShowTitles = titles.IsChecked == true }))) Refresh();
    }

    private void Privacy()
    {
        var form = new Form(this, "Privacy & encryption", 395);
        form.Note("The owner token, Cloudflare Access service token, profile, tasks and pending edits are encrypted on this device using your Windows account (DPAPI). " +
            "Apps running as you can access this data.");
        form.Note("The server can read synced data. This is not end-to-end encryption. Do not put credentials in fields or links.");
        form.Note("Disconnect in General settings to forget the tokens. Local tasks and pending edits remain on this PC.");
        form.Run();
    }

    private void Shortcuts()
    {
        var form = new Form(this, "Keyboard shortcuts", 375);
        form.Note("Ctrl+N    Focus quick entry\nCtrl+F    Search all tasks\nF5    Sync or resolve conflicts\n" +
            "Tab    Move between controls\nSpace    Activate a focused control\nEnter    Add a task or open a selected row\nEscape    Cancel a dialog");
        form.Run();
    }

    private void Fields()
    {
        var form = new Form(this, "Custom fields");
        form.Note("Use Task details → Connected records to link external items.");
        foreach (var field in workspace.Data.Fields)
            form.Add(Form.Button($"{field.Name}  ·  {field.Kind}", () =>
            {
                if (EditField(form, field)) form.DialogResult = true;
            }));
        form.Command("Create field", () => { if (EditField(form, null)) form.DialogResult = true; }, true);
        if (form.Run()) AfterEdit();
    }

    private bool EditField(Window owner, Field? field)
    {
        var form = new Form(owner, field == null ? "New field" : "Field settings", 400);
        var name = form.Text("Field name", field?.Name);
        var kind = form.Choice("Type", ["text", "number", "date", "checkbox", "url"], field?.Kind ?? "text");
        if (field != null)
        {
            kind.IsEnabled = false;
            form.Note("Stable ID: " + field.Id);
            form.Command("Delete", () =>
            {
                if (workspace.Data.Tasks.Any(t => t.Fields.ContainsKey(field.Id)))
                    throw new ArgumentException("Remove all values for this field first.");
                if (!Confirm(form, $"Delete “{field.Name}”?")) return;
                workspace.Edit(field, null);
                form.DialogResult = true;
            });
        }
        return form.Run(() =>
        {
            var value = Form.Required(name, "a name");
            if (workspace.Data.Fields.Any(f => f.Id != field?.Id && f.Name.Equals(value, StringComparison.OrdinalIgnoreCase)))
                throw new ArgumentException("Choose a unique name.");
            workspace.Edit(field, new Field(field?.Id ?? Wire.Id(), value, (string)kind.SelectedItem, field?.Version ?? 0));
        });
    }

    private void EditList(TaskList? old)
    {
        var list = old ?? new TaskList(Wire.Id(), "", "lagoon");
        var form = new Form(this, old == null ? "New list" : "List settings", 495);
        var name = form.Text("Name", list.Name);
        var color = form.Choice("Color", Daybreak.Colors, list.Color);
        var icons = Daybreak.Icons.Keys.Prepend("Automatic").Append(list.Icon ?? "Automatic").Distinct();
        var icon = form.Choice("Icon", icons, list.Icon ?? "Automatic");
        var preview = new TextBlock
        {
            Margin = new Thickness(0, 18, 0, 0), FontSize = 17, FontWeight = FontWeights.SemiBold,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        form.Add(preview);
        TaskList Draft() => list with
        {
            Name = name.Text.Trim(), Color = (string)color.SelectedItem, Icon = icon.SelectedIndex == 0 ? null : (string)icon.SelectedItem
        };
        void Preview()
        {
            var draft = Draft();
            preview.Inlines.Clear();
            preview.Inlines.Add(new System.Windows.Documents.Run(Daybreak.Glyph(draft))
                { FontFamily = new FontFamily("Segoe MDL2 Assets") });
            preview.Inlines.Add("   " + (draft.Name.Length == 0 ? "New list" : draft.Name));
            preview.Foreground = Daybreak.Brush(draft.Color);
        }
        name.TextChanged += (_, _) => Preview();
        icon.SelectionChanged += (_, _) => Preview();
        color.SelectionChanged += (_, _) => Preview();
        Preview();
        if (old != null) form.Command("Delete", () =>
        {
            if (!Confirm(form, $"Delete the empty list “{list.Name}”?")) return;
            workspace.Edit(old, null);
            form.DialogResult = true;
        });
        if (form.Run(() =>
        {
            var value = Form.Required(name, "a name");
            if (Views.Concat(workspace.Data.Lists).Any(l => l.Id != list.Id && l.Name.Equals(value, StringComparison.OrdinalIgnoreCase)))
                throw new ArgumentException("Choose a unique name.");
            workspace.Edit(old, Draft());
            view = list.Id;
            Search.Clear();
        })) AfterEdit();
    }

    private void ReviewConflict()
    {
        var conflict = workspace.Conflict!;
        var form = new Form(this, "Resolve sync conflict", 750);
        form.Note($"{conflict.Attempt.Collection} · {conflict.Reason}");
        form.Note("Use server discards queued changes to this record. Keep mine reapplies your edited properties " +
            "(including entire edited arrays and maps) or confirms your deletion against the shown version.");
        void Version(string label, Entity? item)
        {
            var text = item == null ? "Deleted / not present" :
                Wire.Object(item).ToJsonString(new JsonSerializerOptions { WriteIndented = true });
            form.Text(label, text, true).IsReadOnly = true;
        }
        Version("On this PC", conflict.Local);
        Version("On server", conflict.Remote);
        form.Command("Use server", () =>
        {
            if (!Confirm(form, "Discard your queued edits for this record?")) return;
            workspace.Resolve(false);
            form.DialogResult = true;
        });
        var copy = conflict.Remote == null && conflict.Local is Todo && conflict.Attempt.Method != "POST";
        if (form.Run(() => workspace.Resolve(true), copy ? "Restore copy" : "Keep mine")) AfterEdit();
    }
}
