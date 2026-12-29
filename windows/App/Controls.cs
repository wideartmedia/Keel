// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Keel
{
    /// Skróty do budowania widoków.
    internal static class Ui
    {
        internal static Brush Brush(string name) { return (Brush)Application.Current.FindResource(name); }
        private static Style Style(string name) { return (Style)Application.Current.FindResource(name); }

        internal static TextBlock Text(double size = 13, bool secondary = false, bool bold = false)
        {
            var text = new TextBlock { FontSize = size, VerticalAlignment = VerticalAlignment.Center, Foreground = Brush(secondary ? "Secondary" : "Text") };
            if (bold) text.FontWeight = FontWeights.SemiBold;
            return text;
        }

        internal static Button Button(string style, Action action)
        {
            var button = new Button { Style = Style(style), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };
            button.Click += (s, e) => action();
            return button;
        }

        /// Przełącznik (`Switch`) albo pole wyboru (`Check`).
        internal static CheckBox Toggle(string style, Action<bool> changed)
        {
            var box = new CheckBox { Style = Style(style), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };
            KeyboardNavigation.SetAcceptsReturn(box, true);
            // Zdarzenia Checked, a nie Click, bo czytnik ekranu zmienia stan bez kliknięcia.
            RoutedEventHandler handler = (s, e) => { if (box.Tag == null) changed(box.IsChecked == true); };
            box.Checked += handler;
            box.Unchecked += handler;
            return box;
        }

        internal static RadioButton Option(Action chosen)
        {
            var button = new RadioButton { Style = Style("Option") };
            button.Checked += (s, e) => { if (button.Tag == null) chosen(); };
            return button;
        }

        /// Pokazuje stan bez wywołania działania przypisanego do kontrolki.
        internal static void Set(this ToggleButton button, bool on)
        {
            button.Tag = "update";
            button.IsChecked = on;
            button.Tag = null;
        }

        internal static StackPanel Stack(Orientation orientation, double spacing, params UIElement[] items)
        {
            var panel = new StackPanel { Orientation = orientation };
            foreach (var item in items)
            {
                var element = (FrameworkElement)item;
                if (panel.Children.Count > 0)
                    element.Margin = orientation == Orientation.Vertical ? new Thickness(0, spacing, 0, 0) : new Thickness(spacing, 0, 0, 0);
                panel.Children.Add(element);
            }
            return panel;
        }

        internal static StackPanel Row(double spacing, params UIElement[] items) { return Stack(Orientation.Horizontal, spacing, items); }
        internal static StackPanel Column(double spacing, params UIElement[] items) { return Stack(Orientation.Vertical, spacing, items); }

        /// Element po lewej i element po prawej w jednym wierszu.
        internal static Grid Ends(FrameworkElement left, FrameworkElement right)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(right, 1);
            grid.Children.Add(left);
            grid.Children.Add(right);
            return grid;
        }

        internal static Border Line(bool vertical)
        {
            return vertical ? new Border { Width = 1, Background = Brush("Line") } : new Border { Height = 1, Background = Brush("Line") };
        }

        internal static Path Icon(string data, double width, double height, bool filled)
        {
            var path = new Path { Data = Geometry.Parse(data), Width = width, Height = height, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
            if (filled) path.Fill = Brush("Text"); else { path.Stroke = Brush("Text"); path.StrokeThickness = 1.3; }
            return path;
        }

        internal static void Show(this UIElement element, bool visible) { element.Visibility = visible ? Visibility.Visible : Visibility.Collapsed; }

        /// Podpowiedź i nazwa dla czytnika ekranu.
        internal static void Describe(this FrameworkElement element, string name, bool tip = true)
        {
            // W nazwie przycisku z tekstem WPF usuwa pojedynczy znak podkreślenia jako skrót klawiszowy.
            var button = element as System.Windows.Controls.Primitives.ButtonBase;
            AutomationProperties.SetName(element, button != null && button.Content is string ? name.Replace("_", "__") : name);
            if (tip) element.ToolTip = name;
        }
    }

    /// Znak programu: otwarty kadr, linia horyzontu i stępka pod nią. Ta sama geometria co w docs/assets/logo-mark.svg.
    internal sealed class KeelMark : FrameworkElement
    {
        protected override void OnRender(DrawingContext g)
        {
            var brush = Ui.Brush("Text");
            g.PushTransform(new ScaleTransform(ActualWidth / 64, ActualHeight / 64));
            g.DrawGeometry(null, new Pen(brush, 7), Geometry.Parse("M8,27 L8,8 L56,8 L56,27"));
            g.DrawRectangle(brush, null, new Rect(4.5, 34, 55, 7));
            g.DrawGeometry(brush, null, Geometry.Parse("M20,47 L44,47 L37,60 L27,60 Z"));
            g.Pop();
        }
    }

    /// Rząd wykluczających się opcji.
    internal sealed class ChoiceRow<T> : Border
    {
        private readonly List<KeyValuePair<T, RadioButton>> options = new List<KeyValuePair<T, RadioButton>>();
        private readonly Func<T, string> title;

        internal ChoiceRow(IEnumerable<T> values, Func<T, string> title, Action<T> chosen)
        {
            this.title = title;
            Background = Ui.Brush("Control");
            CornerRadius = new CornerRadius(7);
            Padding = new Thickness(2);
            HorizontalAlignment = HorizontalAlignment.Left;
            VerticalAlignment = VerticalAlignment.Center;
            var row = new StackPanel { Orientation = Orientation.Horizontal };
            foreach (T value in values)
            {
                T item = value;
                var button = Ui.Option(() => chosen(item));
                if (row.Children.Count > 0) button.Margin = new Thickness(2, 0, 0, 0);
                options.Add(new KeyValuePair<T, RadioButton>(value, button));
                row.Children.Add(button);
            }
            Child = row;
        }

        internal void Update(T selected)
        {
            foreach (var option in options)
            {
                option.Value.Content = title(option.Key);
                option.Value.Set(EqualityComparer<T>.Default.Equals(option.Key, selected));
            }
        }
    }

    /// Suwak bez barwy akcentu systemu.
    public sealed class LevelSlider : RangeBase
    {
        private Tuple<double, double> highlight;
        /// Wywoływane tylko przy zmianie przez użytkownika.
        internal event Action<double> Moved;

        internal LevelSlider()
        {
            Height = 16;
            Minimum = 0;
            Maximum = 1;
            FocusVisualStyle = (Style)Application.Current.FindResource("Focus");
            IsEnabledChanged += (s, e) => InvalidateVisual();
        }

        /// Wyróżniony fragment toru, np. zakres In/Out.
        internal void Highlight(double from, double to) { highlight = Tuple.Create(from, to); InvalidateVisual(); }
        internal void ClearHighlight() { if (highlight != null) { highlight = null; InvalidateVisual(); } }

        protected override void OnValueChanged(double before, double after) { base.OnValueChanged(before, after); InvalidateVisual(); }
        protected override void OnMaximumChanged(double before, double after) { base.OnMaximumChanged(before, after); InvalidateVisual(); }
        protected override AutomationPeer OnCreateAutomationPeer() { return new Peer(this); }

        private double Span { get { return Math.Max(ActualWidth - 14, 1); } }

        protected override void OnRender(DrawingContext g)
        {
            double middle = ActualHeight / 2, range = Math.Max(Maximum - Minimum, 1e-9), position = (Value - Minimum) / range;
            g.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, ActualWidth, ActualHeight));
            g.PushOpacity(IsEnabled ? 1 : 0.4);
            g.DrawRoundedRectangle(Ui.Brush("Control"), null, new Rect(0, middle - 2, ActualWidth, 4), 2, 2);
            g.DrawRoundedRectangle(Ui.Brush("Secondary"), null, new Rect(0, middle - 2, 7 + Span * position, 4), 2, 2);
            if (highlight != null)
            {
                double from = 7 + (highlight.Item1 - Minimum) / range * Span, width = Math.Max((highlight.Item2 - highlight.Item1) / range * Span, 2);
                g.DrawRoundedRectangle(Ui.Brush("Text"), null, new Rect(from, middle - 4, width, 8), 2, 2);
            }
            g.DrawEllipse(Ui.Brush("Selected"), null, new Point(7 + Span * position, middle), 7, 7);
            g.Pop();
        }

        private void Move(double value)
        {
            value = Math.Min(Math.Max(value, Minimum), Maximum);
            if (value == Value) return;
            Value = value;
            Moved?.Invoke(value);
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            if (CaptureMouse()) Move(Minimum + (e.GetPosition(this).X - 7) / Span * (Maximum - Minimum));
            e.Handled = true;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (IsMouseCaptured) Move(Minimum + (e.GetPosition(this).X - 7) / Span * (Maximum - Minimum));
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) { ReleaseMouseCapture(); }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            double step = (Maximum - Minimum) / 100;
            switch (e.Key)
            {
                case Key.Left: case Key.Down: Move(Value - step); break;
                case Key.Right: case Key.Up: Move(Value + step); break;
                case Key.PageDown: Move(Value - step * 10); break;
                case Key.PageUp: Move(Value + step * 10); break;
                case Key.Home: Move(Minimum); break;
                case Key.End: Move(Maximum); break;
                default: base.OnKeyDown(e); return;
            }
            e.Handled = true;
        }

        private sealed class Peer : RangeBaseAutomationPeer, System.Windows.Automation.Provider.IRangeValueProvider
        {
            private readonly LevelSlider slider;
            internal Peer(LevelSlider slider) : base(slider) { this.slider = slider; }
            protected override AutomationControlType GetAutomationControlTypeCore() { return AutomationControlType.Slider; }
            protected override string GetClassNameCore() { return "Slider"; }
            void System.Windows.Automation.Provider.IRangeValueProvider.SetValue(double value) { slider.Move(value); }
        }
    }

    /// Podpis, wartość i suwak pod nimi.
    internal sealed class SliderRow : StackPanel
    {
        private readonly TextBlock name = Ui.Text(12, true), value = Ui.Text(12);
        private readonly LevelSlider slider = new LevelSlider { Margin = new Thickness(0, 5, 0, 0) };

        internal SliderRow(double from, double to, Action<double> moved)
        {
            slider.Maximum = to;
            slider.Minimum = from;
            slider.Moved += moved;
            Children.Add(Ui.Ends(name, value));
            Children.Add(slider);
        }

        internal void Update(string title, double level, string display)
        {
            name.Text = title;
            value.Text = display;
            slider.Value = level;
            slider.Describe(title, false);
            AutomationProperties.SetHelpText(slider, display);
        }
    }

    internal sealed class ProgressLine : FrameworkElement
    {
        private double fraction;
        internal ProgressLine() { Height = 4; VerticalAlignment = VerticalAlignment.Center; }

        internal double Fraction
        {
            set
            {
                if (value == fraction) return;
                fraction = value;
                this.Describe(Tr.Text("progress") + " " + Format.Percent(value), false);
                InvalidateVisual();
            }
        }

        protected override void OnRender(DrawingContext g)
        {
            g.DrawRoundedRectangle(Ui.Brush("Line"), null, new Rect(0, 0, ActualWidth, 4), 2, 2);
            g.DrawRoundedRectangle(Ui.Brush("Selected"), null, new Rect(0, 0, Math.Max(ActualWidth * Math.Min(Math.Max(fraction, 0), 1), 4), 4), 2, 2);
        }
    }
}
