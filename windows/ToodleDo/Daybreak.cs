using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;
using ToodleDo.Core;

namespace ToodleDo;

internal static class Daybreak
{
    public static readonly string[] Colors = ["lagoon", "ocean", "iris", "honey", "berry", "slate"];
    public static readonly Dictionary<string, string> Icons = new()
    {
        ["calendar"] = "\uE787", ["folder"] = "\uE8B7", ["person"] = "\uE77B", ["house"] = "\uE80F",
        ["star"] = "\uE734", ["clock"] = "\uE823", ["heart"] = "\uEB51", ["person.2"] = "\uE716",
        ["envelope"] = "\uE715", ["doc"] = "\uE8A5", ["photo"] = "\uEB9F", ["checkmark"] = "\uE73E",
        ["cart"] = "\uE7BF", ["briefcase"] = "\uE821", ["airplane"] = "\uE709"
    };
    private static readonly (string Pattern, string Icon)[] Suggestions =
    [
        ("today|calendar|event|meeting", "calendar"), ("personal|myself", "person"),
        ("home|house|chore|garden", "house"), ("important|favorite|priority", "star"),
        ("planned|later|scheduled|time", "clock"), ("health|love|fitness|wellness", "heart"),
        ("family|team|friends|kids", "person.2"), ("mail|inbox", "envelope"), ("docs|files|paperwork", "doc"),
        ("photo|image|picture", "photo"), ("done|completed|checklist", "checkmark"),
        ("shopping|grocer", "cart"), ("travel|trip", "airplane")
    ];

    public static string Symbol(TaskList list)
    {
        if (list.Icon != null) return list.Icon;
        foreach (var (pattern, icon) in Suggestions)
            if (Regex.IsMatch(list.Name, pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)) return icon;
        return "folder";
    }

    public static string Glyph(TaskList list) => Icons.GetValueOrDefault(Symbol(list).Replace(".fill", ""), Icons["folder"]);
    public static Brush Brush(string name) => (Brush)(Application.Current.TryFindResource(name)
        ?? Application.Current.FindResource("Ink"));

    public static void Apply()
    {
        var dark = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            "AppsUseLightTheme", 1) is 0;
        var high = SystemParameters.HighContrast;
        void Set(string key, string light, string night, Brush? contrast = null) =>
            Application.Current.Resources[key] = high ? contrast ?? SystemColors.WindowTextBrush :
                (Brush)new BrushConverter().ConvertFromString("#" + (dark ? night : light))!;
        Set("Paper", "FFFFFF", "192824", SystemColors.WindowBrush);
        Set("Background", "F5F8F7", "101B19", SystemColors.WindowBrush);
        Set("Mint", "D9F1E9", "21463F", SystemColors.WindowBrush);
        Set("Ink", "152F2E", "EDF6F3");
        Set("Soft", "526964", "B0C3BF");
        Set("Edge", "DBE6E2", "394E48");
        Set("Green", "006355", "96E5CE");
        Set("Reverse", "FFFFFF", "0B3329", SystemColors.WindowBrush);
        Set("Red", "A53620", "FFB6A1");
        Set("lagoon", "006658", "88E0C5");
        Set("ocean", "215B9D", "96C5FF");
        Set("iris", "6940A1", "D2B1FF");
        Set("honey", "894E04", "FFC374");
        Set("berry", "A03560", "FFABCC");
        Set("slate", "465971", "B6CBDF");
        Application.Current.Resources["Honey"] = Brush("honey");
    }
}
