// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;

namespace Keel
{
    /// Dolny panel z tym, co potrzebne na bieżącym etapie.
    internal sealed class StagePanel : Grid
    {
        private readonly Session session;
        private readonly TextBlock pending = Ui.Text(13, true);
        private readonly LoadPanel load;
        private readonly StabilizePanel stabilize;
        private readonly ComparePanel compare;
        private readonly ExportPanel export;

        internal StagePanel(Session session)
        {
            this.session = session;
            Height = 155;
            Background = Ui.Brush("Panel");
            load = new LoadPanel(session);
            stabilize = new StabilizePanel(session);
            compare = new ComparePanel(session);
            export = new ExportPanel(session);
            foreach (FrameworkElement view in new FrameworkElement[] { pending, load, stabilize, compare, export })
            {
                view.Margin = new Thickness(20, 0, 20, 0);
                view.VerticalAlignment = VerticalAlignment.Center;
                Children.Add(view);
            }
        }

        internal void Update()
        {
            bool open = session.Analysis != null;
            pending.Text = Tr.Text("pending");
            pending.Show(!open && (session.Stage == Stage.Stabilize || session.Stage == Stage.Compare));
            load.Show(session.Stage == Stage.Load);
            stabilize.Show(open && session.Stage == Stage.Stabilize);
            compare.Show(open && session.Stage == Stage.Compare);
            export.Show(session.Stage == Stage.Export);
            if (session.Stage == Stage.Load) load.Update();
            else if (session.Stage == Stage.Export) export.Update();
            else if (open && session.Stage == Stage.Stabilize) stabilize.Update();
            else if (open) compare.Update();
        }

        /// Średnie i największe dodatkowe powiększenie wybranego klipu.
        internal static TextBlock CropFact()
        {
            var text = Ui.Text(12, true);
            text.TextWrapping = TextWrapping.Wrap;
            text.TextAlignment = TextAlignment.Right;
            text.MaxWidth = 200;
            text.HorizontalAlignment = HorizontalAlignment.Right;
            return text;
        }

        internal static void Update(TextBlock crop, Session session)
        {
            var report = session.Active?.Report;
            crop.Text = report == null ? "" : Tr.Text("zoom.used", Format.Percent(report.meanCrop), Format.Percent(report.maxCrop));
        }

        internal static Button Next(Session session, Stage stage)
        {
            var button = Ui.Button("Prominent", () => session.Stage = stage);
            button.HorizontalAlignment = HorizontalAlignment.Right;
            return button;
        }
    }

    // 1. Import

    internal sealed class LoadPanel : DockPanel
    {
        private readonly Session session;
        private readonly StackPanel facts = new StackPanel { Orientation = Orientation.Horizontal };
        private readonly TextBlock[] titles = new TextBlock[5], values = new TextBlock[5];
        private readonly Button next;

        internal LoadPanel(Session session)
        {
            this.session = session;
            next = StagePanel.Next(session, Stage.Stabilize);
            SetDock(next, Dock.Right);
            Children.Add(next);
            Children.Add(facts);
            double[] widths = { 230, 150, 90, 260, 200 };
            for (int i = 0; i < 5; i++)
            {
                titles[i] = Ui.Text(12, true);
                values[i] = Ui.Text();
                values[i].TextWrapping = TextWrapping.Wrap;
                values[i].TextTrimming = TextTrimming.CharacterEllipsis;
                values[i].MaxHeight = 36;
                values[i].MaxWidth = widths[i];
                values[i].HorizontalAlignment = HorizontalAlignment.Left;
                var fact = Ui.Column(5, titles[i], values[i]);
                fact.Margin = new Thickness(0, 0, 26, 0);
                facts.Children.Add(fact);
            }
        }

        private void Fact(int index, string title, string value)
        {
            ((UIElement)facts.Children[index]).Show(value != null);
            titles[index].Text = Tr.Text("fact." + title);
            values[index].Text = value ?? "";
        }

        internal void Update()
        {
            next.Content = Tr.Text("next.stabilize");
            var clip = session.Active;
            if (clip == null) return;
            var a = clip.Analysis;
            Fact(0, "clip", clip.Name);
            Fact(1, a == null ? "detected" : "image", a == null ? clip.Summary : a.width + " × " + a.height + ", " + Format.Rate(a.frameRate));
            values[1].MaxWidth = a == null ? 420 : 150;
            Fact(2, "length", a == null ? null : Format.Time(a.duration));
            Fact(3, "lens", a == null ? null : Tr.Text("optics.profile.value", a.profile.ModelName, a.profile.OriginName));
            Fact(4, "gyro", a == null ? null : !a.usesSensor ? Tr.Text("fact.gyro.skipped")
                : Tr.Text(a.faulty ? "fact.gyro.repaired" : "fact.gyro.healthy", Tr.Text("fact.gyro." + a.revision)));
        }
    }

    // 2. Stabilizacja

    internal sealed class StabilizePanel : Grid
    {
        private readonly Session session;
        private readonly ChoiceRow<double> degrees;
        private readonly SliderRow intensity, strength, horizon;
        private readonly CheckBox lens, auto;
        private readonly Button profile, all, next;
        private readonly TextBlock current = Ui.Text(12), limitName = Ui.Text(12, true), limitValue = Ui.Text(12), crop = StagePanel.CropFact();
        private readonly LevelSlider limit = new LevelSlider { Maximum = 0.6, Minimum = 0.05, Margin = new Thickness(0, 5, 0, 0) };
        private readonly StackPanel frame;

        internal StabilizePanel(Session session)
        {
            this.session = session;
            degrees = new ChoiceRow<double>(Session.Degrees, v => Tr.Text("degree." + Session.DegreeNames[Array.IndexOf(Session.Degrees, v)]),
                                            v => session.Change((ref StabilizationSettings s) => s.Intensity = v));
            intensity = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => s.Intensity = v));
            var first = Ui.Column(14, degrees, intensity);

            lens = Ui.Toggle("Switch", on => session.Change((ref StabilizationSettings s) => s.LensEnabled = on));
            current.TextTrimming = TextTrimming.CharacterEllipsis;
            var arrow = Ui.Icon("M0,3 L3.5,0 L7,3 M0,6 L3.5,9 L7,6", 8, 10, false);
            arrow.Margin = new Thickness(6, 0, 0, 0);
            profile = Ui.Button("Compact", ChooseProfile);
            profile.Content = Ui.Ends(current, arrow);
            profile.MinHeight = 24;
            profile.HorizontalAlignment = HorizontalAlignment.Stretch;
            profile.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            strength = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => s.LensStrength = v));
            var second = Ui.Column(9, lens, profile, strength);

            horizon = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => s.HorizonLock = v));
            auto = Ui.Toggle("Check", on => session.Change((ref StabilizationSettings s) => s.MaxCrop = on ? (double?)null : 0.25));
            auto.FontSize = 12;
            limit.Moved += v => session.Change((ref StabilizationSettings s) => s.MaxCrop = v);
            frame = Ui.Column(14, horizon, Ui.Column(0, Ui.Ends(limitName, Ui.Row(8, auto, limitValue)), limit));

            all = Ui.Button("Action", session.ApplyToAll);
            all.HorizontalAlignment = HorizontalAlignment.Right;
            next = StagePanel.Next(session, Stage.Compare);
            var last = Ui.Column(10, crop, all, next);

            var columns = new[]
            {
                new ColumnDefinition { Width = new GridLength(344) },
                new ColumnDefinition { Width = new GridLength(1.4, GridUnitType.Star), MinWidth = 240, MaxWidth = 356 },
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 206, MaxWidth = 266 },
                new ColumnDefinition { Width = new GridLength(0.2, GridUnitType.Star), MinWidth = 26 },
                new ColumnDefinition { Width = GridLength.Auto }
            };
            foreach (var column in columns) ColumnDefinitions.Add(column);
            second.Margin = frame.Margin = new Thickness(26, 0, 0, 0);
            FrameworkElement[] parts = { first, second, frame, last };
            int[] places = { 0, 1, 2, 4 };
            for (int i = 0; i < parts.Length; i++)
            {
                parts[i].VerticalAlignment = VerticalAlignment.Center;
                SetColumn(parts[i], places[i]);
                Children.Add(parts[i]);
            }
        }

        private static string Label(LensProfile p, string note)
        {
            var parts = new[] { p.ModelName, p.ModeText, Format.Number(p.fieldOfView, 0) + "°", note };
            return string.Join(" • ", parts.Where(t => t != null));
        }

        private void ChooseProfile()
        {
            if (session.Analysis == null) return;
            var menu = new ContextMenu { PlacementTarget = profile, Placement = PlacementMode.Top, VerticalOffset = -4 };
            Action<string, LensProfile> add = (title, value) =>
            {
                var item = new MenuItem { Header = title, IsChecked = session.Settings.Profile == value };
                item.Click += (s, e) => session.Choose(value);
                menu.Items.Add(item);
            };
            var own = session.Analysis.profile;
            add(Tr.Text("lens.automatic", Label(own, own.origin == "file" ? null : own.OriginName)), null);
            foreach (var group in session.Catalog.GroupBy(p => p.model))
            {
                menu.Items.Add(new MenuItem { Header = group.Key, IsEnabled = false });
                foreach (var item in group) add(Label(item, null), item);
            }
            menu.IsOpen = true;
        }

        internal void Update()
        {
            var s = session.Settings;
            var a = session.Analysis;
            degrees.Update(s.Intensity);
            intensity.Update(Tr.Text("intensity"), s.Intensity, Format.Percent(s.Intensity));
            lens.Content = Tr.Text("lens.enabled");
            lens.Set(s.LensEnabled);
            current.Text = s.Profile != null ? Label(s.Profile, Tr.Text("lens.manual")) : Label(a.profile, Format.Rate(a.frameRate));
            profile.Describe(Tr.Text("lens.profile"));
            strength.Update(Tr.Text("lens.strength"), s.LensStrength, Format.Percent(s.LensStrength));
            strength.IsEnabled = s.LensEnabled;
            horizon.Update(Tr.Text("horizon"), s.HorizonLock, s.HorizonLock > 0 ? Format.Percent(s.HorizonLock) : Tr.Text("off"));
            frame.IsEnabled = s.Intensity > 0;
            limitName.Text = Tr.Text("zoom.limit");
            auto.Content = Tr.Text("zoom.auto");
            auto.Set(!s.MaxCrop.HasValue);
            limitValue.Show(s.MaxCrop.HasValue);
            limitValue.Text = Format.Percent(s.MaxCrop ?? 0);
            limit.Value = s.MaxCrop ?? 0.25;
            limit.IsEnabled = s.MaxCrop.HasValue;
            limit.Describe(Tr.Text("zoom.limit"), false);
            StagePanel.Update(crop, session);
            all.Content = Tr.Text("applyToAll");
            all.IsEnabled = session.Clips.Count > 1;
            next.Content = Tr.Text("next.compare");
        }
    }

    // 3. Porównaj

    internal sealed class ComparePanel : DockPanel
    {
        private readonly Session session;
        private readonly ChoiceRow<Comparison> modes;
        private readonly TextBlock hint = Ui.Text(12, true), crop = StagePanel.CropFact();
        private readonly Button toggle, change, next;

        internal ComparePanel(Session session)
        {
            this.session = session;
            modes = new ChoiceRow<Comparison>((Comparison[])Enum.GetValues(typeof(Comparison)), v => Tr.Text(Key(v)), v => session.Comparison = v);
            toggle = Ui.Button("Action", () => session.ShowsOriginal = !session.ShowsOriginal);
            var help = Ui.Row(12, hint, toggle);
            help.Height = 28;
            var left = Ui.Column(10, modes, help);
            left.VerticalAlignment = VerticalAlignment.Center;
            change = Ui.Button("Action", () => session.Stage = Stage.Stabilize);
            next = StagePanel.Next(session, Stage.Export);
            var right = Ui.Column(12, crop, Ui.Row(8, change, next));
            right.VerticalAlignment = VerticalAlignment.Center;
            SetDock(right, Dock.Right);
            Children.Add(right);
            Children.Add(left);
        }

        private static string Key(Comparison mode) { return "compare." + char.ToLowerInvariant(mode.ToString()[0]) + mode.ToString().Substring(1); }

        internal void Update()
        {
            modes.Update(session.Comparison);
            hint.Text = Tr.Text(Key(session.Comparison) + ".hint");
            toggle.Show(session.Comparison == Comparison.Toggle);
            toggle.Content = Tr.Text(session.ShowsOriginal ? "compare.showResult" : "compare.showOriginal");
            StagePanel.Update(crop, session);
            change.Content = Tr.Text("compare.change");
            next.Content = Tr.Text("next.export");
        }
    }

    // 4. Eksport

    internal sealed class ExportPanel : Grid
    {
        private static readonly string[] Presets = { "original", "editing", "social" };
        private readonly Session session;
        private readonly DockPanel settings = new DockPanel(), running = new DockPanel();
        private readonly TextBlock[] names = { Ui.Text(12, true), Ui.Text(12, true), Ui.Text(12, true) };
        private readonly ChoiceRow<Scope> scopes;
        private readonly ChoiceRow<string> presets;
        private readonly TextBlock about = Ui.Text(12, true), outcome = Ui.Text(12), progress = Ui.Text();
        private readonly Button folder, reveal, store, comparison, start, pause, cancel;
        private readonly ProgressLine line = new ProgressLine();
        /// Czas pozostały odświeża się także wtedy, gdy postęp chwilowo stoi.
        private readonly DispatcherTimer clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };

        internal ExportPanel(Session session)
        {
            this.session = session;
            scopes = new ChoiceRow<Scope>((Scope[])Enum.GetValues(typeof(Scope)), ScopeName, v => session.Scope = v);
            presets = new ChoiceRow<string>(Presets, v => Tr.Text("preset." + v), v => session.Preset = v);
            folder = Ui.Button("Compact", session.ChooseFolder);
            about.TextWrapping = TextWrapping.Wrap;
            about.MaxWidth = 300;
            about.Margin = new Thickness(10, 0, 0, 0);

            var options = new Grid { VerticalAlignment = VerticalAlignment.Center };
            options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 54 });
            options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            options.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            FrameworkElement[] controls = { scopes, presets, folder };
            for (int i = 0; i < 3; i++)
            {
                options.RowDefinitions.Add(new RowDefinition { Height = new GridLength(37) });
                names[i].Margin = new Thickness(0, 0, 10, 0);
                Put(options, names[i], i, 0);
                Put(options, controls[i], i, 1);
            }
            Put(options, about, 1, 2);

            outcome.TextWrapping = TextWrapping.Wrap;
            outcome.TextAlignment = TextAlignment.Right;
            outcome.TextTrimming = TextTrimming.CharacterEllipsis;
            outcome.MaxHeight = 50;
            outcome.MaxWidth = 300;
            reveal = Ui.Button("Compact", Reveal);
            store = Ui.Button("Compact", Store.Open);
            comparison = Ui.Button("Action", session.ExportComparison);
            start = Ui.Button("Prominent", session.Export);
            var result = Ui.Row(8, outcome, reveal, store);
            result.HorizontalAlignment = HorizontalAlignment.Right;
            var actions = Ui.Row(8, comparison, start);
            actions.HorizontalAlignment = HorizontalAlignment.Right;
            var right = Ui.Column(10, result, actions);
            right.VerticalAlignment = VerticalAlignment.Center;
            right.Margin = new Thickness(16, 0, 0, 0);
            DockPanel.SetDock(right, Dock.Right);
            settings.Children.Add(right);
            settings.Children.Add(options);

            pause = Ui.Button("Action", session.Exports.TogglePause);
            cancel = Ui.Button("Action", session.Exports.Cancel);
            var controlsRow = Ui.Row(12, pause, cancel);
            controlsRow.Margin = new Thickness(26, 0, 0, 0);
            DockPanel.SetDock(controlsRow, Dock.Right);
            progress.TextTrimming = TextTrimming.CharacterEllipsis;
            running.Children.Add(controlsRow);
            running.Children.Add(Ui.Column(12, progress, line));
            Children.Add(settings);
            Children.Add(running);
            clock.Tick += (s, e) => Update();
        }

        private static void Put(Grid grid, UIElement item, int row, int column)
        {
            SetRow(item, row);
            SetColumn(item, column);
            grid.Children.Add(item);
        }

        private string ScopeName(Scope scope)
        {
            string key = "scope." + scope.ToString().ToLowerInvariant();
            return scope == Scope.Active ? Tr.Text(key) : Tr.Text(key, session.Targets(scope).Count.ToString());
        }

        private void Reveal()
        {
            var last = session.Exports.Jobs.LastOrDefault(j => j.State == JobState.Finished);
            if (last != null && File.Exists(last.Result)) Process.Start("explorer.exe", "/select,\"" + last.Result + "\"");
        }

        internal void Update()
        {
            var queue = session.Exports;
            settings.Show(!queue.IsRunning);
            running.Show(queue.IsRunning);
            clock.IsEnabled = queue.IsRunning;
            if (queue.IsRunning)
            {
                progress.Text = ProgressText(queue);
                line.Fraction = queue.Fraction;
                pause.Content = Tr.Text(queue.IsPaused ? "export.resume" : "export.pause");
                cancel.Content = Tr.Text("export.cancel");
                return;
            }
            string[] titles = { "export.files", "export.quality", "export.folder" };
            for (int i = 0; i < 3; i++) names[i].Text = Tr.Text(titles[i]);
            scopes.Update(session.Scope);
            presets.Update(session.Preset);
            about.Text = Tr.Text("preset." + session.Preset + ".text");
            folder.Content = session.Folder == null ? Tr.Text("export.chooseFolder") : Short(session.Folder);
            folder.Describe(session.Folder ?? Tr.Text("export.chooseFolder"));
            int count = session.Targets(session.Scope).Count;
            comparison.Content = Tr.Text("export.comparison");
            comparison.IsEnabled = session.Analysis != null;
            comparison.Describe(Tr.Text("export.comparison.hint"));
            start.Content = count > 1 ? Tr.Text("export.startMany", count.ToString()) : Tr.Text("export.start");
            start.IsEnabled = count > 0;
            Outcome(queue);
        }

        private static string Short(string path)
        {
            string name = System.IO.Path.GetFileName(path);
            return string.IsNullOrEmpty(name) ? path : name;
        }

        private void Outcome(ExportQueue queue)
        {
            var failed = queue.Jobs.FirstOrDefault(j => j.State == JobState.Failed);
            var finished = queue.Jobs.Where(j => j.State == JobState.Finished).ToList();
            reveal.Show(failed == null && finished.Count > 0);
            reveal.Content = Tr.Text("export.reveal");
            store.Show(failed != null && (failed.Failure.Key == "error.noEncoder" || failed.Failure.Key == "error.noDecoder"));
            store.Content = Tr.Text("store.open");
            outcome.Foreground = Ui.Brush(failed == null && finished.Count == 0 ? "Secondary" : "Text");
            if (failed != null) outcome.Text = Tr.Text("export.failure", failed.Clip.Name, failed.Failure.ToString());
            else if (finished.Count > 0)
            {
                string saved = finished.Count == 1 ? Tr.Text("export.saved", System.IO.Path.GetFileName(finished[0].Result)) : Tr.Text("export.savedMany", finished.Count.ToString());
                outcome.Text = finished.Any(j => j.DepthReduced) ? saved + "\n" + Tr.Text("export.reduced") : saved;
            }
            else outcome.Text = Tr.Text("export.size", Format.Size(session.ExpectedSize));
        }

        private static string ProgressText(ExportQueue queue)
        {
            int done = queue.Jobs.Count(j => j.Fraction == 1), all = queue.Jobs.Count;
            string name = queue.Jobs.FirstOrDefault(j => j.State == JobState.Running)?.Clip.Name ?? "", total = Format.Percent(queue.Fraction);
            string text = all > 1 ? Tr.Text("export.progressMany", Math.Min(done + 1, all).ToString(), all.ToString(), name, total) : Tr.Text("export.progress", name, total);
            if (queue.IsPaused) return Tr.Text("export.paused", text);
            return queue.Remaining.HasValue ? Tr.Text("export.remaining", text, Format.Duration(queue.Remaining.Value)) : text;
        }
    }

    internal static class Store
    {
        /// Otwiera kartę rozszerzenia wideo HEVC w aplikacji Microsoft Store. Dzieje się to tylko po kliknięciu.
        internal static void Open()
        {
            try { Process.Start(new ProcessStartInfo("ms-windows-store://pdp/?ProductId=9NMZLZ57R3T7") { UseShellExecute = true }); }
            catch (System.ComponentModel.Win32Exception)
            {
                // Komputer bez Microsoft Store; komunikat nad przyciskiem mówi, czego szukać.
            }
        }
    }
}
