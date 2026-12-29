// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Keel
{
    /// Obraz podglądu. Osobny wątek rysuje w silniku, a okno tylko pokazuje gotowe piksele.
    internal sealed class PreviewSurface : FrameworkElement
    {
        private struct Request
        {
            internal EngineHandle Player, Clip;
            internal double[] View;
            internal int Width, Height, Version;
        }

        private readonly object gate = new object();
        private Request wanted;
        private bool stale, showing, stopped;
        private WriteableBitmap image;
        private readonly Action failed;

        internal PreviewSurface(Action failed)
        {
            this.failed = failed;
            RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.NearestNeighbor);
            new Thread(Draw) { IsBackground = true, Name = "Preview" }.Start();
        }

        internal double Scale { get { return VisualTreeHelper.GetDpi(this).DpiScaleX; } }
        internal int PixelWidth { get { return (int)Math.Round(ActualWidth * Scale); } }
        internal int PixelHeight { get { return (int)Math.Round(ActualHeight * Scale); } }

        /// Parametry w kolejności, której oczekuje silnik: tryb, linia podziału, powiększenie, środek, piksele na punkt.
        internal double[] View(Session session)
        {
            bool magnified = session.IsMagnified && session.CanMagnify;
            return new[] { session.PreviewMode, session.Divider, magnified ? 1 : 0, session.Focus.X, session.Focus.Y, Scale };
        }

        /// Zmiana czegokolwiek w widoku wymaga narysowania tej samej klatki jeszcze raz.
        internal void Update(Session session)
        {
            var clip = session.Active;
            bool ready = clip != null && clip.HasPlan && session.Player.Handle != null && ActualWidth >= 1 && ActualHeight >= 1;
            var next = ready ? new Request { Player = session.Player.Handle, Clip = clip.Handle, View = View(session), Width = PixelWidth, Height = PixelHeight, Version = clip.PlanVersion }
                : new Request();
            lock (gate)
            {
                stale |= !Same(next, wanted);
                if (next.Clip != wanted.Clip) { image = null; InvalidateVisual(); }
                wanted = next;
                Monitor.PulseAll(gate);
            }
        }

        private static bool Same(Request a, Request b)
        {
            if (a.Player != b.Player || a.Clip != b.Clip || a.Width != b.Width || a.Height != b.Height || a.Version != b.Version || (a.View == null) != (b.View == null)) return false;
            for (int i = 0; a.View != null && i < a.View.Length; i++) if (a.View[i] != b.View[i]) return false;
            return true;
        }

        internal void Stop() { lock (gate) { stopped = true; Monitor.PulseAll(gate); } }

        private void Draw()
        {
            IntPtr pixels = IntPtr.Zero;
            int capacity = 0;
            while (true)
            {
                Request request;
                bool force;
                lock (gate)
                {
                    while (!stopped && (wanted.Clip == null || showing)) Monitor.Wait(gate);
                    if (stopped) break;
                    request = wanted;
                    force = stale;
                    stale = false;
                }
                int stride = request.Width * 4, size = stride * request.Height, result, flags = 0;
                if (size > capacity)
                {
                    Marshal.FreeHGlobal(pixels);
                    pixels = Marshal.AllocHGlobal(size);
                    capacity = size;
                }
                try
                {
                    result = Native.keel_player_render(request.Player, request.Clip, request.View, force ? 1 : 0, request.Width, request.Height, stride, pixels);
                    Native.keel_player_status(request.Player, out flags);
                }
                catch (ObjectDisposedException) { result = 0; }
                if (result == 1)
                {
                    lock (gate) showing = true;
                    IntPtr source = pixels;
                    Dispatcher.BeginInvoke(DispatcherPriority.Render, new Action(() => Present(request, source, size, stride)));
                }
                else
                {
                    if (result < 0) Dispatcher.BeginInvoke(failed);
                    // Nic nowego: przerwa, którą skraca każda zmiana widoku.
                    lock (gate) if (!stopped && !stale) Monitor.Wait(gate, result < 0 ? 500 : (flags & 1) != 0 ? 4 : 30);
                }
            }
            Marshal.FreeHGlobal(pixels);
        }

        private void Present(Request request, IntPtr pixels, int size, int stride)
        {
            // Po zamknięciu wątek rysujący mógł już zwolnić pamięć.
            lock (gate)
            {
                if (!stopped && request.Clip == wanted.Clip)
                {
                    if (image == null || image.PixelWidth != request.Width || image.PixelHeight != request.Height)
                    {
                        image = new WriteableBitmap(request.Width, request.Height, 96, 96, PixelFormats.Bgr32, null);
                        InvalidateVisual();
                    }
                    image.WritePixels(new Int32Rect(0, 0, request.Width, request.Height), pixels, size, stride);
                }
                showing = false;
                Monitor.PulseAll(gate);
            }
        }

        protected override void OnRender(DrawingContext g)
        {
            g.DrawRectangle(Ui.Brush("Preview"), null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (image != null) g.DrawImage(image, new Rect(0, 0, image.PixelWidth / Scale, image.PixelHeight / Scale));
        }
    }
}
