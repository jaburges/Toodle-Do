using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace ToodleDo;

// A modal draft has one commit point. Closing, Escape and validation failures never mutate the store.
internal sealed class Form : Window
{
    private readonly StackPanel body = new();
    private readonly WrapPanel commands = new() { HorizontalAlignment = HorizontalAlignment.Right };
    private readonly TextBlock error = new() { TextWrapping = TextWrapping.Wrap, Foreground = Daybreak.Brush("Red") };
    private Control? first;

    public Form(Window owner, string title, double height = 600)
    {
        Owner = owner;
        Style = (Style)FindResource(typeof(Window));
        Title = title;
        Width = 525;
        MinWidth = 380;
        MinHeight = 300;
        Height = Math.Min(height, SystemParameters.WorkArea.Height - 36);
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var layout = new DockPanel { Margin = new Thickness(22, 16, 22, 16) };
        Content = layout;
        var heading = new TextBlock { Text = title, FontSize = 23, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 10) };
        DockPanel.SetDock(heading, Dock.Top);
        layout.Children.Add(heading);
        DockPanel.SetDock(commands, Dock.Bottom);
        layout.Children.Add(commands);
        DockPanel.SetDock(error, Dock.Bottom);
        layout.Children.Add(error);
        AutomationProperties.SetLiveSetting(error, AutomationLiveSetting.Assertive);
        layout.Children.Add(new ScrollViewer
        {
            Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 10, 6)
        });
        Loaded += (_, _) => first?.Focus();
    }

    public void Add(UIElement element) => body.Children.Add(element);

    public TextBlock Note(string value, bool heading = false)
    {
        var label = new TextBlock
        {
            Text = value, TextWrapping = TextWrapping.Wrap, Foreground = Daybreak.Brush(heading ? "Green" : "Soft"),
            FontSize = heading ? 17 : 13, FontWeight = heading ? FontWeights.SemiBold : FontWeights.Normal,
            Margin = new Thickness(0, heading ? 18 : 9, 0, 5)
        };
        Add(label);
        return label;
    }

    public T Input<T>(string title, T control) where T : Control
    {
        first ??= control;
        Note(title);
        AutomationProperties.SetName(control, title);
        control.HorizontalAlignment = HorizontalAlignment.Stretch;
        Add(control);
        return control;
    }

    public TextBox Text(string title, string? value = null, bool multiline = false) =>
        Input(title, new TextBox
        {
            Text = value ?? "", AcceptsReturn = multiline, TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap,
            MinHeight = multiline ? 90 : 32, MaxHeight = multiline ? 240 : 48,
            VerticalScrollBarVisibility = multiline ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled
        });

    public ComboBox Choice(string title, IEnumerable<string> options, string value) =>
        Input(title, new ComboBox { ItemsSource = options.ToArray(), SelectedItem = value });

    public CheckBox Check(string title, bool value)
    {
        var control = new CheckBox { Content = title, IsChecked = value, Margin = new Thickness(0, 8, 0, 0) };
        Add(control);
        return control;
    }

    public static Button Button(string label, Action click, bool primary = false)
    {
        var button = new Button
        {
            Content = label, Style = (Style)Application.Current.FindResource(primary ? "Primary" : "Action")
        };
        button.Click += (_, _) => click();
        return button;
    }

    public void Command(string title, Action action, bool primary = false)
    {
        var button = Button(title, () =>
        {
            try { action(); }
            catch (Exception ex) { error.Text = ex.Message; }
        }, primary);
        button.Margin = new Thickness(4, 10, 0, 0);
        commands.Children.Add(button);
    }

    public bool Run(Action? save = null, string label = "Save")
    {
        commands.Children.Add(new Button
        {
            Content = save == null ? "Close" : "Cancel", IsCancel = true, Style = (Style)FindResource("Action"),
            Margin = new Thickness(4, 10, 0, 0)
        });
        if (save != null) Command(label, () => { save(); DialogResult = true; }, true);
        return ShowDialog() == true;
    }

    public static string Required(TextBox text, string label)
    {
        var value = text.Text.Trim();
        return value.Length > 0 ? value : throw new ArgumentException($"Enter {label}.");
    }
}
