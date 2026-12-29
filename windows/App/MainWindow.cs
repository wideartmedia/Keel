// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace Keel
{
    public sealed class MainWindow : Window
    {
        private readonly Session session;
        private readonly Border queueSide, drawerSide, bottom;
        private readonly List<Action> views = new List<Action>();
        private readonly PreviewArea preview;
        private bool usesKeyboard, isClosing, canClose;

        public MainWindow(Session session)
        {
            this.session = session;
            Title = "Keel";
            Width = 1280;
            Height = 900;
            MinWidth = 1160;
            MinHeight = 740;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = Ui.Brush("Window");
            Foreground = Ui.Brush("Text");
            FontFamily = new FontFamily("Segoe UI");
            FontSize = 13;
            UseLayoutRounding = true;
            AllowDrop = true;
            TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
            Icon = BitmapFrame.Create(new Uri("pack://application:,,,/Keel;component/Keel.ico"));

            var bar = new StageBar(session, ShowAbout);
            var queue = new QueueList(session);
            preview = new PreviewArea(session);
            var transport = new Transport(session);
            var drawer = new DiagnosticsDrawer(session);
            var panel = new StagePanel(session);
            views.AddRange(new Action[] { bar.Update, queue.Update, preview.Update, transport.Update, drawer.Update, panel.Update });

            var center = new DockPanel();
            DockPanel.SetDock(transport, Dock.Bottom);
            center.Children.Add(transport);
            center.Children.Add(preview);
            queueSide = new Border { Child = queue, BorderBrush = Ui.Brush("Line"), BorderThickness = new Thickness(0, 0, 1, 0) };
            drawerSide = new Border { Child = drawer, BorderBrush = Ui.Brush("Line"), BorderThickness = new Thickness(1, 0, 0, 0) };
            bottom = new Border { Child = panel, BorderBrush = Ui.Brush("Line"), BorderThickness = new Thickness(0, 1, 0, 0) };
            var top = new Border { Child = bar, BorderBrush = Ui.Brush("Line"), BorderThickness = new Thickness(0, 0, 0, 1) };
            var root = new DockPanel();
            foreach (var item in new[] { Tuple.Create(top, Dock.Top), Tuple.Create(bottom, Dock.Bottom), Tuple.Create(queueSide, Dock.Left), Tuple.Create(drawerSide, Dock.Right) })
            {
                DockPanel.SetDock(item.Item1, item.Item2);
                root.Children.Add(item.Item1);
            }
            root.Children.Add(center);
            Content = root;

            session.Changed += Refresh;
            session.Problem += message => Say(message.ToString());
            Localizer.Changed += Refresh;
            SourceInitialized += (s, e) => Darken(this);
            DragEnter += Consider;
            DragOver += Consider;
            Drop += (s, e) => { var files = e.Data.GetData(DataFormats.FileDrop) as string[]; if (files != null) session.Add(files); };
            PreviewMouseDown += (s, e) => usesKeyboard = false;
            PreviewKeyDown += Shortcut;
            Closing += Leave;
            Refresh();
        }

        private void Refresh()
        {
            queueSide.Show(session.Clips.Count > 0);
            bottom.Show(session.Clips.Count > 0);
            drawerSide.Show(session.ShowsDiagnostics);
            foreach (var update in views) update();
        }

        private static void Consider(object sender, DragEventArgs e)
        {
            e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        }

        /// Ciemny pasek tytułu; starsze wydania Windows 10 pomijają to ustawienie.
        internal static void Darken(Window window)
        {
            int on = 1;
            Native.DwmSetWindowAttribute(new WindowInteropHelper(window).Handle, 20, ref on, sizeof(int));
        }

        private void Say(string text) { new QuestionWindow(this, Tr.Text("alert.title"), text, Tr.Text("alert.close"), null).ShowDialog(); }
        private void ShowAbout() { new AboutWindow { Owner = this }.ShowDialog(); }

        private void Shortcut(object sender, KeyEventArgs e)
        {
            var key = e.Key == Key.System ? e.SystemKey : e.Key;
            if (key == Key.Tab) usesKeyboard = true;
            if (Keyboard.Modifiers == ModifierKeys.Control)
            {
                if (key == Key.O) session.ChooseFiles();
                else if (key == Key.D) session.ShowsDiagnostics = !session.ShowsDiagnostics;
                else if (key == Key.E && session.Targets(session.Scope).Count > 0 && !session.Exports.IsRunning) { session.Stage = Stage.Export; session.Export(); }
                else return;
                e.Handled = true;
                return;
            }
            if (Keyboard.Modifiers != ModifierKeys.None || session.Analysis == null) return;
            // Przy obsłudze samą klawiaturą spacja i strzałki należą do zaznaczonej kontrolki.
            bool taken = usesKeyboard && (Keyboard.FocusedElement is ButtonBase || Keyboard.FocusedElement is LevelSlider);
            switch (key)
            {
                case Key.Space: if (taken) return; session.Player.Toggle(); break;
                case Key.Right: if (taken) return; session.Player.Move(1); break;
                case Key.Left: if (taken) return; session.Player.Move(-1); break;
                case Key.B:
                    bool original = session.ShowsOriginal;
                    session.Stage = Stage.Compare;
                    session.Comparison = Comparison.Toggle;
                    session.ShowsOriginal = !original;
                    break;
                case Key.Z: session.IsMagnified = !session.IsMagnified; break;
                case Key.I: session.Mark(true); break;
                case Key.O: session.Mark(false); break;
                case Key.X: session.ClearMarks(); break;
                default: return;
            }
            e.Handled = true;
        }

        /// Okno znika dopiero wtedy, gdy zadania przerwą pracę i usuną po sobie pliki.
        private async void Leave(object sender, CancelEventArgs e)
        {
            if (canClose) return;
            e.Cancel = true;
            if (isClosing) return;
            if (session.Exports.IsRunning)
            {
                var question = new QuestionWindow(this, Tr.Text("quit.title"), Tr.Text("quit.text"), Tr.Text("quit.continue"), Tr.Text("quit.confirm"));
                question.ShowDialog();
                if (!question.Confirmed) return;
            }
            isClosing = true;
            IsEnabled = false;
            preview.Stop();
            await session.ShutDown();
            canClose = true;
            Close();
        }
    }

    /// Krótkie pytanie albo komunikat w barwach programu.
    internal sealed class QuestionWindow : Window
    {
        internal bool Confirmed { get; private set; }

        internal QuestionWindow(Window owner, string title, string text, string close, string confirm)
        {
            Owner = owner;
            Title = "Keel";
            Background = Ui.Brush("Panel");
            FontFamily = owner.FontFamily;
            FontSize = 13;
            SizeToContent = SizeToContent.WidthAndHeight;
            ResizeMode = ResizeMode.NoResize;
            ShowInTaskbar = false;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            SourceInitialized += (s, e) => MainWindow.Darken(this);
            var heading = Ui.Text(15, false, true);
            heading.Text = title;
            var body = Ui.Text(13, true);
            body.Text = text;
            body.TextWrapping = TextWrapping.Wrap;
            body.MaxWidth = 420;
            var first = Ui.Button("Prominent", Close);
            first.Content = close;
            first.IsDefault = first.IsCancel = true;
            var buttons = Ui.Row(8, first);
            if (confirm != null)
            {
                var second = Ui.Button("Action", () => { Confirmed = true; Close(); });
                second.Content = confirm;
                second.Margin = new Thickness(8, 0, 0, 0);
                buttons.Children.Add(second);
            }
            buttons.HorizontalAlignment = HorizontalAlignment.Right;
            var column = Ui.Column(12, heading, body, buttons);
            column.Margin = new Thickness(22);
            Content = column;
        }
    }

    /// Pasek etapów: jedyna nawigacja programu.
    internal sealed class StageBar : Grid
    {
        private readonly Session session;
        private readonly List<RadioButton> stages = new List<RadioButton>();
        private readonly Button language, diagnostics, about;
        private readonly TextBlock code = Ui.Text(12);

        internal StageBar(Session session, Action showAbout)
        {
            this.session = session;
            Height = 48;
            Background = Ui.Brush("Panel");
            var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            foreach (Stage stage in Enum.GetValues(typeof(Stage)))
            {
                var target = stage;
                if (stages.Count > 0)
                {
                    var arrow = Ui.Icon("M0,0 L4,4 L0,8", 5, 9, false);
                    arrow.Stroke = Ui.Brush("Secondary");
                    arrow.Margin = new Thickness(10, 0, 10, 0);
                    row.Children.Add(arrow);
                }
                var button = Ui.Option(() => session.Stage = target);
                button.FontSize = 13;
                button.Height = 28;
                button.Padding = new Thickness(12, 0, 12, 0);
                stages.Add(button);
                row.Children.Add(button);
            }
            Children.Add(row);

            var name = Ui.Text(15, false, true);
            name.Text = "Keel";
            var brand = Ui.Row(9, new KeelMark { Width = 20, Height = 20 }, name);
            brand.Margin = new Thickness(14, 0, 0, 0);
            brand.HorizontalAlignment = HorizontalAlignment.Left;
            Children.Add(brand);

            language = Ui.Button("Action", ChooseLanguage);
            language.Padding = new Thickness(9, 0, 9, 0);
            language.Content = Ui.Row(5, Ui.Icon("M6,0 A6,6 0 1 1 5.99,0 M6,0 A2.6,6 0 1 1 5.99,0 M0,6 L12,6", 13, 13, false), code);
            diagnostics = Ui.Button("Action", () => session.ShowsDiagnostics = !session.ShowsDiagnostics);
            about = Ui.Button("Action", showAbout);
            about.Padding = new Thickness(9, 0, 9, 0);
            about.Content = Ui.Icon("M6,0 A6,6 0 1 1 5.99,0 M6,5 L6,9.2 M6,2.6 L6,3.9", 13, 13, false);
            var tools = Ui.Row(9, language, diagnostics, about);
            tools.Margin = new Thickness(0, 0, 14, 0);
            tools.HorizontalAlignment = HorizontalAlignment.Right;
            Children.Add(tools);
        }

        private void ChooseLanguage()
        {
            var menu = new ContextMenu { PlacementTarget = language, Placement = PlacementMode.Bottom, VerticalOffset = 4 };
            for (int i = 0; i < Localizer.Languages.Length; i++)
            {
                string wanted = Localizer.Languages[i];
                var item = new MenuItem { Header = Localizer.Names[i], IsChecked = wanted == Localizer.Language };
                item.Click += (s, e) => Settings.Language = wanted;
                menu.Items.Add(item);
            }
            menu.IsOpen = true;
        }

        internal void Update()
        {
            for (int i = 0; i < stages.Count; i++)
            {
                var stage = (Stage)(i + 1);
                stages[i].Content = i + 1 + ". " + Tr.Text("stage." + stage.ToString().ToLowerInvariant());
                stages[i].Set(session.Stage == stage);
                stages[i].IsEnabled = stage == Stage.Load || session.Clips.Count > 0;
            }
            code.Text = Localizer.Language.ToUpperInvariant();
            language.Describe(Tr.Text("language"));
            about.Describe(Tr.Text("menu.about"));
            diagnostics.Content = Tr.Text(session.ShowsDiagnostics ? "diagnostics.hide" : "diagnostics.show");
        }
    }

    /// Lista nagrań po lewej stronie okna.
    internal sealed class QueueList : DockPanel
    {
        private readonly Session session;
        private readonly TextBlock title = Ui.Text(13, false, true), count = Ui.Text(13, true);
        private readonly Button add;
        private readonly StackPanel list = new StackPanel { Margin = new Thickness(6, 0, 6, 8) };
        private readonly Dictionary<Clip, ClipRow> rows = new Dictionary<Clip, ClipRow>();

        internal QueueList(Session session)
        {
            this.session = session;
            Width = 267;
            Background = Ui.Brush("Panel");
            add = Ui.Button("Action", session.ChooseFiles);
            var header = Ui.Ends(Ui.Row(8, title, count), add);
            header.Height = 44;
            header.Margin = new Thickness(12, 0, 12, 0);
            SetDock(header, Dock.Top);
            Children.Add(header);
            Children.Add(new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = list, Focusable = false });
        }

        internal void Update()
        {
            title.Text = Tr.Text("queue.title");
            count.Text = session.Clips.Count.ToString();
            add.Content = Tr.Text("queue.add");
            foreach (var clip in rows.Keys.Except(session.Clips).ToList()) { list.Children.Remove(rows[clip]); rows.Remove(clip); }
            foreach (var clip in session.Clips)
            {
                ClipRow row;
                if (!rows.TryGetValue(clip, out row)) { rows[clip] = row = new ClipRow(session, clip); list.Children.Add(row); }
                row.Update();
            }
        }
    }

    internal sealed class ClipRow : Button
    {
        private readonly Session session;
        private readonly Clip clip;
        private readonly CheckBox chosen;
        private readonly Border shape = new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(8), Margin = new Thickness(0, 0, 0, 2) };
        private readonly Border picture = new Border { Width = 68, Height = 51, CornerRadius = new CornerRadius(4), Background = Ui.Brush("Control"), VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock name = Ui.Text(12), summary = Ui.Text(11, true), note = Ui.Text(11);
        private readonly ProgressLine line = new ProgressLine();
        private readonly DockPanel status = new DockPanel();

        internal ClipRow(Session session, Clip clip)
        {
            this.session = session;
            this.clip = clip;
            Background = Brushes.Transparent;
            FocusVisualStyle = (Style)Application.Current.FindResource("Focus");
            chosen = Ui.Toggle("Check", on => { clip.IsChosen = on; session.Scope = Scope.Chosen; session.Notify(); });
            chosen.Margin = new Thickness(0, 0, 3, 0);
            name.Text = clip.Name;
            name.TextTrimming = summary.TextTrimming = TextTrimming.CharacterEllipsis;
            summary.TextWrapping = TextWrapping.Wrap;
            summary.MaxHeight = 32;
            note.Margin = new Thickness(6, 0, 0, 0);
            DockPanel.SetDock(note, Dock.Right);
            status.Children.Add(note);
            status.Children.Add(line);
            var texts = Ui.Column(3, name, summary, status);
            texts.Margin = new Thickness(10, 0, 0, 0);
            texts.VerticalAlignment = VerticalAlignment.Center;
            var row = new DockPanel();
            DockPanel.SetDock(chosen, Dock.Left);
            DockPanel.SetDock(picture, Dock.Left);
            row.Children.Add(chosen);
            row.Children.Add(picture);
            row.Children.Add(texts);
            shape.Child = row;
            Content = shape;
            // Bez własnego szablonu przycisk pokazuje samą zawartość.
            var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
            Template = new ControlTemplate(typeof(ClipRow)) { VisualTree = presenter };
            HorizontalContentAlignment = HorizontalAlignment.Stretch;
            ToolTip = clip.Name;
            // Kliknięcie pola wyboru w środku wiersza też tu dociera.
            Click += (s, e) => { if (e.OriginalSource == this) session.Activate(clip); };
            var remove = new MenuItem();
            remove.Click += (s, e) => session.Remove(clip);
            ContextMenu = new ContextMenu { Items = { remove } };
            ContextMenu.Opened += (s, e) => { remove.Header = Tr.Text("queue.remove"); remove.IsEnabled = !session.Exports.IsRunning; };
        }

        internal void Update()
        {
            bool active = session.Active == clip;
            shape.Background = active ? Ui.Brush("Control") : Brushes.Transparent;
            chosen.Show(session.Stage == Stage.Export);
            chosen.Set(clip.IsChosen);
            chosen.Describe(Tr.Text("queue.choose"), false);
            name.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
            summary.Text = clip.Summary;
            if (clip.Thumbnail != null && !(picture.Background is ImageBrush)) picture.Background = new ImageBrush(clip.Thumbnail) { Stretch = Stretch.UniformToFill };

            var job = session.Exports.Job(clip);
            if (job != null && (session.Exports.IsRunning || session.Stage == Stage.Export))
            {
                if (job.State == JobState.Running) Progress("state.exporting", job.Progress);
                else Note(job.State == JobState.Waiting ? "state.exportWaiting" : job.State == JobState.Finished ? "state.exported" : job.State == JobState.Failed ? "state.exportFailed" : "state.exportCancelled");
            }
            else if (clip.State == ClipState.Analyzing) Progress("state.analyzing", clip.Fraction);
            else Note("state." + clip.State.ToString().ToLowerInvariant());
            this.Describe(clip.Name + ", " + clip.Summary + ", " + note.Text, false);
        }

        private void Note(string key)
        {
            line.Show(false);
            DockPanel.SetDock(note, Dock.Left);
            note.Margin = new Thickness(0);
            note.Text = Tr.Text(key);
        }

        private void Progress(string key, double fraction)
        {
            line.Show(true);
            line.Fraction = fraction;
            DockPanel.SetDock(note, Dock.Right);
            note.Margin = new Thickness(6, 0, 0, 0);
            note.Text = Tr.Text(key) + " " + Format.Percent(fraction);
        }
    }

    /// Środek okna: podgląd z napisami albo stan analizy.
    internal sealed class PreviewArea : Grid
    {
        private readonly Session session;
        private readonly PreviewSurface surface;
        private readonly Canvas overlay = new Canvas { IsHitTestVisible = false, ClipToBounds = true };
        private readonly Border before = Caption(), after = Caption();
        private readonly Grid stage = new Grid { Background = Brushes.Transparent };
        private readonly QuickSettings quick;
        private readonly DropPrompt prompt;
        private readonly StackPanel state;
        private readonly TextBlock heading = Ui.Text(15, false, true), detail = Ui.Text(13, true);
        private readonly ProgressLine line = new ProgressLine { Width = 280 };
        private readonly Button retry, remove, store;
        private readonly StackPanel choices;
        private Point? grabbed;
        private Point origin;
        private bool movesDivider;

        internal PreviewArea(Session session)
        {
            this.session = session;
            Background = Ui.Brush("Preview");
            ClipToBounds = true;
            surface = new PreviewSurface(session.Player.Pause);
            surface.SizeChanged += (s, e) => Update();
            quick = new QuickSettings(session);
            overlay.Children.Add(before);
            overlay.Children.Add(after);
            stage.Children.Add(surface);
            stage.Children.Add(overlay);
            stage.Children.Add(quick);
            Children.Add(stage);
            prompt = new DropPrompt(session);
            Children.Add(prompt);

            retry = Ui.Button("Action", () => session.AnalyzeAgain(session.Active));
            remove = Ui.Button("Action", () => session.Remove(session.Active));
            store = Ui.Button("Prominent", Store.Open);
            choices = Ui.Row(8, store, retry, remove);
            choices.HorizontalAlignment = line.HorizontalAlignment = heading.HorizontalAlignment = detail.HorizontalAlignment = HorizontalAlignment.Center;
            detail.TextWrapping = TextWrapping.Wrap;
            detail.TextAlignment = TextAlignment.Center;
            detail.MaxWidth = 440;
            state = Ui.Column(14, heading, line, detail, choices);
            state.VerticalAlignment = VerticalAlignment.Center;
            Children.Add(state);

            surface.MouseLeftButtonDown += Grab;
            surface.MouseMove += Drag;
            surface.MouseLeftButtonUp += (s, e) => surface.ReleaseMouseCapture();
            surface.LostMouseCapture += (s, e) => { grabbed = null; if (session.Comparison == Comparison.Toggle) session.ShowsOriginal = false; };
        }

        internal void Stop() { surface.Stop(); }

        private static Border Caption()
        {
            var text = Ui.Text(12, false, true);
            text.Margin = new Thickness(8, 0, 8, 0);
            return new Border { Height = 22, CornerRadius = new CornerRadius(4), Background = new SolidColorBrush(Color.FromArgb(153, 0, 0, 0)), Child = text };
        }

        internal void Update()
        {
            var clip = session.Active;
            bool ready = clip != null && clip.State == ClipState.Ready && clip.HasPlan;
            prompt.Show(clip == null);
            prompt.Update();
            stage.Show(ready);
            state.Show(clip != null && !ready);
            surface.Update(session);
            quick.Show(session.Stage == Stage.Compare);
            quick.Update();
            if (ready) { Place(); return; }
            if (clip == null) return;
            bool failed = clip.State == ClipState.Failed, analyzing = clip.State == ClipState.Analyzing;
            string[] steps = { "telemetry", "sync", "repair", "vision" };
            heading.Text = failed ? Tr.Text("preview.failed") : analyzing ? Tr.Text("analysis." + steps[clip.Step]) : Tr.Text("preview.waiting");
            detail.Text = failed ? clip.Failure.ToString() : clip.Name;
            line.Show(analyzing);
            line.Fraction = clip.Fraction;
            choices.Show(failed);
            store.Show(failed && clip.Failure.Key == "error.noDecoder");
            store.Content = Tr.Text("store.open");
            retry.Content = Tr.Text("preview.retry");
            remove.Content = Tr.Text("queue.remove");
        }

        /// Położenie obrazów w punktach okna: obraz przed, obraz po i ich widoczne części.
        private Rect[] Boxes()
        {
            var values = new double[16];
            Native.keel_player_layout(session.Active.Handle, surface.View(session), surface.PixelWidth, surface.PixelHeight, values);
            double scale = surface.Scale;
            return Enumerable.Range(0, 4).Select(i => new Rect(values[i * 4] / scale, values[i * 4 + 1] / scale, values[i * 4 + 2] / scale, values[i * 4 + 3] / scale)).ToArray();
        }

        private void Place()
        {
            int mode = session.PreviewMode;
            bool compares = session.Stage == Stage.Compare && mode != 4 && surface.ActualWidth > 1;
            before.Show(compares && mode != 0);
            after.Show(compares && mode != 1);
            if (!compares) return;
            ((TextBlock)before.Child).Text = Tr.Text("label.before");
            ((TextBlock)after.Child).Text = Tr.Text("label.after");
            var boxes = Boxes();
            Rect left = Rect.Intersect(boxes[0], boxes[2]), right = Rect.Intersect(boxes[1], boxes[3]);
            if (left.IsEmpty || right.IsEmpty) return;
            Canvas.SetLeft(before, left.X + 10);
            Canvas.SetTop(before, left.Y + 10);
            after.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            Canvas.SetLeft(after, mode == 2 ? left.Right - 10 - after.DesiredSize.Width : right.X + 10);
            Canvas.SetTop(after, right.Y + 10);
        }

        private void Grab(object sender, MouseButtonEventArgs e)
        {
            if (session.Active == null || !surface.CaptureMouse()) return;
            origin = e.GetPosition(surface);
            grabbed = session.Focus;
            bool magnified = session.IsMagnified && session.CanMagnify, split = session.Stage == Stage.Compare && session.Comparison == Comparison.Split;
            movesDivider = split && (!magnified || Math.Abs(origin.X - session.Divider * surface.ActualWidth) < 24);
            if (session.Stage == Stage.Compare && session.Comparison == Comparison.Toggle) session.ShowsOriginal = true;
            Drag(sender, e);
        }

        /// Przeciąganie przesuwa linię podziału, a w powiększeniu także obraz.
        private void Drag(object sender, MouseEventArgs e)
        {
            if (!grabbed.HasValue || session.Active == null || !session.Active.HasPlan) return;
            var at = e.GetPosition(surface);
            var image = Boxes()[0];
            if (movesDivider)
            {
                double from = Math.Max(image.Left, 0), to = Math.Min(image.Right, surface.ActualWidth);
                session.Divider = Math.Min(Math.Max(at.X, from), to) / surface.ActualWidth;
            }
            else if (session.IsMagnified && session.CanMagnify && image.Width > 0)
            {
                session.Focus = new Point(Math.Min(Math.Max(grabbed.Value.X - (at.X - origin.X) / image.Width, 0), 1),
                                          Math.Min(Math.Max(grabbed.Value.Y - (at.Y - origin.Y) / image.Height, 0), 1));
            }
        }
    }

    /// Wysuwany panel z dwoma suwakami, dostępny podczas porównywania.
    internal sealed class QuickSettings : StackPanel
    {
        private readonly Session session;
        private readonly SliderRow intensity, lens;
        private readonly Border panel;
        private readonly Button button;

        internal QuickSettings(Session session)
        {
            this.session = session;
            // Dół podglądu, bo u góry leżą napisy przed i po.
            HorizontalAlignment = HorizontalAlignment.Right;
            VerticalAlignment = VerticalAlignment.Bottom;
            Margin = new Thickness(10);
            intensity = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => s.Intensity = v));
            lens = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => { s.LensStrength = v; s.LensEnabled = v > 0; }));
            panel = new Border { Width = 232, Padding = new Thickness(14), CornerRadius = new CornerRadius(8), Background = Ui.Brush("Panel"), Child = Ui.Column(14, intensity, lens) };
            button = Ui.Button("Action", () => session.ShowsQuickSettings = !session.ShowsQuickSettings);
            button.HorizontalAlignment = HorizontalAlignment.Right;
            button.Margin = new Thickness(0, 8, 0, 0);
            Children.Add(panel);
            Children.Add(button);
        }

        internal void Update()
        {
            var s = session.Settings;
            panel.Show(session.ShowsQuickSettings);
            button.Content = Tr.Text(session.ShowsQuickSettings ? "quick.hide" : "quick.show");
            intensity.Update(Tr.Text("intensity"), s.Intensity, Format.Percent(s.Intensity));
            lens.Update(Tr.Text("lens.enabled"), s.LensEnabled ? s.LensStrength : 0, s.LensEnabled ? Format.Percent(s.LensStrength) : Tr.Text("off"));
        }
    }

    internal sealed class DropPrompt : Grid
    {
        private readonly TextBlock title = Ui.Text(20), text = Ui.Text(13, true);
        private readonly Button button;

        internal DropPrompt(Session session)
        {
            HorizontalAlignment = HorizontalAlignment.Center;
            VerticalAlignment = VerticalAlignment.Center;
            button = Ui.Button("Prominent", session.ChooseFiles);
            title.HorizontalAlignment = text.HorizontalAlignment = button.HorizontalAlignment = HorizontalAlignment.Center;
            var column = Ui.Column(16, title, text, button);
            column.Margin = new Thickness(48);
            Children.Add(new Rectangle { RadiusX = 12, RadiusY = 12, Stroke = Ui.Brush("Control"), StrokeThickness = 1.5, StrokeDashArray = new DoubleCollection { 4.7, 4 } });
            Children.Add(column);
        }

        internal void Update()
        {
            title.Text = Tr.Text("drop.title");
            text.Text = Tr.Text("drop.text");
            button.Content = Tr.Text("drop.button");
        }
    }

    internal sealed class Transport : DockPanel
    {
        private readonly Session session;
        private readonly Path icon;
        private readonly Button play, markIn, markOut, clear, zoom;
        private readonly LevelSlider position = new LevelSlider { VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock time = Ui.Text(12, true);
        private static readonly Geometry Triangle = Geometry.Parse("M2,1 L12,7 L2,13 Z"), Bars = Geometry.Parse("M2,1 L5,1 L5,13 L2,13 Z M9,1 L12,1 L12,13 L9,13 Z");

        internal Transport(Session session)
        {
            this.session = session;
            Height = 40;
            Background = Ui.Brush("Panel");
            icon = Ui.Icon("M0,0", 14, 14, true);
            play = Ui.Button("Action", session.Player.Toggle);
            play.Background = Brushes.Transparent;
            play.Padding = new Thickness(7, 0, 7, 0);
            play.Margin = new Thickness(14, 0, 12, 0);
            play.Content = icon;
            markIn = Ui.Button("Compact", () => session.Mark(true));
            markOut = Ui.Button("Compact", () => session.Mark(false));
            clear = Ui.Button("Compact", session.ClearMarks);
            zoom = Ui.Button("Compact", () => session.IsMagnified = !session.IsMagnified);
            markIn.Content = "In";
            markOut.Content = "Out";
            var tools = Ui.Row(12, time, markIn, markOut, clear, zoom);
            tools.Margin = new Thickness(12, 0, 14, 0);
            SetDock(play, Dock.Left);
            SetDock(tools, Dock.Right);
            Children.Add(play);
            Children.Add(tools);
            Children.Add(position);
            position.Moved += v => session.Player.Seek((int)Math.Round(v));
            session.Player.Moved += Follow;
        }

        private void Follow()
        {
            var player = session.Player;
            position.Value = player.Frame;
            time.Text = Format.Time(player.Frame / player.Rate) + " / " + Format.Time(player.Count / player.Rate);
        }

        internal void Update()
        {
            this.Show(session.Analysis != null);
            var player = session.Player;
            icon.Data = player.IsPlaying ? Bars : Triangle;
            play.Describe(Tr.Text(player.IsPlaying ? "transport.pause" : "transport.play"));
            position.Maximum = Math.Max(player.Count - 1, 1);
            position.Describe(Tr.Text("transport.position"), false);
            var marks = session.Active?.Marks;
            if (marks != null) position.Highlight(marks.Item1, Math.Max(marks.Item2 - 1, marks.Item1 + 1)); else position.ClearHighlight();
            markIn.Describe(Tr.Text("transport.in"));
            markOut.Describe(Tr.Text("transport.out"));
            clear.Show(marks != null);
            clear.Content = Tr.Text("transport.clear");
            clear.Describe(Tr.Text("transport.clear.hint"));
            zoom.Content = session.IsMagnified ? Tr.Text("transport.fit") : Format.Percent(1);
            zoom.IsEnabled = session.CanMagnify;
            zoom.Describe(Tr.Text("transport.zoom.hint"));
            Follow();
        }
    }
}
