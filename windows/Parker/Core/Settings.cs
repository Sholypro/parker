using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

namespace Parker
{
    /// <summary>
    /// Settings stored as a small key=value file in %APPDATA%\Parker\settings.ini
    /// (no JSON dependency, readable by hand).
    /// </summary>
    internal sealed class Settings
    {
        public static readonly Settings Current = Load();

        static string Dir { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Parker"); } }
        static string FilePath { get { return Path.Combine(Dir, "settings.ini"); } }

        public string SaveFolder = DefaultSaveFolder();
        /// <summary>Off by default: captures only go to the clipboard and the history
        /// (HistoryFolder, 20 files at most). On: they are also written to SaveFolder.</summary>
        public bool SaveToFolder = false;
        public string ImageFormat = "png";          // png | jpg
        public int JpegQuality = 90;
        public bool CopyToClipboard = true;
        public bool ShowThumbnail = true;
        public string ThumbnailPosition = "bottomLeft"; // bottomLeft | bottomRight
        public double ThumbnailSeconds = 6;
        public bool ThumbnailAutoHide = false;     // off: previews stay until closed
        public bool PlaySound = true;
        public bool LaunchAtStartup = true;
        public string SkippedVersion = "";
        public DateTime LastUpdateCheck = DateTime.MinValue;
        // Daily anonymous launch count through GitHub's download counters (see UsagePing)
        public bool ShareAnonymousStats = true;
        public string LastUsagePingDay = "";
        public List<string> Recent = new List<string>();
        public bool FirstRunDone = false;

        /// <summary>Parker's own folder for captures not saved to a user folder (history files only).</summary>
        public static string HistoryFolder
        {
            get
            {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Parker", "History");
                try { Directory.CreateDirectory(dir); } catch { }
                return dir;
            }
        }

        /// <summary>Where a new capture is written.</summary>
        public string CaptureFolder { get { return SaveToFolder ? SaveFolder : HistoryFolder; } }

        public static string DefaultSaveFolder()
        {
            var pictures = Environment.GetFolderPath(Environment.SpecialFolder.MyPictures);
            if (string.IsNullOrEmpty(pictures)) pictures = Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
            return Path.Combine(pictures, "Parker");
        }

        static Settings Load()
        {
            var s = new Settings();
            var sawSaveToFolder = false;
            try
            {
                if (!File.Exists(FilePath)) return s;
                foreach (var raw in File.ReadAllLines(FilePath, Encoding.UTF8))
                {
                    var i = raw.IndexOf('=');
                    if (i <= 0) continue;
                    var key = raw.Substring(0, i).Trim();
                    var val = raw.Substring(i + 1).Trim();
                    switch (key)
                    {
                        case "SaveFolder": if (val.Length > 0) s.SaveFolder = val; break;
                        case "SaveToFolder": s.SaveToFolder = val == "1"; sawSaveToFolder = true; break;
                        case "ImageFormat": s.ImageFormat = val == "jpg" ? "jpg" : "png"; break;
                        case "JpegQuality": int.TryParse(val, out s.JpegQuality); break;
                        case "CopyToClipboard": s.CopyToClipboard = val == "1"; break;
                        case "ShowThumbnail": s.ShowThumbnail = val == "1"; break;
                        case "ThumbnailPosition": s.ThumbnailPosition = val == "bottomRight" ? "bottomRight" : "bottomLeft"; break;
                        case "ThumbnailSeconds": double.TryParse(val, NumberStyles.Float, CultureInfo.InvariantCulture, out s.ThumbnailSeconds); break;
                        case "ThumbnailAutoHide": s.ThumbnailAutoHide = val == "1"; break;
                        case "PlaySound": s.PlaySound = val == "1"; break;
                        case "LaunchAtStartup": s.LaunchAtStartup = val == "1"; break;
                        case "SkippedVersion": s.SkippedVersion = val; break;
                        case "ShareAnonymousStats": s.ShareAnonymousStats = val != "0"; break;
                        case "LastUsagePingDay": s.LastUsagePingDay = val; break;
                        case "LastUpdateCheck":
                            long ticks;
                            if (long.TryParse(val, out ticks)) s.LastUpdateCheck = new DateTime(ticks, DateTimeKind.Utc);
                            break;
                        case "Recent": s.Recent = val.Split('|').Where(p => p.Length > 0).ToList(); break;
                        case "FirstRunDone": s.FirstRunDone = val == "1"; break;
                    }
                }
            }
            catch { s.loadFailed = true; }
            // Settings saved before this option: keep saving to a folder the user had picked themselves
            if (!sawSaveToFolder && !string.Equals(s.SaveFolder, DefaultSaveFolder(), StringComparison.OrdinalIgnoreCase)) s.SaveToFolder = true;
            if (s.JpegQuality < 10 || s.JpegQuality > 100) s.JpegQuality = 90;
            if (s.ThumbnailSeconds <= 0) s.ThumbnailSeconds = 6;
            return s;
        }

        public void Save()
        {
            try
            {
                Directory.CreateDirectory(Dir);
                var lines = new[]
                {
                    "SaveFolder=" + SaveFolder,
                    "SaveToFolder=" + (SaveToFolder ? 1 : 0),
                    "ImageFormat=" + ImageFormat,
                    "JpegQuality=" + JpegQuality,
                    "CopyToClipboard=" + (CopyToClipboard ? 1 : 0),
                    "ShowThumbnail=" + (ShowThumbnail ? 1 : 0),
                    "ThumbnailPosition=" + ThumbnailPosition,
                    "ThumbnailSeconds=" + ThumbnailSeconds.ToString(CultureInfo.InvariantCulture),
                    "ThumbnailAutoHide=" + (ThumbnailAutoHide ? 1 : 0),
                    "PlaySound=" + (PlaySound ? 1 : 0),
                    "LaunchAtStartup=" + (LaunchAtStartup ? 1 : 0),
                    "SkippedVersion=" + SkippedVersion,
                    "LastUpdateCheck=" + LastUpdateCheck.Ticks,
                    "ShareAnonymousStats=" + (ShareAnonymousStats ? 1 : 0),
                    "LastUsagePingDay=" + LastUsagePingDay,
                    "Recent=" + string.Join("|", Recent.Take(20)),
                    "FirstRunDone=" + (FirstRunDone ? 1 : 0),
                };
                File.WriteAllLines(FilePath, lines, Encoding.UTF8);
            }
            catch { }
        }

        public void AddRecent(string path)
        {
            var previous = Recent.ToList();
            Recent.Remove(path);
            Recent.Insert(0, path);
            Recent = Recent.Where(File.Exists).Take(20).ToList();
            Save();
            // The 21st capture leaves the history: its file goes too if Parker owns it
            DeleteOwned(previous.Where(p => !Recent.Contains(p)));
        }

        /// <summary>Removes files of the history folder that are no longer in the history. Called at startup.</summary>
        /// <summary>The settings file exists but could not be read: the history list is unknown.</summary>
        bool loadFailed;

        public void PruneHistoryFolder()
        {
            // Never clean up from an unreadable settings file: it would wipe the whole history
            if (loadFailed) return;
            try
            {
                var keep = new HashSet<string>(Recent.Select(p => Path.GetFullPath(p)), StringComparer.OrdinalIgnoreCase);
                foreach (var file in Directory.GetFiles(HistoryFolder))
                    if (!keep.Contains(Path.GetFullPath(file))) TryDelete(file);
            }
            catch { }
        }

        /// <summary>Deletes only files inside the history folder: captures saved to a user folder are never touched.</summary>
        static void DeleteOwned(IEnumerable<string> paths)
        {
            var owned = Path.GetFullPath(HistoryFolder).TrimEnd('\\') + "\\";
            foreach (var p in paths)
            {
                try { if (Path.GetFullPath(p).StartsWith(owned, StringComparison.OrdinalIgnoreCase)) TryDelete(p); }
                catch { }
            }
        }

        static void TryDelete(string path)
        {
            try { File.Delete(path); } catch { }
        }
    }
}
