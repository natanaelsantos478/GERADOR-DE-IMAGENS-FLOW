using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Threading;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using System.Collections.Generic;
using Microsoft.Win32;

static class Meridiano {
 [STAThread] static void Main(string[] args) {
  Application.EnableVisualStyles();
  if(args.Length==2 && args[0]=="--remove") {Remove(args[1]);return;}
  if(args.Length==4 && args[0]=="--make-manifest") {Updater.MakeManifest(args[1],args[2],int.Parse(args[3]));return;}
  string root=AppDomain.CurrentDomain.BaseDirectory;
  try {
   if(args.Length>0 && args[0]=="--uninstall") { Uninstall(root); return; }
   if(args.Length>0 && args[0]=="--update-only") { Updater.CheckAndApply(root); return; }
   Updater.CheckAndApply(root);
   bool ready=false;
   try { var request=(HttpWebRequest)WebRequest.Create("http://127.0.0.1:8766/status"); request.Timeout=1200; using(var response=request.GetResponse()) ready=true; } catch {}
   if(!ready) {
    var server=new ProcessStartInfo(Path.Combine(root,"runtime","node.exe"),"\""+Path.Combine(root,"desktop","server.mjs")+"\" --serve");
    server.WorkingDirectory=root;server.UseShellExecute=false;server.CreateNoWindow=true;
    Process.Start(server);
    for(int i=0;i<60;i++){Thread.Sleep(250);try{var request=(HttpWebRequest)WebRequest.Create("http://127.0.0.1:8766/status");request.Timeout=1000;using(var response=request.GetResponse())ready=true;}catch{}if(ready)break;}
   }
   if(!ready)throw new Exception("O serviço local não iniciou. Verifique se outra versão do Meridiano está aberta.");
   string url="http://127.0.0.1:5173/"+(args.Length>0&&args[0]=="--test"?"?scenario=combined-arms":"");
   string chrome=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Google","Chrome","Application","chrome.exe");
   if(!File.Exists(chrome))chrome=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),"Google","Chrome","Application","chrome.exe");
   if(File.Exists(chrome))Process.Start(new ProcessStartInfo(chrome,"--app=\""+url+"\" --new-window"){UseShellExecute=true});
   else Process.Start(new ProcessStartInfo(url){UseShellExecute=true});
  }catch(Exception error){MessageBox.Show(error.Message,"Meridiano",MessageBoxButtons.OK,MessageBoxIcon.Error);}
 }
 static void Uninstall(string root) {
  if(MessageBox.Show("Remover o aplicativo Meridiano? As partidas e os dados pessoais serão preservados.","Meridiano",MessageBoxButtons.YesNo,MessageBoxIcon.Question)!=DialogResult.Yes)return;
  // Run a separate copy, so Windows can release the installed executable before removal.
  string helper=Path.Combine(Path.GetTempPath(),"MeridianoUninstall.exe");
  File.Copy(System.Reflection.Assembly.GetExecutingAssembly().Location,helper,true);
  var info=new ProcessStartInfo(helper,"--remove \""+root.TrimEnd(Path.DirectorySeparatorChar)+"\""){UseShellExecute=false,CreateNoWindow=true};
  Process.Start(info);
 }
 static void Remove(string root) {
  try {
   string expected=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Programs","Meridiano");
   if(!String.Equals(Path.GetFullPath(root),Path.GetFullPath(expected),StringComparison.OrdinalIgnoreCase)||!File.Exists(Path.Combine(root,".meridiano-install")))throw new Exception("Destino de remoção inválido.");
   bool serviceFound=false;
   try {
    using(var client=new WebClient()) {
     var status=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(client.DownloadString("http://127.0.0.1:8766/status"));
     if(String.Equals(Convert.ToString(status["installation"]),root,StringComparison.OrdinalIgnoreCase)) {
      serviceFound=true;
      client.Headers.Add("X-Meridiano-Token",Convert.ToString(status["token"]));
      client.Headers.Add("Content-Type","application/json");client.UploadString("http://127.0.0.1:8766/shutdown","POST","{}");
     }
    }
   } catch(WebException) { if(serviceFound)throw new Exception("Feche a batalha detalhada antes de desinstalar."); }
   Thread.Sleep(1500);
   Directory.Delete(root,true);
   foreach(var folder in new[]{Environment.SpecialFolder.DesktopDirectory,Environment.SpecialFolder.Programs}) {
    string link=Path.Combine(Environment.GetFolderPath(folder),"Meridiano.lnk");if(File.Exists(link))File.Delete(link);
   }
   Registry.CurrentUser.DeleteSubKeyTree(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\MeridianoGame",false);
   MessageBox.Show("Aplicativo removido. As partidas foram preservadas.","Meridiano");
  } catch(Exception error) { MessageBox.Show(error.Message,"Meridiano",MessageBoxButtons.OK,MessageBoxIcon.Error); }
 }

}

