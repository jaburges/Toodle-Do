using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using CommunityToolkit.WinUI.Notifications;
using ToodleDo.Core;

namespace ToodleDo;

public partial class App : Application
{
    private readonly string directory = Path.Combine(Environment.GetFolderPath(
        Environment.SpecialFolder.LocalApplicationData), "Toodle-Do");
    private FileStream? lease;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        try
        {
            Directory.CreateDirectory(directory);
            lease = File.Open(Path.Combine(directory, "workspace.lock"), FileMode.OpenOrCreate,
                FileAccess.ReadWrite, FileShare.None);
            var file = Path.Combine(directory, "workspace.dat");
            var initial = File.Exists(file)
                ? JsonSerializer.Deserialize<State>(ProtectedData.Unprotect(File.ReadAllBytes(file),
                    null, DataProtectionScope.CurrentUser), Wire.Json) ?? throw new InvalidDataException("Empty cache.")
                : State.Initial;
            var workspace = new Workspace(initial, state => Save(file, state));
            Daybreak.Apply();
            var window = new MainWindow(workspace);
            MainWindow = window;
            try
            {
                ToastNotificationManagerCompat.OnActivated += activation =>
                    Dispatcher.InvokeAsync(() => window.ActivateReminder(activation.Argument));
            }
            catch (Exception error) { window.NotificationError(error.Message); }
            window.Show();
        }
        catch (Exception error)
        {
            MessageBox.Show($"Cannot open the local workspace. Close any other copy of Toodle-Do. " +
                $"Your saved data was not reset.\n\n{error.Message}", "Toodle-Do", MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
        }
    }

    private static void Save(string path, State state)
    {
        var bytes = ProtectedData.Protect(JsonSerializer.SerializeToUtf8Bytes(state, Wire.Json),
            null, DataProtectionScope.CurrentUser);
        using (var stream = new FileStream(path + ".new", FileMode.Create, FileAccess.Write, FileShare.None))
        {
            stream.Write(bytes);
            stream.Flush(true);
        }
        File.Move(path + ".new", path, true);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        lease?.Dispose();
        base.OnExit(e);
    }
}
