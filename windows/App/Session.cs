// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;

namespace Keel
{
    public enum Stage { Load = 1, Stabilize, Compare, Export }
    public enum Comparison { Split, SideBySide, Toggle, Crop }
    internal enum Scope { Active, Chosen, All }

    /// Stan programu. Widoki czytają go od nowa po każdym zdarzeniu Changed.
    public sealed class Session
    {
        /// Stopnie stabilizacji wybierane jednym kliknięciem.
        internal static readonly double[] Degrees = { 0, 0.25, 0.5, 1 };
        internal static readonly string[] DegreeNames = { "off", "light", "standard", "strongest" };

        private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
        private bool notified;
        private Task worker = Task.CompletedTask;
        private Clip working;
        private bool isPlanningQuick, isPlanningFull, isClosing;
        private DateTime settledAt;

        public readonly List<Clip> Clips = new List<Clip>();
        public Clip Active { get; private set; }
        internal readonly ExportQueue Exports;
        internal readonly Player Player;
        internal List<LensProfile> Catalog = new List<LensProfile>();
        internal SystemInfo Computer = new SystemInfo();

        /// Zbiorcze powiadomienie: wiele zmian naraz odświeża okno tylko raz.
        public event Action Changed;
        /// Komunikat dla użytkownika.
        internal event Action<Message> Problem;

        public Session()
        {
            Exports = new ExportQueue(Notify);
            Player = new Player(Notify);
            Task.Run(() => Tuple.Create(Json.Take<List<LensProfile>>(Native.keel_catalog()), Json.Take<SystemInfo>(Native.keel_system())))
                .ContinueWith(t => { Catalog = t.Result.Item1; Computer = t.Result.Item2; Notify(); }, TaskScheduler.FromCurrentSynchronizationContext());
        }

        internal void Notify()
        {
            if (notified) return;
            notified = true;
            dispatcher.BeginInvoke(DispatcherPriority.Render, new Action(() => { notified = false; Changed?.Invoke(); }));
        }

        private void Set<T>(ref T field, T value) { if (!Equals(field, value)) { field = value; Notify(); } }

        // Wybory użytkownika

        private Stage stage = Stage.Load;
        private Comparison comparison = Comparison.Split;
        private double divider = 0.5;
        private bool showsOriginal, showsDiagnostics, showsQuickSettings, isMagnified;
        private Point focus = new Point(0.5, 0.5);
        private Scope scope = Scope.Active;
        private string preset = "original", folder;

        public Stage Stage { get { return stage; } set { if (stage != value) showsOriginal = false; Set(ref stage, value); } }
        public Comparison Comparison { get { return comparison; } set { Set(ref comparison, value); } }
        internal double Divider { get { return divider; } set { Set(ref divider, value); } }
        internal bool ShowsOriginal { get { return showsOriginal; } set { Set(ref showsOriginal, value); } }
        public bool ShowsDiagnostics { get { return showsDiagnostics; } set { Set(ref showsDiagnostics, value); } }
        public bool ShowsQuickSettings { get { return showsQuickSettings; } set { Set(ref showsQuickSettings, value); } }
        /// Podgląd piksel w piksel i punkt obrazu na jego środku.
        internal bool IsMagnified { get { return isMagnified; } set { Set(ref isMagnified, value); } }
        internal Point Focus { get { return focus; } set { Set(ref focus, value); } }
        internal Scope Scope { get { return scope; } set { Set(ref scope, value); } }
        public string Preset { get { return preset; } set { Set(ref preset, value); } }
        public string Folder { get { return folder; } set { Set(ref folder, value); } }

        internal Analysis Analysis { get { return Active?.Analysis; } }
        internal bool CanMagnify { get { return stage != Stage.Compare || comparison != Comparison.Crop; } }

        /// Tryb podglądu w silniku: 0 po, 1 przed, 2 podział, 3 obok siebie, 4 kadrowanie.
        internal int PreviewMode
        {
            get
            {
                if (stage == Stage.Load) return 1;
                if (stage != Stage.Compare) return 0;
                return comparison == Comparison.Split ? 2 : comparison == Comparison.SideBySide ? 3 : comparison == Comparison.Crop ? 4 : showsOriginal ? 1 : 0;
            }
        }

        // Kolejka klipów

        internal static readonly string[] Extensions = { ".mp4", ".mov" };

        internal void ChooseFiles()
        {
            var dialog = new Microsoft.Win32.OpenFileDialog
            {
                Title = Tr.Text("panel.open.message"), Multiselect = true, CheckFileExists = true,
                Filter = Tr.Text("panel.open.type") + "|*.mp4;*.mov"
            };
            if (dialog.ShowDialog() == true) Add(dialog.FileNames);
        }

        public void Add(string[] paths)
        {
            var known = new HashSet<string>(Clips.Select(c => c.Path), StringComparer.OrdinalIgnoreCase);
            var valid = paths.Where(p => File.Exists(p) && Extensions.Contains(Path.GetExtension(p).ToLowerInvariant())).Select(Path.GetFullPath).ToArray();
            var fresh = valid.Where(known.Add).ToArray();
            if (fresh.Length == 0)
            {
                if (valid.Length == 0) Problem?.Invoke(new Message("error.wrongType"));
                return;
            }
            var added = fresh.Select(p => new Clip(p, Notify)).ToArray();
            Clips.AddRange(added);
            if (Active == null) Activate(added[0]);
            Pump();
            Notify();
        }

        internal void Activate(Clip clip)
        {
            if (clip == Active) return;
            Player.Close();
            Active = clip;
            showsOriginal = false;
            focus = new Point(0.5, 0.5);
            Show();
            Pump();
            Notify();
        }

        internal void Remove(Clip clip)
        {
            int index = Clips.IndexOf(clip);
            if (Exports.IsRunning || index < 0) return;
            Clips.RemoveAt(index);
            if (working == clip) Native.keel_clip_cancel(clip.Handle);
            if (Active == clip)
            {
                Player.Close();
                Active = null;
                if (Clips.Count == 0) Stage = Stage.Load; else Activate(Clips[Math.Min(index, Clips.Count - 1)]);
            }
            clip.Handle.Dispose();
            Notify();
        }

        /// Ponowna analiza po zmianie, od której zależy pomiar ruchu.
        internal void AnalyzeAgain(Clip clip)
        {
            if (working == clip) Native.keel_clip_cancel(clip.Handle);
            if (clip == Active) Player.Close();
            clip.State = ClipState.Waiting;
            clip.HasPlan = false;
            clip.Planned = null;
            clip.Report = null;
            clip.Rates = null;
            clip.Analysis = null;
            Pump();
            Notify();
        }

        /// Bieżący klip ma pierwszeństwo, reszta kolejki idzie w tle po jednym, bo analiza zajmuje cały dekoder.
        private void Pump()
        {
            if (working != null || isClosing) return;
            var clip = Active != null && Active.State == ClipState.Waiting ? Active : Clips.FirstOrDefault(c => c.State == ClipState.Waiting);
            if (clip == null) return;
            working = clip;
            worker = Analyze(clip);
        }

        private async Task Analyze(Clip clip)
        {
            clip.State = ClipState.Analyzing;
            clip.Step = 0;
            clip.Fraction = 0;
            KeepAwake(true);
            Native.Progress progress = (step, value) => dispatcher.BeginInvoke(new Action(() => Report(clip, step, value)));
            var options = new Dictionary<string, object> { { "visionOnly", clip.VisionOnly } };
            if (clip.VisionOnly && clip.Settings.Profile != null) options["profile"] = clip.Settings.Profile.Key;
            string text = Json.Write(options);
            var settings = clip.Settings;
            int revision = clip.Revision;
            try
            {
                var result = await Task.Run(() =>
                {
                    var analysis = Json.Result<Analysis>(Native.keel_clip_analyze(clip.Handle, text, progress));
                    var plan = Json.Result<PlanReport>(Native.keel_clip_plan(clip.Handle, settings.ToJson(), -1, revision));
                    return Tuple.Create(analysis, plan, new RateSeries(clip.Handle, analysis));
                });
                // Klip mógł w tym czasie zniknąć z kolejki albo wrócić na jej koniec.
                if (clip.State == ClipState.Analyzing && Clips.Contains(clip))
                {
                    clip.Analysis = result.Item1;
                    clip.Report = result.Item2;
                    clip.Rates = result.Item3;
                    clip.Planned = settings;
                    clip.HasPlan = true;
                    clip.PlanVersion++;
                    clip.State = ClipState.Ready;
                    if (clip == Active)
                    {
                        Show();
                        if (stage == Stage.Load && Clips[0] == clip) Stage = Stage.Stabilize;
                    }
                }
            }
            catch (Exception error)
            {
                if (clip.State == ClipState.Analyzing)
                {
                    clip.State = ClipState.Failed;
                    clip.Failure = new Message(error);
                }
            }
            GC.KeepAlive(progress);
            KeepAwake(Exports.IsRunning);
            working = null;
            Notify();
            Pump();
        }

        private void Report(Clip clip, int step, double fraction)
        {
            if (clip.State != ClipState.Analyzing) return;
            // Orientacyjny udział etapów w czasie całej analizy: odczyt, synchronizacja, naprawa, sam obraz.
            double[] starts = { 0, 0.05, 0.35, 0.05 }, shares = { 0.05, 0.3, 0.65, 0.95 };
            clip.Step = step;
            clip.Fraction = Math.Max(clip.Fraction, starts[step] + shares[step] * fraction);
            Notify();
        }

        private void Show()
        {
            if (Active?.Analysis == null) return;
            Player.Open(Active);
            if (!Active.Settings.Equals(Active.Planned)) Replan();
        }

        // Stabilizacja

        internal StabilizationSettings Settings
        {
            get { return Active?.Settings ?? StabilizationSettings.Default; }
            set
            {
                if (Active == null || Active.Settings.Equals(value)) return;
                Active.Settings = value;
                Active.Revision++;
                Replan();
                Notify();
            }
        }

        internal delegate void Edit(ref StabilizationSettings settings);
        internal void Change(Edit edit) { var next = Settings; edit(ref next); Settings = next; }

        /// Ruch suwaka od razu przelicza otoczenie bieżącej klatki, a po chwili spokoju cały klip.
        private void Replan()
        {
            settledAt = DateTime.UtcNow.AddMilliseconds(120);
            if (!isPlanningFull) PlanFull();
            if (!isPlanningQuick) PlanQuick();
        }

        private async void PlanQuick()
        {
            isPlanningQuick = true;
            StabilizationSettings? shown = null;
            while (Active?.Analysis != null && !Active.Settings.Equals(Active.Planned) && !Active.Settings.Equals(shown))
            {
                shown = Active.Settings;
                await Plan(Active, Player.Frame);
            }
            isPlanningQuick = false;
        }

        private async void PlanFull()
        {
            isPlanningFull = true;
            while (Active?.Analysis != null && !Active.Settings.Equals(Active.Planned))
            {
                var rest = settledAt - DateTime.UtcNow;
                if (rest > TimeSpan.Zero) await Task.Delay(rest); else await Plan(Active, -1);
            }
            isPlanningFull = false;
        }

        private async Task Plan(Clip clip, int around)
        {
            var wanted = clip.Settings;
            int revision = clip.Revision;
            string text = wanted.ToJson();
            PlanReport report = null;
            try { report = await Task.Run(() => Json.Result<PlanReport>(Native.keel_clip_plan(clip.Handle, text, around, revision))); }
            catch (Exception)
            {
                // Klip usunięty z kolejki albo analizowany od nowa; jego plan nie jest już potrzebny.
            }
            clip.PlanVersion++;
            if (around < 0 && clip.Revision == revision && clip.Analysis != null)
            {
                clip.Report = report ?? clip.Report;
                clip.Planned = wanted;
            }
            Notify();
        }

        /// Kopiuje wygląd; ręczne poprawki obiektywu zostają przy swoich klipach.
        internal void ApplyToAll()
        {
            if (Active == null) return;
            var a = Active.Analysis;
            foreach (var clip in Clips.Where(c => c != Active))
            {
                var next = Active.Settings;
                next.FocalScale = clip.Settings.FocalScale;
                next.DistortionScale = clip.Settings.DistortionScale;
                next.ReadoutScale = clip.Settings.ReadoutScale;
                // Ręczny profil pasuje tylko do nagrań z tej samej kamery i w tym samym trybie.
                var b = clip.Analysis;
                if (a == null || b == null || a.model != b.model || a.width != b.width || a.height != b.height) next.Profile = clip.Settings.Profile;
                if (clip.Settings.Equals(next)) continue;
                clip.Settings = next;
                clip.Revision++;
            }
            Notify();
        }

        internal void Choose(LensProfile profile)
        {
            if (Active == null) return;
            Change((ref StabilizationSettings s) => s.Profile = profile);
            // Bez żyroskopu od ogniskowej zależy sam pomiar ruchu.
            if (Active.Analysis != null && !Active.Analysis.usesSensor && (Active.VisionOnly || profile != null))
            {
                Active.VisionOnly = true;
                AnalyzeAgain(Active);
            }
        }

        // Zakres In/Out

        internal void Mark(bool start)
        {
            int count = Player.Count, frame = Player.Frame;
            if (Active?.Analysis == null || count < 2) return;
            int from = Active.Marks?.Item1 ?? 0, to = Active.Marks?.Item2 ?? count;
            if (start) { from = frame; to = Math.Max(to, frame + 2); } else { from = Math.Min(from, Math.Max(frame - 1, 0)); to = frame + 1; }
            if (to > count) { from = Math.Max(count - 2, 0); to = count; }
            Active.Marks = Tuple.Create(from, to);
            Player.SetLoop(Active.Marks);
            Notify();
        }

        internal void ClearMarks()
        {
            if (Active == null) return;
            Active.Marks = null;
            Player.SetLoop(null);
            Notify();
        }

        // Eksport

        internal List<Clip> Targets(Scope wanted)
        {
            return Clips.Where(c => c.Analysis != null && (wanted == Scope.All || (wanted == Scope.Active ? c == Active : c.IsChosen))).ToList();
        }

        internal long ExpectedSize
        {
            get
            {
                string options = new ExportOptions { Preset = preset }.ToJson();
                return Targets(scope).Sum(c => Native.keel_export_size(c.Handle, options));
            }
        }

        internal void ChooseFolder()
        {
            string start = folder ?? (Active != null ? Path.GetDirectoryName(Active.Path) : null);
            string chosen = FolderDialog.Choose(Application.Current.MainWindow, Tr.Text("panel.folder.message"), Tr.Text("panel.folder.button"), start);
            if (chosen != null) Folder = chosen;
        }

        public void Export() { Start(Targets(scope), new ExportOptions { Preset = preset }); }

        /// Krótki film z obrazem przed i po: zakres In/Out, a bez niego 10 s od bieżącej klatki.
        public void ExportComparison()
        {
            if (Active?.Analysis == null) return;
            int count = Active.Analysis.frames, length = (int)(10 * Active.Analysis.frameRate), first = Math.Max(Math.Min(Player.Frame, count - length), 0);
            Start(new List<Clip> { Active }, new ExportOptions
            {
                Preset = "social", Labels = new[] { Tr.Text("label.before"), Tr.Text("label.after") },
                Frames = Active.Marks ?? Tuple.Create(first, Math.Min(first + length, count))
            });
        }

        private void Start(List<Clip> clips, ExportOptions options)
        {
            if (clips.Count == 0 || Exports.IsRunning) return;
            Player.Pause();
            if (folder == null) ChooseFolder();
            if (folder == null) return;
            Exports.Start(clips.Select(c => new ExportJob { Clip = c, Settings = c.Settings, Options = options, Folder = folder }).ToList());
            Notify();
        }

        // Diagnostyka

        internal void SaveReport()
        {
            if (Active?.Analysis == null) return;
            var dialog = new Microsoft.Win32.SaveFileDialog { FileName = "keel-report.txt", DefaultExt = ".txt", Filter = Tr.Text("panel.report.type") + "|*.txt" };
            if (dialog.ShowDialog() != true) return;
            try { File.WriteAllText(dialog.FileName, DiagnosticReport.Text(Active, Computer)); }
            catch (Exception error) { Problem?.Invoke(new Message("report.failed", new[] { error.Message })); }
        }

        /// Przerywa pracę i czeka, aż zadania posprzątają po sobie.
        public async Task ShutDown()
        {
            isClosing = true;
            if (working != null) Native.keel_clip_cancel(working.Handle);
            Exports.Cancel();
            await worker;
            await Exports.Finish();
            Player.Stop();
            await Task.Run(() => Native.keel_work_purge());
        }

        internal static void KeepAwake(bool on)
        {
            const uint continuous = 0x80000000, system = 1;
            Native.SetThreadExecutionState(on ? continuous | system : continuous);
        }
    }

    /// Odtwarzacz silnika i jego ostatnio odczytany stan.
    internal sealed class Player
    {
        private readonly Task<EngineHandle> creation;
        private readonly Action changed;
        private readonly DispatcherTimer timer;
        internal EngineHandle Handle { get; private set; }
        internal int Frame { get; private set; }
        internal int Count { get; private set; }
        internal double Rate { get; private set; } = 1;
        internal bool IsPlaying { get; private set; }
        internal bool HasFailed { get; private set; }
        /// Zmiana klatki; osobno, bo podczas odtwarzania odświeża tylko pasek i wykres.
        internal event Action Moved;

        internal Player(Action changed)
        {
            this.changed = changed;
            // Sterownik graficzny potrafi startować kilkaset milisekund, więc nie na wątku okna.
            creation = Task.Run(() => Native.keel_player());
            timer = new DispatcherTimer(DispatcherPriority.Input) { Interval = TimeSpan.FromMilliseconds(33) };
            timer.Tick += (s, e) => Poll();
        }

        private void Poll()
        {
            if (Handle == null || Count == 0) return;
            int flags, frame = Native.keel_player_status(Handle, out flags);
            bool playing = (flags & 1) != 0, failed = (flags & 2) != 0;
            bool other = playing != IsPlaying || failed != HasFailed, moved = frame != Frame;
            Frame = frame;
            IsPlaying = playing;
            HasFailed = failed;
            if (moved) Moved?.Invoke();
            if (other) changed();
        }

        internal async void Open(Clip clip)
        {
            Count = clip.Analysis.frames;
            Rate = clip.Analysis.frameRate;
            Frame = 0;
            var handle = await creation;
            if (handle.IsInvalid || Count == 0 || clip.Handle.IsClosed) return;
            Handle = handle;
            Native.keel_player_open(handle, clip.Handle);
            SetLoop(clip.Marks);
            timer.Start();
            changed();
        }

        internal void Close()
        {
            timer.Stop();
            Count = Frame = 0;
            IsPlaying = HasFailed = false;
            if (Handle != null) Native.keel_player_close(Handle);
        }

        internal void Stop()
        {
            Close();
            if (Handle != null) Native.keel_player_stop(Handle);
        }

        internal void Toggle()
        {
            if (Handle == null || Count == 0) return;
            if (IsPlaying) Native.keel_player_pause(Handle); else Native.keel_player_play(Handle);
            Poll();
        }

        internal void Pause()
        {
            if (Handle != null) Native.keel_player_pause(Handle);
            Poll();
        }

        internal void Seek(int frame)
        {
            if (Handle == null || Count == 0) return;
            Native.keel_player_seek(Handle, Math.Min(Math.Max(frame, 0), Count - 1));
            Poll();
        }

        internal void Move(int frames)
        {
            Pause();
            Seek(Frame + frames);
        }

        internal void SetLoop(Tuple<int, int> range)
        {
            if (Handle != null) Native.keel_player_loop(Handle, range?.Item1 ?? -1, range?.Item2 ?? -1);
        }
    }
}
