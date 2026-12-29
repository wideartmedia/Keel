// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

namespace Keel
{
    /// Teksty interfejsu ze wspólnych plików .strings. Zmiana języka tylko odświeża okna, więc stan pracy zostaje.
    public static class Localizer
    {
        public static readonly string[] Languages = { "en", "pl", "de", "es" };
        /// Nazwa języka zawsze w nim samym, żeby dało się go odnaleźć z każdego innego.
        public static readonly string[] Names = { "English", "Polski", "Deutsch", "Español" };
        private static readonly string[] Cultures = { "en-US", "pl-PL", "de-DE", "es-ES" };

        private static readonly Regex Entry = new Regex("\"((?:[^\"\\\\]|\\\\.)*)\"\\s*=\\s*\"((?:[^\"\\\\]|\\\\.)*)\"\\s*;", RegexOptions.CultureInvariant);
        private static readonly Dictionary<string, string> English = Load("en");
        private static Dictionary<string, string> table = English;
        private static string language = "en";

        public static event Action Changed;
        public static CultureInfo Culture { get; private set; } = CultureInfo.GetCultureInfo("en-US");

        public static string Language
        {
            get { return language; }
            set
            {
                int index = Array.IndexOf(Languages, value);
                if (index < 0 || value == language) return;
                language = value;
                table = value == "en" ? English : Load(value);
                Culture = CultureInfo.GetCultureInfo(Cultures[index]);
                Changed?.Invoke();
            }
        }

        public static string Find(string key)
        {
            string text;
            return table.TryGetValue(key, out text) || English.TryGetValue(key, out text) ? text : key;
        }

        /// Klucze bez tłumaczenia w danym języku; używa tego test interfejsu.
        public static string[] Missing(string language)
        {
            var other = Load(language);
            return English.Keys.Where(key => key != "privacy.text" && !other.ContainsKey(key)).ToArray();
        }

        private static Dictionary<string, string> Load(string language)
        {
            var result = new Dictionary<string, string>();
            foreach (string name in new[] { language, language + ".windows" })
            {
                using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
                {
                    if (stream == null) continue;
                    using (var reader = new StreamReader(stream, Encoding.UTF8))
                        foreach (Match m in Entry.Matches(reader.ReadToEnd())) result[Unescape(m.Groups[1].Value)] = Unescape(m.Groups[2].Value);
                }
            }
            return result;
        }

        private static string Unescape(string text)
        {
            return Regex.Replace(text, "\\\\(.)", m => m.Groups[1].Value == "n" ? "\n" : m.Groups[1].Value, RegexOptions.Singleline);
        }
    }

    public static class Tr
    {
        /// Tekst w bieżącym języku; {0}, {1} to miejsca na wartości.
        public static string Text(string key, params string[] values) { return new Message(key, values).ToString(); }
    }

    /// Komunikat zapamiętany bez języka, więc po jego zmianie nadal jest czytelny.
    public sealed class Message
    {
        public readonly string Key;
        private readonly string[] values;
        private readonly string reason;

        public Message(string key, string[] values = null, string reason = null)
        {
            Key = key;
            this.values = values ?? new string[0];
            this.reason = reason;
        }

        public Message(Exception error)
        {
            var known = error as EngineException;
            Key = known != null ? known.Problem.key : "error.other";
            values = known != null ? (known.Problem.values ?? new List<string>()).ToArray() : new[] { error.Message };
            reason = known?.Problem.reason;
        }

        public override string ToString()
        {
            var all = values.ToList();
            if (reason != null) all.Add(Localizer.Find(reason));
            // Jedno przejście, bo wstawiona wartość może sama zawierać „{1}”.
            return Regex.Replace(Localizer.Find(Key), "\\{(\\d)\\}", m =>
            {
                int n = m.Groups[1].Value[0] - '0';
                return n < all.Count ? all[n] : m.Value;
            });
        }
    }

    public static class Format
    {
        public static string Number(double value, int digits = 1) { return Localized(value.ToString("F" + digits, CultureInfo.InvariantCulture)); }
        public static string Percent(double value, int digits = 0) { return Tr.Text("unit.percent", Number(value * 100, digits)); }
        /// Tylko separator dziesiętny; grupowanie tysięcy myliłoby się z nim w wymiarach w pikselach.
        public static string Localized(string number) { return number.Replace(".", Localizer.Culture.NumberFormat.NumberDecimalSeparator); }
        public static string Rate(double value) { return Tr.Text("unit.fps", Number(value, 0)); }

        public static string Time(double seconds)
        {
            int tenths = (int)Math.Floor(Math.Max(seconds, 0) * 10);
            return string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}", tenths / 600, tenths / 10 % 60) + Localized("." + tenths % 10);
        }

        public static string Duration(double seconds)
        {
            return seconds < 60 ? Tr.Text("unit.seconds", ((int)(seconds / 5) * 5 + 5).ToString()) : Tr.Text("unit.minutes", ((int)Math.Ceiling(seconds / 60)).ToString());
        }

        public static string Size(long bytes) { return bytes >= 1000000000 ? Number(bytes / 1e9) + " GB" : Number(bytes / 1e6, 0) + " MB"; }
    }
}
