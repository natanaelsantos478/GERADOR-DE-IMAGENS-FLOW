// Atualização automática: compara o app instalado com update.json e baixa só os pedaços que mudaram.
// O mesmo código gera o manifesto na publicação (--make-manifest), então os cortes sempre coincidem.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public class Manifest { public int build { get; set; } public List<string> blobs { get; set; } public List<Entry> files { get; set; } }
public class Entry {
 public string path { get; set; } public long size { get; set; } public string sha256 { get; set; }
 public int blob { get; set; } public long offset { get; set; }
 public List<string> chunks { get; set; } // "tamanho:hash"
}

static class Updater {
 const string Feed = "https://github.com/natanaelsantos478/GERADOR-DE-IMAGENS-FLOW/releases/download/meridiano/";
 const long BlobLimit = 1900L * 1024 * 1024; // GitHub aceita até 2 GB por arquivo
 const int MinChunk = 64 * 1024, MaxChunk = 1024 * 1024;
 const ulong Mask = (1UL << 18) - 1; // pedaços de ~256 KB
 static readonly ulong[] Gear = MakeGear();

 static ulong[] MakeGear() {
  var table = new ulong[256]; ulong x = 0x9E3779B97F4A7C15UL;
  for (int i = 0; i < 256; i++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; table[i] = x; }
  return table;
 }
 static string Hex(byte[] hash) { return BitConverter.ToString(hash).Replace("-", "").ToLowerInvariant(); }
 static JavaScriptSerializer Json() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }
 static string FileHash(string file) { using (var sha = SHA256.Create()) using (var s = File.OpenRead(file)) return Hex(sha.ComputeHash(s)); }

 // Corta pelo conteúdo: inserir ou remover bytes não desloca os cortes seguintes.
 static void Split(string file, Action<long, int, string> chunk) {
  var buffer = new byte[MaxChunk]; var read = new byte[1 << 20]; int length = 0; long start = 0; ulong h = 0;
  using (var sha = SHA256.Create()) using (var s = File.OpenRead(file)) {
   int n;
   while ((n = s.Read(read, 0, read.Length)) > 0) for (int i = 0; i < n; i++) {
    buffer[length++] = read[i]; h = (h << 1) + Gear[read[i]];
    if (length == MaxChunk || (length >= MinChunk && (h & Mask) == 0)) {
     chunk(start, length, Hex(sha.ComputeHash(buffer, 0, length)).Substring(0, 32)); start += length; length = 0; h = 0;
    }
   }
   if (length > 0) chunk(start, length, Hex(sha.ComputeHash(buffer, 0, length)).Substring(0, 32));
  }
 }

 public static void MakeManifest(string payload, string output, int build) {
  payload = Path.GetFullPath(payload).TrimEnd('\\'); Directory.CreateDirectory(output);
  var manifest = new Manifest { build = build, blobs = new List<string>(), files = new List<Entry>() };
  FileStream blob = null;
  var files = Directory.GetFiles(payload, "*", SearchOption.AllDirectories); Array.Sort(files, StringComparer.Ordinal);
  foreach (var file in files) {
   var entry = new Entry { path = file.Substring(payload.Length + 1).Replace('\\', '/'), size = new FileInfo(file).Length, sha256 = FileHash(file), chunks = new List<string>() };
   if (entry.path == "install-manifest.json" || entry.path == "installed.json") continue;
   if (blob == null || blob.Length + entry.size > BlobLimit) {
    if (blob != null) blob.Dispose();
    var name = "meridiano-" + build + "-" + (manifest.blobs.Count + 1) + ".bin"; manifest.blobs.Add(name);
    blob = File.Create(Path.Combine(output, name));
   }
   entry.blob = manifest.blobs.Count - 1; entry.offset = blob.Length;
   Split(file, (at, len, hash) => entry.chunks.Add(len + ":" + hash));
   using (var s = File.OpenRead(file)) s.CopyTo(blob);
   manifest.files.Add(entry);
  }
  if (blob != null) blob.Dispose();
  File.WriteAllText(Path.Combine(output, "update.json"), Json().Serialize(manifest), new UTF8Encoding(false));
 }

 static string Safe(string root, string relative) {
  var full = Path.GetFullPath(Path.Combine(root, relative.Replace('/', '\\')));
  if (!full.StartsWith(Path.GetFullPath(root).TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) throw new Exception("Caminho inválido na atualização");
  return full;
 }
 static HttpWebRequest Request(string url) {
  var r = (HttpWebRequest)WebRequest.Create(url); r.UserAgent = "Meridiano"; r.Timeout = 15000; r.ReadWriteTimeout = 60000; return r;
 }
 static string Download(string url, int timeout) {
  var r = Request(url); r.Timeout = timeout;
  using (var response = r.GetResponse()) using (var s = new StreamReader(response.GetResponseStream(), Encoding.UTF8)) return s.ReadToEnd();
 }
 static void Fetch(string url, long from, long count, Stream output, Action<long> progress) {
  var r = Request(url); r.AddRange(from, from + count - 1);
  using (var response = (HttpWebResponse)r.GetResponse()) {
   if (response.StatusCode != HttpStatusCode.PartialContent) throw new Exception("O servidor não enviou o trecho pedido");
   using (var s = response.GetResponseStream()) {
    var buffer = new byte[81920]; long left = count;
    while (left > 0) {
     int n = s.Read(buffer, 0, (int)Math.Min(buffer.Length, left));
     if (n <= 0) throw new Exception("Download interrompido");
     output.Write(buffer, 0, n); left -= n; progress(n);
    }
   }
  }
 }

 // Monta o arquivo novo reaproveitando os pedaços que já existem no arquivo instalado.
 static void Rebuild(string feed, Manifest m, Entry e, string current, string target, Action<long> progress) {
  var local = new Dictionary<string, long>();
  if (File.Exists(current)) Split(current, (at, len, hash) => local[len + ":" + hash] = at);
  Directory.CreateDirectory(Path.GetDirectoryName(target));
  using (var output = File.Create(target))
  using (var old = File.Exists(current) ? File.OpenRead(current) : null) {
   long position = 0, from = 0, pending = 0;
   Action flush = () => { if (pending > 0) Fetch(feed + m.blobs[e.blob], e.offset + from, pending, output, progress); pending = 0; };
   foreach (var chunk in e.chunks) {
    int len = int.Parse(chunk.Substring(0, chunk.IndexOf(':'))); long at;
    if (local.TryGetValue(chunk, out at)) {
     flush(); var data = new byte[len]; old.Position = at; int done = 0;
     while (done < len) { int n = old.Read(data, done, len - done); if (n <= 0) throw new Exception("Arquivo local incompleto"); done += n; }
     output.Write(data, 0, len); progress(len);
    } else { if (pending == 0) from = position; pending += len; }
    position += len;
   }
   flush();
  }
  if (FileHash(target) != e.sha256) throw new Exception("Falha de integridade em " + e.path);
 }

 // Troca os arquivos só depois que todos foram baixados; se algo falhar, devolve os anteriores.
 static void Swap(string root, string staging, List<Entry> changed, List<string> removed) {
  var moved = new List<string>(); var added = new List<string>();
  try {
   foreach (var e in changed) {
    var target = Safe(root, e.path); Directory.CreateDirectory(Path.GetDirectoryName(target));
    if (File.Exists(target)) { if (File.Exists(target + ".old")) File.Delete(target + ".old"); File.Move(target, target + ".old"); moved.Add(target); }
    File.Move(Safe(staging, e.path), target); added.Add(target);
   }
  } catch {
   foreach (var file in added) File.Delete(file);
   foreach (var file in moved) File.Move(file + ".old", file);
   throw;
  }
  foreach (var path in removed) { var file = Safe(root, path); if (File.Exists(file)) File.Delete(file); }
  // O executável em uso não pode ser apagado agora; some na próxima abertura.
  foreach (var file in moved) { try { File.Delete(file + ".old"); } catch (IOException) { } catch (UnauthorizedAccessException) { } }
 }

 static bool StopService(string root) {
  try {
   using (var client = new WebClient()) {
    var status = Json().Deserialize<Dictionary<string, object>>(client.DownloadString("http://127.0.0.1:8766/status"));
    if (!String.Equals(Convert.ToString(status["installation"]).TrimEnd('\\'), root.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return true;
    client.Headers.Add("X-Meridiano-Token", Convert.ToString(status["token"]));
    client.Headers.Add("Content-Type", "application/json");
    try { client.UploadString("http://127.0.0.1:8766/shutdown", "POST", "{}"); } catch (WebException) { return false; } // batalha aberta
    Thread.Sleep(1500);
   }
  } catch (WebException) { }
  return true;
 }

 static void Apply(string feed, string root, Manifest remote, Manifest installed, Action<string, int> report) {
  var known = new Dictionary<string, string>();
  if (installed != null) foreach (var e in installed.files) known[e.path] = e.sha256;
  var changed = new List<Entry>(); var wanted = new HashSet<string>(); long total = 0;
  report("Conferindo arquivos…", 0);
  foreach (var e in remote.files) {
   wanted.Add(e.path); var file = Safe(root, e.path); string hash;
   bool same = File.Exists(file) && new FileInfo(file).Length == e.size && (known.TryGetValue(e.path, out hash) ? hash : FileHash(file)) == e.sha256;
   if (!same) { changed.Add(e); total += e.size; }
  }
  var staging = Path.Combine(root, ".update");
  if (Directory.Exists(staging)) Directory.Delete(staging, true);
  long done = 0; int last = -1;
  foreach (var e in changed) Rebuild(feed, remote, e, Safe(root, e.path), Safe(staging, e.path), n => {
   done += n; int percent = (int)(done * 100 / Math.Max(1, total));
   if (percent != last) { last = percent; report("Atualizando o Meridiano… " + percent + "%", percent); }
  });
  var removed = new List<string>();
  foreach (var path in known.Keys) if (!wanted.Contains(path)) removed.Add(path);
  Swap(root, staging, changed, removed);
  if (Directory.Exists(staging)) Directory.Delete(staging, true);
  File.WriteAllText(Path.Combine(root, "installed.json"), Json().Serialize(remote), new UTF8Encoding(false));
 }

 // Sem internet ou sem versão publicada, o jogo abre como está.
 public static void CheckAndApply(string root) {
  root = Path.GetFullPath(root).TrimEnd('\\');
  var feed = Environment.GetEnvironmentVariable("MERIDIANO_UPDATE_URL") ?? Feed;
  Manifest remote, installed = null;
  try {
   ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; // TLS 1.2
   remote = Json().Deserialize<Manifest>(Download(feed + "update.json", 5000));
   var local = Path.Combine(root, "installed.json");
   if (File.Exists(local)) installed = Json().Deserialize<Manifest>(File.ReadAllText(local, Encoding.UTF8));
  } catch (Exception) { return; }
  if (remote == null || remote.files == null || (installed != null && remote.build <= installed.build)) return;
  if (!StopService(root)) return;

  Exception failure = null;
  using (var form = new Form()) {
   form.Text = "Meridiano"; form.ClientSize = new Size(440, 96); form.StartPosition = FormStartPosition.CenterScreen;
   form.FormBorderStyle = FormBorderStyle.FixedDialog; form.MaximizeBox = false; form.ControlBox = false;
   var label = new Label(); label.SetBounds(20, 16, 400, 24); var bar = new ProgressBar(); bar.SetBounds(20, 52, 400, 22);
   form.Controls.Add(label); form.Controls.Add(bar);
   form.Shown += (s, a) => new Thread(() => {
    try { Apply(feed, root, remote, installed, (text, percent) => form.BeginInvoke((Action)(() => { label.Text = text; bar.Value = Math.Min(100, percent); }))); }
    catch (Exception e) { failure = e; }
    form.BeginInvoke((Action)(() => form.Close()));
   }) { IsBackground = true }.Start();
   Application.Run(form);
  }
  if (failure != null) MessageBox.Show("A atualização não foi concluída; o jogo vai abrir na versão atual.\r\n" + failure.Message, "Meridiano", MessageBoxButtons.OK, MessageBoxIcon.Warning);
 }
}
