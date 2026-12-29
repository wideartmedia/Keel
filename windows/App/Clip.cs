// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Keel
{
    public enum ClipState { Waiting, Analyzing, Ready, Failed }

    /// Prędkości obrotu [°/s] przed naprawą i po niej, na wspólnej siatce 1 ms.
    public sealed class RateSeries
    {
        public readonly float[][] Raw = new float[3][], Repaired = new float[3][];
        /// Numer próbki dla środka każdej klatki.
        public readonly int[] Positions;

        internal RateSeries(EngineHandle clip, Analysis analysis)
        {
            for (int axis = 0; axis < 3; axis++)
            {
                Raw[axis] = Read(clip, axis, 0, analysis.samples);
                Repaired[axis] = Read(clip, axis, 1, analysis.samples);
            }
            var positions = new int[analysis.frames];
            Array.Resize(ref positions, Native.keel_clip_positions(clip, positions, positions.Length));
            Positions = positions;
        }

        private static float[] Read(EngineHandle clip, int axis, int repaired, int count)
        {
            var values = new float[count];
            Array.Resize(ref values, Native.keel_clip_rates(clip, axis, repaired, values, count));
            return values;
        }

        internal int Position(int frame) { return frame >= 0 && frame < Positions.Length ? Positions[frame] : 0; }
    }

    /// Jedno nagranie w kolejce razem z własnymi ustawieniami.
    public sealed class Clip
    {
        public readonly string Path;
        internal readonly EngineHandle Handle;
        public ClipState State = ClipState.Waiting;
        internal int Step;
        internal double Fraction;
        public Message Failure;
        public Analysis Analysis;
        internal RateSeries Rates;

        internal StabilizationSettings Settings = StabilizationSettings.Default;
        /// Rośnie z każdą zmianą ustawień; silnik odrzuca plany starsze od bieżącego.
        internal int Revision;
        /// Zmiana numeru oznacza nowy plan w silniku, czyli podgląd do narysowania od nowa.
        internal int PlanVersion;
        internal bool HasPlan;
        internal PlanReport Report;
        /// Ustawienia, dla których gotowy jest plan całego klipu.
        internal StabilizationSettings? Planned;

        /// Stabilizacja z samego obrazu, z pominięciem żyroskopu.
        internal bool VisionOnly;
        /// Zaznaczenie do eksportu wielu plików.
        internal bool IsChosen = true;
        /// Zakres klatek od In do Out; koniec nie należy do zakresu.
        internal Tuple<int, int> Marks;

        internal BitmapSource Thumbnail;
        private Header header;

        internal Clip(string path, Action changed)
        {
            Path = path;
            Handle = Native.keel_clip(path);
            Look(changed);
        }

        internal string Name { get { return System.IO.Path.GetFileName(Path); } }

        /// Rozpoznany profil: model, tryb, klatkaż i wersja żyroskopu.
        internal string Summary
        {
            get
            {
                if (Analysis != null) return Describe(Analysis.camera, Analysis.mode, Analysis.frameRate, !Analysis.hasSensor ? "none" : !Analysis.usesSensor ? "unused" : Analysis.revision);
                if (header == null) return Tr.Text("header.reading");
                return header.status == "described" ? Describe(header.model, header.mode, header.frameRate, header.gyro) : Tr.Text("header." + header.status);
            }
        }

        private static string Describe(string model, string mode, double rate, string gyro)
        {
            string name = model == "Unknown model" ? Tr.Text("camera.unknown") : model;
            return string.Join(" • ", name, Format.Localized(mode), Format.Rate(rate), Tr.Text("gyro." + gyro));
        }

        /// Miniatura i nagłówek pojawiają się od razu, zanim klip doczeka się analizy.
        private async void Look(Action changed)
        {
            const int width = 204, height = 153;
            try
            {
                header = await Task.Run(() => Json.Take<Header>(Native.keel_clip_header(Handle)));
                changed();
                var pixels = new byte[width * height * 4];
                if (await Task.Run(() => Native.keel_clip_thumbnail(Handle, width, height, pixels)) != 0) return;
                var image = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr32, null, pixels, width * 4);
                image.Freeze();
                Thumbnail = image;
                changed();
            }
            catch (ObjectDisposedException)
            {
                // Klip usunięto z kolejki, zanim powstała miniatura.
            }
        }
    }
}
