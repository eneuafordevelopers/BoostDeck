// BoostDeck - file search. Keeps the names of all files and folders on the fixed drives in memory and searches them
// while you type. Nothing is written to disk and nothing leaves the PC.
//
// With administrator rights an NTFS drive is listed straight from its file table (FSCTL_ENUM_USN_DATA, read-only), which
// takes seconds. Without them, or on other file systems, the folders are walked; links are not followed.
//
// Names are kept as UTF-8 in blocks: about 40 bytes per file in all.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace BoostDeck
{
    // one row of the result list; size and date are read only for the rows on screen (WPF asks when it shows them)
    public class FoundFile
    {
        public string Name { get; set; }
        public string Folder { get; set; }
        public bool IsFolder { get; set; }
        public string Glyph { get { return IsFolder ? "\uE8B7" : "\uE8A5"; } }
        public string Path { get { return Folder.EndsWith("\\") ? Folder + Name : Folder + "\\" + Name; } }
        public string Info
        {
            get
            {
                try
                {
                    if (IsFolder) return Directory.GetLastWriteTime(Path).ToShortDateString();
                    var f = new FileInfo(Path);
                    return f.Exists ? SizeText(f.Length) + "  \u00B7  " + f.LastWriteTime.ToShortDateString() : "";
                }
                catch { return ""; }
            }
        }
        public override string ToString() { return Name; }      // what a screen reader says for the row

        static string SizeText(long b)
        {
            if (b >= 1L << 30) return (b / (double)(1L << 30)).ToString("N1") + " GB";
            if (b >= 1L << 20) return (b / (double)(1L << 20)).ToString("N0") + " MB";
            return Math.Ceiling(b / 1024.0).ToString("N0") + " KB";
        }
    }

    public class SearchResult
    {
        public string Query;
        public int Total;
        public FoundFile[] Items;
        public double Milliseconds;
    }

    public class FileIndex
    {
        const int BlockBits = 20, BlockSize = 1 << BlockBits;
        const int NoParent = -1;

        readonly List<byte[]> blocks = new List<byte[]>();
        int blockUsed = BlockSize;
        int[] parent = new int[1 << 16];        // index of the folder, or -1 for a root
        int[] start = new int[1 << 16];         // block number and place in it
        ushort[] length = new ushort[1 << 16];
        byte[] kind = new byte[1 << 16];        // 1 folder, 2 a drive or start folder, 4 not reachable from a root
        int count;
        readonly object gate = new object();

        public int Count { get { return Thread.VolatileRead(ref count); } }
        volatile int percent;
        public int Percent { get { return percent; } }          // -1: not known (folders are being walked)
        volatile bool ready;
        public bool Ready { get { return ready; } }
        volatile bool stop;
        public DateTime Built { get; private set; }
        public string Method { get; private set; }              // "C:\ file table; D:\ folders" (for the log)

        // ------------------------------------------------------------ building

        public static string[] FixedDrives()
        {
            var list = new List<string>();
            foreach (var d in DriveInfo.GetDrives()) { try { if (d.DriveType == DriveType.Fixed && d.IsReady) list.Add(d.RootDirectory.FullName); } catch { } }
            return list.ToArray();
        }

        public static FileIndex Start(string[] roots, bool fileTable)
        {
            var x = new FileIndex();
            var t = new Thread(() => { try { x.Build(roots, fileTable); } catch (Exception ex) { x.Method += " " + ex.Message; x.ready = true; } });
            t.IsBackground = true;
            t.Priority = ThreadPriority.BelowNormal;
            t.Start();
            return x;
        }

        public void Stop() { stop = true; }

        public void Build(string[] roots, bool fileTable)
        {
            var how = new List<string>();
            foreach (string root in roots)
            {
                if (stop) return;
                int from = count;
                bool table = false;
                if (fileTable && root.Length == 3 && IsNtfs(root))
                {
                    try { ReadFileTable(root); table = true; }
                    catch (Exception ex) { how.Add(root + " " + ex.Message); Truncate(from); }
                }
                if (!table) { percent = -1; Walk(root); }
                how.Add(root + (table ? " file table" : " folders"));
            }
            Method = string.Join("; ", how);
            Array.Resize(ref parent, count); Array.Resize(ref start, count); Array.Resize(ref length, count); Array.Resize(ref kind, count);
            Built = DateTime.Now;
            percent = 100;
            ready = true;
        }

        void Truncate(int n) { count = n; }      // the names stay in their blocks unused; only happens when a drive fails halfway

        int Add(byte[] utf8, int len, int parentIndex, byte k)
        {
            if (count == parent.Length)
            {
                int n = count * 2;
                Array.Resize(ref parent, n); Array.Resize(ref start, n); Array.Resize(ref length, n); Array.Resize(ref kind, n);
            }
            if (blockUsed + len > BlockSize)
            {
                if (blocks.Count == 2047) throw new InvalidOperationException("too many files");
                blocks.Add(new byte[BlockSize]); blockUsed = 0;
            }
            Buffer.BlockCopy(utf8, 0, blocks[blocks.Count - 1], blockUsed, len);
            start[count] = ((blocks.Count - 1) << BlockBits) | blockUsed;
            blockUsed += len;
            length[count] = (ushort)len; parent[count] = parentIndex; kind[count] = k;
            return count++;
        }
        int Add(string name, int parentIndex, byte k) { var b = Encoding.UTF8.GetBytes(name); return Add(b, b.Length, parentIndex, k); }

        // ---- the NTFS file table

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool DeviceIoControl(IntPtr h, uint code, byte[] input, int inputLen, byte[] output, int outputLen, out int got, IntPtr overlapped);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

        static bool IsNtfs(string root) { try { return new DriveInfo(root).DriveFormat == "NTFS"; } catch { return false; } }

        void ReadFileTable(string root)
        {
            IntPtr h = CreateFileW(@"\\.\" + root.Substring(0, 2), 0x80000000, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);   // read only
            if (h == new IntPtr(-1)) throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                int got;
                var vol = new byte[128];
                long records = 0;
                if (DeviceIoControl(h, 0x00090064, null, 0, vol, vol.Length, out got, IntPtr.Zero))      // FSCTL_GET_NTFS_VOLUME_DATA
                    records = BitConverter.ToInt64(vol, 56) / Math.Max(1, BitConverter.ToInt32(vol, 48));

                int first = count;
                var table = new FileTable(this, Add(root.TrimEnd('\\'), NoParent, 3));
                var input = new byte[24];
                BitConverter.GetBytes(long.MaxValue).CopyTo(input, 16);
                var buf = new byte[1 << 20];
                while (!stop)
                {
                    if (!DeviceIoControl(h, 0x000900B3, input, input.Length, buf, buf.Length, out got, IntPtr.Zero))   // FSCTL_ENUM_USN_DATA
                    {
                        int e = Marshal.GetLastWin32Error();
                        if (e == 38) break;             // ERROR_HANDLE_EOF: all read
                        throw new Win32Exception(e);
                    }
                    if (got < 8) break;
                    table.Parse(buf, got);
                    Buffer.BlockCopy(buf, 0, input, 0, 8);          // where the next part starts
                    if (records > 0) percent = (int)Math.Min(99, 100 * (BitConverter.ToInt64(buf, 0) & 0xFFFFFFFFFFFF) / records);
                }
                if (count - first < 2) throw new InvalidOperationException("the file table returned no files");
                table.Finish(first);
            }
            finally { CloseHandle(h); }
        }

        // turns the records into entries; a file can come before its folder, so folders are linked at the end
        internal class FileTable
        {
            readonly FileIndex x;
            int[] byRecord = new int[1 << 18];          // record number -> entry + 1
            readonly byte[] utf8 = new byte[1024];

            public FileTable(FileIndex index, int rootEntry) { x = index; Set(5, rootEntry); }      // record 5 is the root folder

            void Set(long record, int entry)
            {
                if (record >= byRecord.Length) Array.Resize(ref byRecord, (int)Math.Max(record + 1, byRecord.Length * 2L));
                byRecord[record] = entry + 1;
            }

            public void Parse(byte[] b, int got)
            {
                int p = 8;                              // the first 8 bytes say where the next part starts
                while (p + 60 <= got)
                {
                    int size = BitConverter.ToInt32(b, p);
                    if (size < 60 || p + size > got) break;
                    if (BitConverter.ToUInt16(b, p + 4) == 2)                       // USN_RECORD_V2
                    {
                        long record = BitConverter.ToInt64(b, p + 8) & 0xFFFFFFFFFFFF, folder = BitConverter.ToInt64(b, p + 16) & 0xFFFFFFFFFFFF;
                        int nameLen = BitConverter.ToUInt16(b, p + 56), nameAt = BitConverter.ToUInt16(b, p + 58);
                        if (record != 5 && record < int.MaxValue && folder < int.MaxValue && nameAt + nameLen <= size)
                        {
                            bool dir = (BitConverter.ToInt32(b, p + 52) & 0x10) != 0;
                            int len = Encoding.UTF8.GetBytes(Encoding.Unicode.GetString(b, p + nameAt, nameLen), 0, nameLen / 2, utf8, 0);
                            Set(record, x.Add(utf8, len, (int)folder, dir ? (byte)1 : (byte)0));     // the record number for now
                        }
                    }
                    p += size;
                }
            }

            public void Finish(int first)
            {
                for (int i = first; i < x.count; i++)
                {
                    if (x.parent[i] == NoParent) continue;
                    int e = x.parent[i] < byRecord.Length ? byRecord[x.parent[i]] : 0;
                    if (e == 0) { x.parent[i] = NoParent; x.kind[i] |= 4; } else x.parent[i] = e - 1;
                }
            }
        }

        // ---- folder by folder

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)]
        struct FIND
        {
            public uint Attributes;
            public long Created, Accessed, Written;
            public uint SizeHigh, SizeLow, R0, R1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string Short;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "FindFirstFileExW")]
        static extern IntPtr FindFirst(string path, int info, out FIND data, int search, IntPtr filter, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "FindNextFileW")]
        static extern bool FindNext(IntPtr h, out FIND data);
        [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr h);

        void Walk(string root)
        {
            string top = root.TrimEnd('\\');
            var todo = new Stack<KeyValuePair<int, string>>();
            todo.Push(new KeyValuePair<int, string>(Add(top, NoParent, 3), top));
            int working = 0;
            ThreadStart work = () =>
            {
                var found = new List<KeyValuePair<string, bool>>();
                while (true)
                {
                    KeyValuePair<int, string> dir;
                    lock (todo)
                    {
                        while (todo.Count == 0 && working > 0 && !stop) Monitor.Wait(todo, 200);
                        if (stop || todo.Count == 0) { Monitor.PulseAll(todo); return; }
                        dir = todo.Pop(); working++;
                    }
                    var next = new List<KeyValuePair<int, string>>();
                    try
                    {
                        found.Clear();
                        FIND d;
                        IntPtr h = FindFirst(@"\\?\" + dir.Value + @"\*", 1, out d, 0, IntPtr.Zero, 2);
                        if (h != new IntPtr(-1))
                        {
                            try
                            {
                                do
                                {
                                    if (d.Name == "." || d.Name == "..") continue;
                                    // a link is listed as a file is: shown, but not entered
                                    found.Add(new KeyValuePair<string, bool>(d.Name, (d.Attributes & 0x10) != 0));
                                    if ((d.Attributes & 0x410) == 0x10) next.Add(new KeyValuePair<int, string>(found.Count - 1, d.Name));
                                } while (FindNext(h, out d));
                            }
                            finally { FindClose(h); }
                        }
                        lock (gate)
                        {
                            int at = count;
                            foreach (var f in found) Add(f.Key, dir.Key, f.Value ? (byte)1 : (byte)0);
                            for (int i = 0; i < next.Count; i++) next[i] = new KeyValuePair<int, string>(at + next[i].Key, dir.Value + "\\" + next[i].Value);
                        }
                    }
                    catch { next.Clear(); }
                    lock (todo) { foreach (var n in next) todo.Push(n); working--; Monitor.PulseAll(todo); }
                }
            };
            var threads = new Thread[Math.Max(1, Math.Min(4, Environment.ProcessorCount / 2))];
            for (int i = 0; i < threads.Length; i++) { threads[i] = new Thread(work) { IsBackground = true, Priority = ThreadPriority.BelowNormal }; threads[i].Start(); }
            foreach (var t in threads) t.Join();
        }

        // ------------------------------------------------------------ searching

        // Upper and lower case are the same, and so are letters with and without marks: "istanbul" finds "\u0130stanbul",
        // "sarki" finds "\u015Eark\u0131". All four Turkish i letters count as one.
        static readonly char[] fold = MakeFold();
        static char[] MakeFold()
        {
            var t = new char[65536];
            for (int i = 0; i < t.Length; i++) t[i] = char.IsSurrogate((char)i) ? (char)i : char.ToLowerInvariant((char)i);
            for (int i = 0xC0; i < 0x250; i++)
            {
                string d = ((char)i).ToString().Normalize(NormalizationForm.FormD);
                if (d.Length > 1 && d[0] < 128) t[i] = char.ToLowerInvariant(d[0]);
            }
            t[0x130] = t[0x131] = t['I'] = 'i';
            return t;
        }
        public static string Fold(string s) { var c = s.ToCharArray(); for (int i = 0; i < c.Length; i++) c[i] = fold[c[i]]; return new string(c); }

        int Name(int i, char[] into)            // the folded name; returns its length
        {
            int s = start[i], n = Encoding.UTF8.GetChars(blocks[s >> BlockBits], s & (BlockSize - 1), length[i], into, 0);
            for (int k = 0; k < n; k++) into[k] = fold[into[k]];
            return n;
        }
        string Original(int i) { int s = start[i]; return Encoding.UTF8.GetString(blocks[s >> BlockBits], s & (BlockSize - 1), length[i]); }

        string FolderOf(int i)
        {
            var parts = new List<string>();
            for (int p = parent[i], guard = 0; p >= 0 && guard < 512; p = parent[p], guard++) parts.Add(Original(p));
            parts.Reverse();
            string f = string.Join("\\", parts);
            return f.Length == 2 ? f + "\\" : f;
        }

        static int IndexOf(char[] text, int len, string word)
        {
            char c = word[0];
            for (int i = 0, last = len - word.Length; i <= last; i++)
            {
                if (text[i] != c) continue;
                int k = 1;
                while (k < word.Length && text[i + k] == word[k]) k++;
                if (k == word.Length) return i;
            }
            return -1;
        }

        static bool Wild(char[] t, int len, string p)       // * any characters, ? one character; the whole name must match
        {
            int i = 0, j = 0, star = -1, mark = 0;
            while (i < len)
            {
                if (j < p.Length && (p[j] == '?' || (p[j] != '*' && p[j] == t[i]))) { i++; j++; }
                else if (j < p.Length && p[j] == '*') { star = j++; mark = i; }
                else if (star >= 0) { j = star + 1; i = ++mark; }
                else return false;
            }
            while (j < p.Length && p[j] == '*') j++;
            return j == p.Length;
        }

        // every word must be in the name; a word with \ is looked for in the whole path. Best matches first:
        // the exact name, then names that start with the first word, then a word inside that does, then the rest; short names first.
        public SearchResult Search(string query, int max) { return Search(query, max, () => false); }

        SearchResult Search(string query, int max, Func<bool> cancelled)
        {
            var clock = System.Diagnostics.Stopwatch.StartNew();
            var words = Fold(query ?? "").Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            var r = new SearchResult { Query = query, Items = new FoundFile[0] };
            if (!ready || words.Length == 0) return r;
            int n = count, parts = Math.Max(1, Math.Min(6, Environment.ProcessorCount - 1));
            var found = new List<ulong>[parts];
            System.Threading.Tasks.Parallel.For(0, parts, part =>
            {
                var mine = new List<ulong>();
                var text = new char[1024];
                for (int i = (int)((long)n * part / parts), end = (int)((long)n * (part + 1) / parts); i < end; i++)
                {
                    if ((i & 0xFFFF) == 0 && cancelled()) break;
                    if ((kind[i] & 6) != 0) continue;
                    int len = Name(i, text), firstAt = -1;
                    bool ok = true;
                    for (int w = 0; ok && w < words.Length; w++)
                    {
                        string word = words[w];
                        int at;
                        int slash = word.LastIndexOf('\\');
                        if (slash >= 0)         // folder\name: the last part starts the name, what is before it ends the folder
                        {
                            string tail = word.Substring(slash + 1);
                            at = tail.Length > 0 && (len < tail.Length || IndexOf(text, tail.Length, tail) != 0) ? -1
                                : Fold(FolderOf(i)).TrimEnd('\\').EndsWith(word.Substring(0, slash), StringComparison.Ordinal) ? 0 : -1;
                        }
                        else if (word.IndexOf('*') >= 0 || word.IndexOf('?') >= 0) at = Wild(text, len, word) ? 0 : -1;
                        else at = IndexOf(text, len, word);
                        ok = at >= 0;
                        if (w == 0) firstAt = at;
                    }
                    if (!ok) continue;
                    ulong rank = words.Length == 1 && len == words[0].Length ? 0UL : firstAt == 0 ? 1UL : firstAt > 0 && firstAt < len && !char.IsLetterOrDigit(text[firstAt - 1]) ? 2UL : 3UL;
                    mine.Add(rank << 60 | (ulong)Math.Min(len, 1023) << 40 | (uint)i);
                }
                found[part] = mine;
            });
            var all = new List<ulong>();
            foreach (var f in found) if (f != null) all.AddRange(f);
            if (cancelled()) return r;
            all.Sort();
            r.Total = all.Count;
            r.Items = new FoundFile[Math.Min(max, all.Count)];
            for (int k = 0; k < r.Items.Length; k++)
            {
                int i = (int)(all[k] & 0xFFFFFFFF);
                r.Items[k] = new FoundFile { Name = Original(i), Folder = FolderOf(i), IsFolder = (kind[i] & 1) != 0 };
            }
            r.Milliseconds = clock.Elapsed.TotalMilliseconds;
            return r;
        }

        // the newest question wins: an older one stops and its answer is dropped
        int asked;
        volatile SearchResult answer;
        public void Ask(string query, int max)
        {
            int mine = Interlocked.Increment(ref asked);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var r = Search(query, max, () => Thread.VolatileRead(ref asked) != mine);
                    if (Thread.VolatileRead(ref asked) == mine) answer = r;
                }
                catch { }
            });
        }
        public SearchResult Take() { var r = answer; answer = null; return r; }

        // tests: the same code that reads the file table, fed with made-up records
        public static FileIndex FromRecords(string root, byte[][] buffers)
        {
            var x = new FileIndex();
            var t = new FileTable(x, x.Add(root.TrimEnd('\\'), NoParent, 3));
            foreach (var b in buffers) t.Parse(b, b.Length);
            t.Finish(0);
            x.ready = true;
            return x;
        }
    }
}
