// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;

namespace Keel
{
    /// Obiekt silnika. SafeHandle nie pozwala go zwolnić w trakcie trwającego wywołania.
    public sealed class EngineHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        private EngineHandle() : base(true) { }
        protected override bool ReleaseHandle() { Native.keel_release(handle); return true; }
    }

    internal static class Native
    {
        private const string Library = "KeelEngine.dll";
        private const CallingConvention C = CallingConvention.Cdecl;
        private const UnmanagedType Utf8 = UnmanagedType.LPUTF8Str;

        [UnmanagedFunctionPointer(C)] internal delegate void Progress(int step, double fraction);

        [DllImport(Library, CallingConvention = C)] internal static extern void keel_start([MarshalAs(Utf8)] string temporary);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_free(IntPtr text);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_release(IntPtr handle);
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_system();
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_catalog();
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_work_purge();
        [DllImport(Library, CallingConvention = C)] internal static extern long keel_work_used();

        [DllImport(Library, CallingConvention = C)] internal static extern EngineHandle keel_clip([MarshalAs(Utf8)] string path);
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_clip_header(EngineHandle clip);
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_clip_thumbnail(EngineHandle clip, int width, int height, [Out] byte[] output);
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_clip_analyze(EngineHandle clip, [MarshalAs(Utf8)] string options, Progress progress);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_clip_cancel(EngineHandle clip);
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_clip_plan(EngineHandle clip, [MarshalAs(Utf8)] string settings, int around, int revision);
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_clip_rates(EngineHandle clip, int axis, int repaired, [Out] float[] output, int count);
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_clip_positions(EngineHandle clip, [Out] int[] output, int count);

        [DllImport(Library, CallingConvention = C)] internal static extern EngineHandle keel_player();
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_stop(EngineHandle player);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_open(EngineHandle player, EngineHandle clip);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_close(EngineHandle player);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_play(EngineHandle player);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_pause(EngineHandle player);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_seek(EngineHandle player, int frame);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_loop(EngineHandle player, int from, int to);
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_player_status(EngineHandle player, out int flags);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_player_layout(EngineHandle clip, [In] double[] view, double width, double height, [Out] double[] output);
        [DllImport(Library, CallingConvention = C)] internal static extern int keel_player_render(EngineHandle player, EngineHandle clip, [In] double[] view, int force, int width, int height, int stride, IntPtr output);

        [DllImport(Library, CallingConvention = C)] internal static extern EngineHandle keel_export_control();
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_export_pause(EngineHandle control, int paused);
        [DllImport(Library, CallingConvention = C)] internal static extern void keel_export_cancel(EngineHandle control);
        [DllImport(Library, CallingConvention = C)] internal static extern long keel_export_size(EngineHandle clip, [MarshalAs(Utf8)] string options);
        [DllImport(Library, CallingConvention = C)] internal static extern IntPtr keel_export(EngineHandle clip, [MarshalAs(Utf8)] string settings, [MarshalAs(Utf8)] string options, [MarshalAs(Utf8)] string destination, EngineHandle control, Progress progress);

        /// Bez niego Windows uśpiłby komputer w trakcie długiej pracy.
        [DllImport("kernel32.dll")] internal static extern uint SetThreadExecutionState(uint flags);
        [DllImport("dwmapi.dll")] internal static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);
    }

    // Nazwy pól odpowiadają kluczom JSON z silnika.

    public sealed class Problem
    {
        public string key { get; set; }
        public List<string> values { get; set; }
        public string reason { get; set; }
    }

    public sealed class Answer<T>
    {
        public T value { get; set; }
        public Problem error { get; set; }
    }

    public sealed class LensProfile
    {
        public string model { get; set; }
        public string mode { get; set; }
        public string origin { get; set; }
        public int width { get; set; }
        public int height { get; set; }
        public double fieldOfView { get; set; }
        public double focal { get; set; }
        public double readout { get; set; }
        public List<double> distortion { get; set; }

        public string ModelName { get { return model == "Unknown model" ? Tr.Text("camera.unknown") : model; } }
        public string OriginName { get { return Tr.Text("origin." + origin); } }
        public string ModeText { get { return Format.Localized(mode); } }
        internal object Key { get { return new Dictionary<string, object> { { "model", model }, { "width", width }, { "height", height } }; } }
    }

    public sealed class Header
    {
        public string status { get; set; }
        public string model { get; set; }
        public string mode { get; set; }
        public string gyro { get; set; }
        public double frameRate { get; set; }
    }

    public sealed class SyncPoint
    {
        public double time { get; set; }
        public double offset { get; set; }
        public double sigma { get; set; }
    }

    public sealed class Analysis
    {
        public LensProfile profile { get; set; }
        public string camera { get; set; }
        public string model { get; set; }
        public string firmware { get; set; }
        public string moduleSerial { get; set; }
        public string unitSerial { get; set; }
        public string mode { get; set; }
        public int width { get; set; }
        public int height { get; set; }
        public int frames { get; set; }
        public int samples { get; set; }
        public double frameRate { get; set; }
        public double duration { get; set; }
        public double focal { get; set; }
        public double readout { get; set; }
        public bool hasSensor { get; set; }
        public bool usesSensor { get; set; }
        public bool faulty { get; set; }
        public bool syncReliable { get; set; }
        public string revision { get; set; }
        public double pulsesPerMinute { get; set; }
        public double sampleRate { get; set; }
        public double longestGap { get; set; }
        public double removedRotation { get; set; }
        public int gaps { get; set; }
        public int windowsRepaired { get; set; }
        public int windowsKept { get; set; }
        public int framesFromImage { get; set; }
        public double syncOffset { get; set; }
        public double syncSigma { get; set; }
        public double syncDrift { get; set; }
        public List<SyncPoint> syncPoints { get; set; }
        public List<List<int>> faults { get; set; }
    }

    public sealed class PlanReport
    {
        public double meanCrop { get; set; }
        public double maxCrop { get; set; }
        public int limitedFrames { get; set; }
        public double fieldOfView { get; set; }
        public double focal { get; set; }
        public List<double> distortion { get; set; }
    }

    public sealed class ExportResult { public bool depthReduced { get; set; } }

    public sealed class SystemInfo
    {
        public string graphics { get; set; }
        public bool hevcDecoder { get; set; }
        public bool hevcEncoder { get; set; }
    }

    public sealed class EngineException : Exception
    {
        public readonly Problem Problem;
        public EngineException(Problem problem) : base(problem.key) { Problem = problem; }
    }

    internal static class Json
    {
        private static JavaScriptSerializer Serializer { get { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; } }
        internal static string Write(object value) { return Serializer.Serialize(value); }
        internal static T Read<T>(string text) { return Serializer.Deserialize<T>(text); }

        /// Tekst z pamięci silnika, zwalniany od razu po skopiowaniu.
        internal static T Take<T>(IntPtr text)
        {
            if (text == IntPtr.Zero) return default(T);
            try
            {
                int length = 0;
                while (Marshal.ReadByte(text, length) != 0) length++;
                var bytes = new byte[length];
                Marshal.Copy(text, bytes, 0, length);
                return Read<T>(Encoding.UTF8.GetString(bytes));
            }
            finally { Native.keel_free(text); }
        }

        internal static T Result<T>(IntPtr text)
        {
            var answer = Take<Answer<T>>(text);
            if (answer == null) throw new EngineException(new Problem { key = "error.renderFailed" });
            if (answer.error != null) throw new EngineException(answer.error);
            return answer.value;
        }
    }

    /// Ustawienia jednego klipu; struktura, więc przypisanie robi kopię.
    public struct StabilizationSettings : IEquatable<StabilizationSettings>
    {
        public double Intensity, Responsiveness, HorizonLock, LensStrength, FocalScale, DistortionScale, ReadoutScale;
        public double? MaxCrop;
        public bool LensEnabled;
        public LensProfile Profile;

        public static StabilizationSettings Default
        {
            get
            {
                return new StabilizationSettings
                {
                    Intensity = 0.5, Responsiveness = 0.5, LensEnabled = true, LensStrength = 1, FocalScale = 1, DistortionScale = 1, ReadoutScale = 1
                };
            }
        }

        public bool Equals(StabilizationSettings o)
        {
            return Intensity == o.Intensity && Responsiveness == o.Responsiveness && HorizonLock == o.HorizonLock && LensStrength == o.LensStrength
                && FocalScale == o.FocalScale && DistortionScale == o.DistortionScale && ReadoutScale == o.ReadoutScale && MaxCrop == o.MaxCrop
                && LensEnabled == o.LensEnabled && ReferenceEquals(Profile, o.Profile);
        }

        public override bool Equals(object other) { return other is StabilizationSettings && Equals((StabilizationSettings)other); }
        public override int GetHashCode() { return Intensity.GetHashCode() ^ LensStrength.GetHashCode() ^ HorizonLock.GetHashCode(); }

        internal string ToJson()
        {
            var values = new Dictionary<string, object>
            {
                { "intensity", Intensity }, { "responsiveness", Responsiveness }, { "horizonLock", HorizonLock }, { "lensEnabled", LensEnabled },
                { "lensStrength", LensStrength }, { "focalScale", FocalScale }, { "distortionScale", DistortionScale }, { "readoutScale", ReadoutScale }
            };
            if (MaxCrop.HasValue) values["maxCrop"] = MaxCrop.Value;
            if (Profile != null) values["profile"] = Profile.Key;
            return Json.Write(values);
        }
    }
}
