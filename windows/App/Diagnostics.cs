// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Keel
{
    /// Wysuwany panel: wykres żyroskopu, ustawienia zaawansowane, obiektyw, synchronizacja, czujnik i pliki tymczasowe.
    internal sealed class DiagnosticsDrawer : ScrollViewer
    {
        private readonly Session session;
        private readonly StackPanel analysis = new StackPanel(), sync = Section(), syncRows = new StackPanel(), sensor = Section(), sensorRows = new StackPanel();
        private readonly TextBlock empty = Note(13), chartTitle = Heading(), advancedTitle = Heading(), opticsTitle = Heading(), syncTitle = Heading(), sensorTitle = Heading(), filesTitle = Heading();
        private readonly TextBlock visionNote = Note(11), readoutNote = Note(11), reportNote = Note(11), filesNote = Note(11);
        private readonly ChoiceRow<int> axes;
        private readonly ChoiceRow<double> spans;
        private readonly RateChart chart;
        private readonly SliderRow response, focal, distortion, readout;
        private readonly CheckBox vision;
        private readonly StackPanel opticsRows = new StackPanel(), filesRows = new StackPanel();
        private readonly Button reset, save, clear;
        private int axis = 1;
        private double span = 2;
        private long used;
        private bool cleaned, wasVisible, wasRunning;

        internal DiagnosticsDrawer(Session session)
        {
            this.session = session;
            Width = 371;
            Background = Ui.Brush("Panel");
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            Focusable = false;
            axes = new ChoiceRow<int>(new[] { 0, 1, 2 }, n => Tr.Text("axis." + n), n => { axis = n; Update(); });
            spans = new ChoiceRow<double>(new[] { 0.5, 2, 10, 0 }, s => s == 0 ? Tr.Text("chart.whole") : (s < 1 ? Format.Number(s) : Format.Number(s, 0)) + " s", s => { span = s; Update(); });
            chart = new RateChart(session);
            response = new SliderRow(0, 1, v => session.Change((ref StabilizationSettings s) => s.Responsiveness = v));
            vision = Ui.Toggle("Switch", on => { session.Active.VisionOnly = on; session.AnalyzeAgain(session.Active); });
            focal = new SliderRow(0.8, 1.25, v => session.Change((ref StabilizationSettings s) => s.FocalScale = v));
            distortion = new SliderRow(0, 2, v => session.Change((ref StabilizationSettings s) => s.DistortionScale = v));
            readout = new SliderRow(0, 2, v => session.Change((ref StabilizationSettings s) => s.ReadoutScale = v));
            reset = Ui.Button("Action", () => session.Change((ref StabilizationSettings s) => s.FocalScale = s.DistortionScale = s.ReadoutScale = 1));
            save = Ui.Button("Action", session.SaveReport);
            clear = Ui.Button("Action", () =>
            {
                Native.keel_work_purge();
                used = Native.keel_work_used();
                cleaned = true;
                Update();
            });
            save.Margin = new Thickness(0, 5, 0, 0);

            Add(sync, 7, syncTitle, syncRows);
            Add(sensor, 7, sensorTitle, sensorRows, save, reportNote);
            var parts = new[]
            {
                Ui.Column(10, chartTitle, axes, spans, chart), Section(12, advancedTitle, response, vision, visionNote),
                Section(12, opticsTitle, opticsRows, focal, distortion, readout, readoutNote, reset), sync, sensor
            };
            foreach (var part in parts) analysis.Children.Add(part);
            var files = Section(9, filesTitle, filesRows, clear, filesNote);
            var all = new StackPanel { Margin = new Thickness(18) };
            all.Children.Add(empty);
            all.Children.Add(analysis);
            all.Children.Add(files);
            Content = all;
        }

        private static TextBlock Heading() { return Ui.Text(13, false, true); }

        private static TextBlock Note(double size)
        {
            var text = Ui.Text(size, true);
            text.TextWrapping = TextWrapping.Wrap;
            return text;
        }

        private static StackPanel Section() { return new StackPanel { Margin = new Thickness(0, 22, 0, 0) }; }

        private static StackPanel Section(double spacing, params FrameworkElement[] items)
        {
            var panel = Section();
            Add(panel, spacing, items);
            return panel;
        }

        private static void Add(StackPanel panel, double spacing, params FrameworkElement[] items)
        {
            foreach (var item in items)
            {
                if (panel.Children.Count > 0) item.Margin = new Thickness(0, Math.Max(spacing, item.Margin.Top), 0, 0);
                panel.Children.Add(item);
            }
        }

        /// Wiersze „nazwa: wartość”; istniejące pola dostają nowy tekst zamiast budowania od nowa.
        private static void Rows(StackPanel panel, params string[] texts)
        {
            while (panel.Children.Count > texts.Length / 2) panel.Children.RemoveAt(panel.Children.Count - 1);
            for (int i = 0; i < texts.Length / 2; i++)
            {
                if (i == panel.Children.Count)
                {
                    var value = Ui.Text(12);
                    value.Margin = new Thickness(10, 0, 0, 0);
                    value.MaxWidth = 215;
                    value.TextAlignment = TextAlignment.Right;
                    value.TextWrapping = TextWrapping.Wrap;
                    value.VerticalAlignment = VerticalAlignment.Top;
                    var name = Ui.Text(12, true);
                    name.TextWrapping = TextWrapping.Wrap;
                    name.VerticalAlignment = VerticalAlignment.Top;
                    var row = Ui.Ends(name, value);
                    if (i > 0) row.Margin = new Thickness(0, 7, 0, 0);
                    panel.Children.Add(row);
                }
                var fields = ((Grid)panel.Children[i]).Children;
                ((TextBlock)fields[0]).Text = texts[i * 2];
                ((TextBlock)fields[1]).Text = texts[i * 2 + 1];
            }
        }

        internal void Update()
        {
            bool visible = session.ShowsDiagnostics, running = session.Exports.IsRunning;
            if (visible && (!wasVisible || running != wasRunning))
            {
                used = Native.keel_work_used();
                cleaned = false;
            }
            wasVisible = visible;
            wasRunning = running;
            if (!visible) return;

            var clip = session.Active;
            var a = session.Analysis;
            empty.Show(a == null);
            empty.Text = Tr.Text("chart.empty");
            analysis.Show(a != null);
            if (a != null) Describe(clip, a, session.Settings, running);
            filesTitle.Text = Tr.Text("files.title");
            Rows(filesRows, Tr.Text("files.used"), Format.Size(used));
            clear.Content = Tr.Text("files.clear");
            clear.IsEnabled = !running;
            filesNote.Text = Tr.Text(running ? "files.busy" : cleaned ? "files.cleared" : "files.text");
        }

        private void Describe(Clip clip, Analysis a, StabilizationSettings s, bool running)
        {
            chartTitle.Text = Tr.Text("chart.title");
            axes.Update(axis);
            spans.Update(span);
            chart.Update(clip.Rates, a.faults, axis, span);

            advancedTitle.Text = Tr.Text("advanced.title");
            response.Update(Tr.Text("advanced.response"), s.Responsiveness, Format.Percent(s.Responsiveness));
            vision.Content = Tr.Text("advanced.vision");
            vision.Set(clip.VisionOnly);
            vision.IsEnabled = !running && a.hasSensor;
            visionNote.Text = Tr.Text("advanced.vision.text");

            var profile = s.Profile ?? a.profile;
            var shown = clip.Report;
            opticsTitle.Text = Tr.Text("optics.title");
            Rows(opticsRows, Tr.Text("optics.profile"), Tr.Text("optics.profile.value", profile.ModelName, profile.OriginName),
                 Tr.Text("optics.angle"), Format.Number(shown?.fieldOfView ?? profile.fieldOfView, 0) + "°",
                 Tr.Text("optics.coefficients"), string.Join("  ", (shown?.distortion ?? profile.distortion).Select(k => Format.Number(k, 3))));
            focal.Update(Tr.Text("optics.focal"), s.FocalScale, Format.Number(shown?.focal ?? a.focal, 0) + " px");
            distortion.Update(Tr.Text("optics.distortion"), s.DistortionScale, Format.Percent(s.DistortionScale));
            readout.Show(a.readout > 0);
            readout.Update(Tr.Text("optics.readout"), s.ReadoutScale, Format.Number(a.readout * s.ReadoutScale * 1000, 2) + " ms");
            readoutNote.Show(a.readout <= 0);
            readoutNote.Text = Tr.Text("optics.noReadout");
            reset.Content = Tr.Text("optics.reset");

            sync.Show(a.usesSensor);
            syncTitle.Text = Tr.Text("sync.title");
            var rows = new List<string>
            {
                Tr.Text("sync.offset"), Format.Number(a.syncOffset * 1000, 2) + " ms",
                Tr.Text("sync.sigma"), a.syncReliable ? "± " + Format.Number(a.syncSigma * 1000, 2) + " ms" : Tr.Text("sync.typical"),
                Tr.Text("sync.drift"), Format.Number(a.syncDrift * 1e6) + " ppm"
            };
            foreach (var point in a.syncPoints)
            {
                rows.Add(Format.Time(point.time));
                rows.Add(Format.Number(point.offset * 1000, 2) + " ± " + Format.Number(point.sigma * 1000, 2) + " ms");
            }
            Rows(syncRows, rows.ToArray());

            sensorTitle.Text = Tr.Text("sensor.title");
            rows = new List<string> { Tr.Text("sensor.camera"), a.model.Length == 0 ? Tr.Text("sensor.noTelemetry") : a.model };
            if (a.hasSensor) rows.AddRange(new[] { Tr.Text("sensor.version"), Tr.Text("fact.gyro." + a.revision) });
            rows.AddRange(new[] { Tr.Text("sensor.source"), Tr.Text(a.usesSensor ? "sensor.source.both" : "sensor.source.image") });
            if (a.usesSensor)
                rows.AddRange(new[]
                {
                    Tr.Text("sensor.pulses"), Format.Number(a.pulsesPerMinute), Tr.Text("sensor.windows"), a.windowsRepaired.ToString(),
                    Tr.Text("sensor.removed"), Format.Number(a.removedRotation * 180 / Math.PI) + "°", Tr.Text("sensor.rate"), Format.Number(a.sampleRate, 0) + " Hz"
                });
            if (!string.IsNullOrEmpty(session.Computer.graphics)) rows.AddRange(new[] { Tr.Text("system.graphics"), session.Computer.graphics });
            Rows(sensorRows, rows.ToArray());
            save.Content = Tr.Text("report.save");
            reportNote.Text = Tr.Text("report.text");
        }
    }

    /// Wykres wokół bieżącej klatki. Każda kolumna pikseli pokazuje najmniejszą i największą próbkę, więc impuls 1 ms nie znika.
    internal sealed class RateChart : StackPanel
    {
        private readonly Plot plot;
        private readonly TextBlock rawName = Ui.Text(12, true), rawValue = Ui.Text(12), fixedName = Ui.Text(12, true), fixedValue = Ui.Text(12);

        internal RateChart(Session session)
        {
            plot = new Plot(session, () => { rawValue.Text = plot.Value(false); fixedValue.Text = plot.Value(true); });
            Children.Add(plot);
            var legend = Ui.Row(14, Ui.Row(6, Mark("RawSeries"), rawName, rawValue), Ui.Row(6, Mark("RepairedSeries"), fixedName, fixedValue));
            legend.Margin = new Thickness(0, 6, 0, 0);
            Children.Add(legend);
        }

        private static Border Mark(string brush)
        {
            return new Border { Width = 14, Height = 3, CornerRadius = new CornerRadius(1), Background = Ui.Brush(brush), VerticalAlignment = VerticalAlignment.Center };
        }

        internal void Update(RateSeries rates, List<List<int>> faults, int axis, double span)
        {
            rawName.Text = Tr.Text("chart.raw");
            fixedName.Text = Tr.Text("chart.repaired");
            plot.Update(rates, faults, axis, span);
        }

        private sealed class Plot : FrameworkElement
        {
            private readonly Session session;
            private readonly Action changed;
            private RateSeries rates;
            private List<List<int>> faults;
            private int axis;
            private double span;
            private double? pointer;

            internal Plot(Session session, Action changed)
            {
                this.session = session;
                this.changed = changed;
                Height = 150;
                ClipToBounds = true;
                session.Player.Moved += Redraw;
                MouseMove += (s, e) => { pointer = e.GetPosition(this).X; Redraw(); };
                MouseLeave += (s, e) => { pointer = null; Redraw(); };
                SizeChanged += (s, e) => Redraw();
            }

            internal void Update(RateSeries rates, List<List<int>> faults, int axis, double span)
            {
                this.rates = rates;
                this.faults = faults;
                this.axis = axis;
                this.span = span;
                Redraw();
            }

            private void Redraw()
            {
                if (!IsVisible && ActualWidth > 0 || rates == null) return;
                InvalidateVisual();
                changed();
            }

            private int Length { get { return Math.Max(span > 0 ? (int)(span * 1000) : rates.Raw[axis].Length, 1); } }
            private int First { get { return span > 0 ? rates.Position(session.Player.Frame) - Length / 2 : 0; } }

            /// Wartość pod kursorem, a bez kursora w bieżącej klatce.
            internal string Value(bool repaired)
            {
                if (rates == null) return "";
                var series = (repaired ? rates.Repaired : rates.Raw)[axis];
                int index = pointer.HasValue ? First + (int)(pointer.Value / Math.Max(ActualWidth, 1) * Length) : rates.Position(session.Player.Frame);
                return index >= 0 && index < series.Length ? Format.Number(series[index], 0) + " °/s" : "-";
            }

            private static void Envelope(float[] series, int first, int length, int columns, float[] low, float[] high)
            {
                for (int c = 0; c < columns; c++)
                {
                    int from = first + (int)((long)length * c / columns), to = Math.Max(first + (int)((long)length * (c + 1) / columns), from + 1) + 1;
                    low[c] = float.PositiveInfinity;
                    high[c] = float.NegativeInfinity;
                    for (int i = Math.Max(from, 0); i < Math.Min(to, series.Length); i++)
                    {
                        low[c] = Math.Min(low[c], series[i]);
                        high[c] = Math.Max(high[c], series[i]);
                    }
                }
            }

            protected override void OnRender(DrawingContext g)
            {
                double width = ActualWidth, height = ActualHeight;
                g.DrawRectangle(Ui.Brush("Window"), null, new Rect(0, 0, width, height));
                if (rates == null || width < 2) return;
                int columns = (int)width, first = First, length = Length;
                var series = new[] { rates.Raw[axis], rates.Repaired[axis] };
                var lows = new[] { new float[columns], new float[columns] };
                var highs = new[] { new float[columns], new float[columns] };
                double peak = 1;
                for (int n = 0; n < 2; n++)
                {
                    Envelope(series[n], first, length, columns, lows[n], highs[n]);
                    for (int c = 0; c < columns; c++) if (lows[n][c] <= highs[n][c]) peak = Math.Max(peak, Math.Max(Math.Abs(lows[n][c]), Math.Abs(highs[n][c])));
                }
                double scale = new double[] { 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000 }.FirstOrDefault(v => v >= peak * 1.05);
                if (scale == 0) scale = 20000;
                Func<double, double> y = v => height * (0.5 - 0.5 * v / scale);

                var windows = faults[axis];
                for (int i = 0; i + 1 < windows.Count; i += 2)
                {
                    double from = (double)(windows[i] - first) / length * width, to = (double)(windows[i + 1] - first) / length * width;
                    if (to >= 0 && from <= width) g.DrawRectangle(Ui.Brush("Control"), null, new Rect(from, 0, Math.Max(to - from, 1), height));
                }
                var thin = new Pen(Ui.Brush("Line"), 1);
                foreach (double level in new[] { -0.5, 0, 0.5 }) g.DrawLine(thin, new Point(0, y(level * scale)), new Point(width, y(level * scale)));
                for (int n = 0; n < 2; n++)
                {
                    var path = new StreamGeometry();
                    using (var pen = path.Open())
                    {
                        bool open = false;
                        for (int c = 0; c < columns; c++)
                        {
                            if (lows[n][c] > highs[n][c]) { open = false; continue; }
                            var top = new Point(c + 0.5, y(highs[n][c]));
                            if (open) pen.LineTo(top, true, false); else pen.BeginFigure(top, false, false);
                            pen.LineTo(new Point(c + 0.5, y(lows[n][c])), true, false);
                            open = true;
                        }
                    }
                    path.Freeze();
                    g.DrawGeometry(null, new Pen(Ui.Brush(n == 0 ? "RawSeries" : "RepairedSeries"), n == 0 ? 1.5 : 2) { LineJoin = PenLineJoin.Round }, path);
                }
                foreach (double level in new[] { -0.5, 0.5 })
                {
                    var text = new FormattedText(Format.Number(level * scale, 0) + " °/s", CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                                                 new Typeface("Segoe UI"), 10, Ui.Brush("Secondary"), VisualTreeHelper.GetDpi(this).PixelsPerDip);
                    g.DrawText(text, new Point(4, y(level * scale) - text.Height - 1));
                }
                double marker = pointer ?? (double)(rates.Position(session.Player.Frame) - first) / length * width;
                g.DrawLine(new Pen(Ui.Brush("Secondary"), 1), new Point(marker, 0), new Point(marker, height));
            }
        }
    }

    /// Raport tekstowy do zgłoszeń. Nie zawiera nazwy pliku, ścieżek, położenia ani pełnych numerów seryjnych.
    internal static class DiagnosticReport
    {
        internal static string Text(Clip clip, SystemInfo computer)
        {
            var a = clip.Analysis;
            Func<double, int, string> number = Format.Number;
            string gyro = Tr.Text("fact.gyro." + a.revision);
            var lines = new List<string>
            {
                "Keel " + AppInfo.Version + ", Windows " + Environment.OSVersion.Version.Major + "." + Environment.OSVersion.Version.Build,
                Tr.Text("system.graphics") + ": " + (string.IsNullOrEmpty(computer.graphics) ? "-" : computer.graphics),
                "",
                Tr.Text("report.camera", a.model, a.firmware),
                Tr.Text("report.serials", Masked(a.moduleSerial), Masked(a.unitSerial)),
                Tr.Text("report.profile", a.profile.ModelName, a.profile.ModeText, number(a.profile.fieldOfView, 0) + "°", a.profile.OriginName),
                Tr.Text("report.source", Tr.Text(a.usesSensor ? "sensor.source.both" : "sensor.source.image")),
                Tr.Text("report.image", a.width.ToString(), a.height.ToString(), Tr.Text("unit.fps", number(a.frameRate, 2)), a.frames.ToString()),
                Tr.Text("report.optics", number(a.readout * 1000, 2), number(a.focal, 1)),
                "",
                Tr.Text(a.faulty ? "report.gyro.faulty" : "report.gyro.healthy", gyro, number(a.pulsesPerMinute, 1)),
                Tr.Text("report.samples", number(a.sampleRate, 1), a.gaps.ToString(), number(a.longestGap * 1000, 0)),
                Tr.Text("report.windows", a.windowsRepaired.ToString(), a.windowsKept.ToString(), a.framesFromImage.ToString()),
                Tr.Text("report.removed", number(a.removedRotation * 180 / Math.PI, 1) + "°"),
                "",
                a.syncReliable ? Tr.Text("report.sync", number(a.syncOffset * 1000, 2), number(a.syncSigma * 1000, 2)) : Tr.Text("report.sync.typical", number(a.syncOffset * 1000, 2)),
                Tr.Text("report.drift", number(a.syncDrift * 1e6, 1))
            };
            lines.AddRange(a.syncPoints.Select(p => "  " + Tr.Text("report.point", number(p.time, 1), number(p.offset * 1000, 2), number(p.sigma * 1000, 2))));
            if (clip.Report != null)
            {
                lines.Add("");
                lines.Add(Tr.Text("report.crop", Format.Percent(clip.Report.meanCrop, 1), Format.Percent(clip.Report.maxCrop, 1), clip.Report.limitedFrames.ToString()));
            }
            return string.Join(Environment.NewLine, lines) + Environment.NewLine;
        }

        /// Zostają znaki modelu i daty produkcji, bo z nich wynika wersja żyroskopu.
        private static string Masked(string serial)
        {
            if (string.IsNullOrEmpty(serial)) return Tr.Text("report.none");
            return serial.Substring(0, Math.Min(serial.Length, 6)) + new string('*', Math.Max(serial.Length - 6, 0));
        }
    }
}
