// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace Keel
{
    internal enum JobState { Waiting, Running, Finished, Failed, Cancelled }

    internal sealed class ExportOptions
    {
        internal string Preset = "original";
        internal Tuple<int, int> Frames;
        internal string[] Labels;

        internal string ToJson()
        {
            var values = new Dictionary<string, object> { { "preset", Preset } };
            if (Frames != null) { values["from"] = Frames.Item1; values["to"] = Frames.Item2; }
            if (Labels != null) values["labels"] = Labels;
            return Json.Write(values);
        }
    }

    internal sealed class ExportJob
    {
        internal Clip Clip;
        internal StabilizationSettings Settings;
        internal ExportOptions Options;
        internal string Folder, Result;
        internal JobState State;
        internal double Progress;
        internal Message Failure;
        internal bool DepthReduced;

        /// Praca do wykonania w klatkach.
        internal double Weight { get { return Options.Frames != null ? Options.Frames.Item2 - Options.Frames.Item1 : Clip.Analysis?.frames ?? 1; } }
        internal double Fraction { get { return State == JobState.Waiting ? 0 : State == JobState.Running ? Progress : 1; } }
    }

    /// Kolejka eksportu wielu plików z jednym czasem pozostałym dla całości.
    internal sealed class ExportQueue
    {
        private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
        private readonly Action changed;
        /// Czas pracy bez przerw.
        private readonly Stopwatch worked = new Stopwatch();
        private EngineHandle control;
        private Task task = Task.CompletedTask;
        private bool cancelled;

        internal List<ExportJob> Jobs = new List<ExportJob>();
        internal bool IsRunning { get; private set; }
        internal bool IsPaused { get; private set; }

        internal ExportQueue(Action changed) { this.changed = changed; }

        internal double Fraction
        {
            get
            {
                double total = Jobs.Sum(j => j.Weight);
                return total > 0 ? Jobs.Sum(j => j.Weight * j.Fraction) / total : 0;
            }
        }

        /// Szacowany czas do końca całej kolejki [s].
        internal double? Remaining
        {
            get
            {
                double elapsed = worked.Elapsed.TotalSeconds, done = Fraction;
                return IsRunning && elapsed > 2 && done > 0.005 ? elapsed * (1 - done) / done : (double?)null;
            }
        }

        internal ExportJob Job(Clip clip) { return Jobs.LastOrDefault(j => j.Clip == clip); }

        internal void Start(List<ExportJob> jobs)
        {
            if (IsRunning || jobs.Count == 0) return;
            Jobs = jobs;
            IsRunning = true;
            IsPaused = cancelled = false;
            control = Native.keel_export_control();
            worked.Restart();
            task = Run();
        }

        private async Task Run()
        {
            Session.KeepAwake(true);
            foreach (var job in Jobs)
            {
                if (cancelled) break;
                await Run(job);
                changed();
            }
            foreach (var job in Jobs.Where(j => j.State == JobState.Waiting)) job.State = JobState.Cancelled;
            Session.KeepAwake(false);
            worked.Stop();
            IsRunning = IsPaused = false;
            control.Dispose();
            changed();
        }

        private async Task Run(ExportJob job)
        {
            job.State = JobState.Running;
            job.Result = FreeName(job);
            Native.Progress progress = (step, value) => dispatcher.BeginInvoke(new Action(() =>
            {
                if (job.State != JobState.Running || value <= job.Progress) return;
                job.Progress = value;
                changed();
            }));
            var handle = control;
            try
            {
                var result = await Task.Run(() => Json.Result<ExportResult>(
                    Native.keel_export(job.Clip.Handle, job.Settings.ToJson(), job.Options.ToJson(), job.Result, handle, progress)));
                job.DepthReduced = result.depthReduced;
                job.State = JobState.Finished;
            }
            catch (Exception error)
            {
                job.State = cancelled ? JobState.Cancelled : JobState.Failed;
                job.Failure = new Message(error);
            }
            GC.KeepAlive(progress);
        }

        /// Istniejące pliki zostają nietknięte; kolejny wynik dostaje numer.
        private static string FreeName(ExportJob job)
        {
            string name = Path.GetFileNameWithoutExtension(job.Clip.Path) + (job.Options.Labels != null ? "_keel_compare" : "_keel");
            string path = Path.Combine(job.Folder, name + ".mp4");
            for (int number = 2; File.Exists(path) || Directory.Exists(path); number++) path = Path.Combine(job.Folder, name + "_" + number + ".mp4");
            return path;
        }

        internal void TogglePause()
        {
            if (!IsRunning) return;
            IsPaused = !IsPaused;
            if (IsPaused) worked.Stop(); else worked.Start();
            Native.keel_export_pause(control, IsPaused ? 1 : 0);
            changed();
        }

        internal void Cancel()
        {
            if (!IsRunning) return;
            cancelled = true;
            Native.keel_export_cancel(control);
        }

        internal Task Finish() { return task; }
    }
}
