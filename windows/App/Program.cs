// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media.Imaging;

namespace Keel
{
    internal static class AppInfo
    {
        internal static readonly string Folder = AppDomain.CurrentDomain.BaseDirectory;

        internal static string Version
        {
            get { return Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0"; }
        }

        internal static string Document(string name)
        {
            string path = Path.Combine(Folder, name);
            return File.Exists(path) ? File.ReadAllText(path) : "";
        }
    }

    /// Miejsce na ustawienia i pliki robocze oraz zapamiętany język.
    internal static class Settings
    {
        private const string PortableMark = "portable.txt";
        internal static string Folder { get; private set; }
        private static string FilePath { get { return Path.Combine(Folder, "settings.json"); } }

        /// Wersja przenośna trzyma wszystko obok programu, o ile może tam pisać.
        internal static void Prepare()
        {
            string beside = Path.Combine(AppInfo.Folder, "Data");
            Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Keel");
            if (File.Exists(Path.Combine(AppInfo.Folder, PortableMark)) && CanWrite(beside)) Folder = beside;
            try
            {
                Directory.CreateDirectory(Folder);
                if (!File.Exists(FilePath)) return;
                object value;
                if (Json.Read<Dictionary<string, object>>(File.ReadAllText(FilePath)).TryGetValue("language", out value)) Localizer.Language = value as string;
            }
            catch (Exception error) when (error is IOException || error is UnauthorizedAccessException || error is ArgumentException || error is InvalidOperationException)
            {
                // Uszkodzony plik ustawień oznacza powrót do angielskiego.
            }
        }

        private static bool CanWrite(string folder)
        {
            try
            {
                Directory.CreateDirectory(folder);
                using (new FileStream(Path.Combine(folder, ".write"), FileMode.Create, FileAccess.Write, FileShare.None, 1, FileOptions.DeleteOnClose)) return true;
            }
            catch (Exception error) when (error is IOException || error is UnauthorizedAccessException) { return false; }
        }

        internal static string Language
        {
            set
            {
                Localizer.Language = value;
                try { File.WriteAllText(FilePath, Json.Write(new Dictionary<string, object> { { "language", value } })); }
                catch (Exception error) when (error is IOException || error is UnauthorizedAccessException)
                {
                    // Bez zapisu język działa do zamknięcia programu.
                }
            }
        }
    }

    public sealed class KeelApplication : Application
    {
        public KeelApplication()
        {
            Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("pack://application:,,,/Keel;component/Theme.xaml") });
        }

        /// Uruchamia silnik; zwraca klucz komunikatu, gdy na tym komputerze nie może działać.
        public static string StartEngine()
        {
            Settings.Prepare();
            // Bez tej biblioteki silnik się nie wczyta, a błąd systemu nie mówi, czego brakuje.
            if (!File.Exists(Path.Combine(Environment.SystemDirectory, "mfplat.dll"))) return "error.noMedia";
            try { Native.keel_start(Path.Combine(Settings.Folder, "Temp")); }
            catch (Exception error) when (error is DllNotFoundException || error is EntryPointNotFoundException || error is BadImageFormatException) { return "error.engine"; }
            return null;
        }

        [STAThread]
        public static int Main(string[] arguments)
        {
            var application = new KeelApplication();
            string problem = StartEngine();
            if (problem != null)
            {
                MessageBox.Show(Tr.Text(problem), "Keel", MessageBoxButton.OK, MessageBoxImage.Error);
                return 1;
            }
            // Dopiero w trakcie działania pętli komunikatów zadania w tle umieją wrócić na wątek okna.
            application.Startup += (sender, start) =>
            {
                var session = new Session();
                var window = new MainWindow(session);
                if (arguments.Length > 0) window.Loaded += (s, e) => session.Add(arguments);
                window.Show();
            };
            // Wylogowanie i zamknięcie systemu nie czekają na odpowiedź, ale pliki robocze i tak mają zniknąć.
            application.SessionEnding += (s, e) => Native.keel_work_purge();
            return application.Run();
        }
    }

    internal sealed class AboutWindow : Window
    {
        private readonly ChoiceRow<string> pages;
        private readonly StackPanel document = new StackPanel { Margin = new Thickness(20, 0, 20, 20) };

        internal AboutWindow()
        {
            Title = Tr.Text("about.title");
            Width = 560;
            Height = 560;
            ResizeMode = ResizeMode.NoResize;
            ShowInTaskbar = false;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            Background = Ui.Brush("Panel");
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI");
            FontSize = 13;
            UseLayoutRounding = true;
            SourceInitialized += (s, e) => MainWindow.Darken(this);
            PreviewKeyDown += (s, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };

            var picture = new Image { Width = 76, Height = 76, Source = new BitmapImage(new Uri("pack://application:,,,/Keel;component/icon.png")) };
            System.Windows.Media.RenderOptions.SetBitmapScalingMode(picture, System.Windows.Media.BitmapScalingMode.HighQuality);
            TextBlock name = Ui.Text(18, false, true), version = Ui.Text(13, true), author = Ui.Text(), rights = Ui.Text(11, true);
            name.Text = "Keel";
            version.Text = Tr.Text("about.version", AppInfo.Version);
            author.Text = Tr.Text("about.author");
            rights.Text = Tr.Text("about.rights");
            var header = Ui.Row(18, picture, Ui.Column(4, name, version, author, rights));
            header.Margin = new Thickness(20);
            pages = new ChoiceRow<string>(new[] { "privacy", "licenses" }, p => Tr.Text("about." + p), Open);
            pages.Margin = new Thickness(20, 12, 20, 12);
            var root = new DockPanel();
            foreach (var item in new FrameworkElement[] { header, Ui.Line(false), pages })
            {
                DockPanel.SetDock(item, Dock.Top);
                root.Children.Add(item);
            }
            root.Children.Add(new ScrollViewer { Content = document, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            Content = root;
            Open("privacy");
        }

        /// Angielski tekst to plik z repozytorium, pozostałe języki mają tłumaczenie w swoich zasobach.
        private void Open(string page)
        {
            pages.Update(page);
            string translated = Localizer.Find("privacy.text");
            string source = page == "licenses" ? AppInfo.Document("THIRD_PARTY_NOTICES.txt") + "\n\n" + Tr.Text("about.independent")
                : translated == "privacy.text" ? AppInfo.Document("PRIVACY_POLICY.md") : translated;
            document.Children.Clear();
            foreach (string line in source.Replace("\r", "").Split('\n').Where(l => l.Trim().Length > 0))
            {
                bool heading = line.StartsWith("#"), point = line.StartsWith("- ");
                var text = Ui.Text(13, false, heading);
                text.TextWrapping = TextWrapping.Wrap;
                text.Margin = new Thickness(point ? 14 : 0, document.Children.Count == 0 ? 0 : heading ? 15 : 9, 0, 0);
                if (point) text.Inlines.Add(new Run("•  "));
                Write(text, heading ? line.TrimStart('#', ' ') : point ? line.Substring(2) : line);
                document.Children.Add(text);
            }
        }

        /// Z Markdownu wystarcza tu pogrubienie.
        private static void Write(TextBlock block, string line)
        {
            string[] parts = Regex.Split(line, "\\*\\*");
            for (int i = 0; i < parts.Length; i++) block.Inlines.Add(i % 2 == 1 && i < parts.Length - 1 ? (Inline)new Bold(new Run(parts[i])) : new Run(parts[i]));
        }
    }
}
