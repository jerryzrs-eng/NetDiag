if (-not ('NetDiag.TrayTest' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace NetDiag {
    public static class TrayTest {
        [DllImport("user32.dll", SetLastError=true)]
        public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindow callback, IntPtr data);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr window, out int id);
        [DllImport("user32.dll", CharSet=CharSet.Unicode)]
        private static extern int GetClassNameW(IntPtr window, System.Text.StringBuilder name, int max);
        private delegate bool EnumWindow(IntPtr window, IntPtr data);
        public static IntPtr FindWindow(int target) {
            IntPtr result = IntPtr.Zero;
            EnumWindows((window, data) => {
                int id;
                GetWindowThreadProcessId(window, out id);
                if (id != target) return true;
                var text = new System.Text.StringBuilder(128);
                GetClassNameW(window, text, text.Capacity);
                if (text.ToString() != "FLUTTER_RUNNER_WIN32_WINDOW") return true;
                result = window;
                return false;
            }, IntPtr.Zero);
            return result;
        }
    }
    // Read only aggregated facts from this invocation's isolated database.
    // No target addresses, timestamps, settings payloads or raw logs leave it.
    public static class HistoryTest {
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string file,
            out IntPtr db, int flags, IntPtr vfs);
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql,
            int length, out IntPtr statement, IntPtr tail);
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern int sqlite3_step(IntPtr statement);
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern long sqlite3_column_int64(IntPtr statement, int index);
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern int sqlite3_finalize(IntPtr statement);
        [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
        private static extern int sqlite3_close_v2(IntPtr db);

        public static long[] Read(string path) {
            IntPtr db = IntPtr.Zero, query = IntPtr.Zero;
            const string sql = @"
                SELECT COUNT(*), COALESCE(MAX(t)-MIN(t),0),
                  (SELECT COUNT(*) FROM events JOIN findings ON findings.event=events.id
                     WHERE events.kind='manual'),
                  (SELECT COUNT(*) FROM settings WHERE k='paused' AND v='false'),
                  (SELECT COUNT(*) FROM pragma_quick_check WHERE quick_check='ok'),
                  SUM(json_extract(body,'$.payloadBytes')),
                  COUNT(json_extract(body,'$.payloadBytes'))
                FROM samples";
            try {
                if (sqlite3_open_v2(path, out db, 1, IntPtr.Zero) != 0 ||
                    sqlite3_prepare_v2(db, sql, -1, out query, IntPtr.Zero) != 0 ||
                    sqlite3_step(query) != 100) {
                    throw new InvalidOperationException("Could not read isolated history.");
                }
                var values = new long[7];
                for (int i=0; i<values.Length; i++) values[i] = sqlite3_column_int64(query, i);
                return values;
            } finally {
                if (query != IntPtr.Zero) sqlite3_finalize(query);
                if (db != IntPtr.Zero) sqlite3_close_v2(db);
            }
        }
    }
}
'@
}

function Read-TestHistory([string]$Path) {
    $facts = [NetDiag.HistoryTest]::Read($Path)
    [ordered]@{
        sampleCount = $facts[0]
        sampleSpanSeconds = $facts[1] / 1000
        manualEventsWithFindings = $facts[2]
        resumeSaved = ($facts[3] -eq 1)
        quickCheckPassed = ($facts[4] -eq 1)
        payloadBytes = $facts[5]
        samplesWithPayload = $facts[6]
    }
}
