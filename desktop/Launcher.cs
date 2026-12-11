using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Threading;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using System.Collections.Generic;
using Microsoft.Win32;
using System.Text;
using System.Runtime.InteropServices;

/// The detailed battle runs inside the campaign window: the battle window becomes a child that fills it, follows its
/// size, and disappears with the battle.
static class Embed {
 delegate bool EnumProc(IntPtr h,IntPtr l);
 [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
 [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p,IntPtr l);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
 [DllImport("user32.dll")] static extern IntPtr SetParent(IntPtr child,IntPtr parent);
 [DllImport("user32.dll",EntryPoint="GetWindowLongPtrW")] static extern IntPtr GetLong(IntPtr h,int i);
 [DllImport("user32.dll",EntryPoint="SetWindowLongPtrW")] static extern IntPtr SetLong(IntPtr h,int i,IntPtr v);
 [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int w,int hh,uint flags);
 [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h,out Rect r);
 [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string title);
 [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h,ref Pt p);
 [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h,int cmd);
 [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
 struct Pt { public int X,Y; }
 struct Rect { public int L,T,R,B; }
 static IntPtr Find(Func<IntPtr,string,string,bool> match) {
  IntPtr found=IntPtr.Zero;
  EnumWindows((h,l)=>{
   if(!IsWindowVisible(h))return true;
   var t=new StringBuilder(256);var c=new StringBuilder(256);GetWindowText(h,t,256);GetClassName(h,c,256);
   if(match(h,c.ToString(),t.ToString())){found=h;return false;}
   return true;
  },IntPtr.Zero);
  return found;
 }
 public static void Run(int pid) {
  SetProcessDPIAware();
  Process game;try{game=Process.GetProcessById(pid);}catch{return;}
  IntPtr battle=IntPtr.Zero,host=Find((h,c,t)=>c=="Chrome_WidgetWin_1"&&t.StartsWith("MERIDIANO"));
  // The battle loads its pack before showing a window (or it is already inside the campaign window).
  for(int i=0;i<1200&&battle==IntPtr.Zero;i++) {
   if(game.HasExited)return;
   battle=Find((h,c,t)=>{uint p;GetWindowThreadProcessId(h,out p);return p==pid&&c=="Engine";});
   if(battle==IntPtr.Zero&&host!=IntPtr.Zero){IntPtr inner=FindWindowEx(host,IntPtr.Zero,"Engine",null);uint p=0;if(inner!=IntPtr.Zero)GetWindowThreadProcessId(inner,out p);if(p==pid)battle=inner;}
   if(battle==IntPtr.Zero)Thread.Sleep(100);
  }
  if(host==IntPtr.Zero)host=Find((h,c,t)=>c=="Chrome_WidgetWin_1"&&t.StartsWith("MERIDIANO"));
  if(battle==IntPtr.Zero)return;
  // The window was born off the screen: without the campaign window to sit on it must at least be where it can be seen.
  if(host==IntPtr.Zero){SetWindowPos(battle,IntPtr.Zero,80,60,1280,720,0x44u);return;}
  // The battle is an owned window laid over the campaign window's client area rather than a child window: a child
  // never gets real focus, so clicks were sometimes lost, the wheel went to the browser and keys stuck. An owned
  // window stays above its owner, minimises and closes with it and has no taskbar button of its own.
  const long POPUP=0x80000000L,CAPTION=0xC00000,FRAME=0x40000,SYSMENU=0x80000,MIN=0x20000,MAX=0x10000,MAXIMIZED=0x1000000,MINIMIZED=0x20000000,CHILD=0x40000000;
  long style=GetLong(battle,-16).ToInt64();
  style=(style&~(CHILD|CAPTION|FRAME|SYSMENU|MIN|MAX|MAXIMIZED|MINIMIZED))|POPUP;
  ShowWindow(battle,0);
  SetParent(battle,IntPtr.Zero); // in case an older helper had made it a child
  SetLong(battle,-16,new IntPtr(style));
  SetLong(battle,-20,new IntPtr(GetLong(battle,-20).ToInt64()&~0x40000L)); // no WS_EX_APPWINDOW: no taskbar button
  SetLong(battle,-8,host); // owner
  int x=int.MinValue,y=0,w=-1,hh=-1;
  while(!game.HasExited&&IsWindow(battle)&&IsWindow(host)) {
   Rect r;GetClientRect(host,out r);var o=new Pt();ClientToScreen(host,ref o);
   int nw=r.R-r.L,nh=r.B-r.T;
   if(nw>0&&nh>0&&(nw!=w||nh!=hh||o.X!=x||o.Y!=y)) {
    // 0x20 frame changed, 0x40 show, 0x04 keep z-order (owned windows stay above the owner anyway)
    bool first=w<0;
    SetWindowPos(battle,IntPtr.Zero,o.X,o.Y,nw,nh,first?0x60u:0x14u);
    if(first)SetForegroundWindow(battle);
    x=o.X;y=o.Y;w=nw;hh=nh;
   }
   Thread.Sleep(50);
  }
  // Closing the Meridiano window takes the battle window with it: a battle left without a window is ended (the
  // campaign records it as interrupted and keeps the saved game).
  if(!game.HasExited&&!IsWindow(battle)) { try{game.Kill();}catch{} }
  // The campaign window is gone but the battle is still there: it must not stay behind as an app of its own. It is
  // asked to close (it records the battle as interrupted), and ended if it does not.
  else if(!game.HasExited&&!IsWindow(host)) {
   PostMessage(battle,0x10,IntPtr.Zero,IntPtr.Zero);
   try{if(!game.WaitForExit(8000))game.Kill();}catch{}
  }
 }
}

static class Meridiano {
 [STAThread] static void Main(string[] args) {
  if(args.Length==2 && args[0]=="--embed") {Embed.Run(int.Parse(args[1]));return;}
  Application.EnableVisualStyles();
  if(args.Length==2 && args[0]=="--remove") {Remove(args[1]);return;}
  if(args.Length>=4 && args[0]=="--make-manifest") {Updater.MakeManifest(args[1],args[2],int.Parse(args[3]),args.Length>4?args[4]:null);return;}
  string root=AppDomain.CurrentDomain.BaseDirectory;
  try {
   if(args.Length>0 && args[0]=="--uninstall") { Uninstall(root); return; }
   // one app only: with Meridiano already open, opening it again brings that window forward (no second window,
   // no update in the middle of a game: the update waits for the next start)
   IntPtr open=Single.GameWindow();
   if(args.Length>0 && args[0]=="--update-only") { if(open==IntPtr.Zero) Updater.CheckAndApply(root); return; }
   if(open!=IntPtr.Zero) { Single.EnsureServer(root); Single.Front(open); return; }
   Updater.CheckAndApply(root);
   if(!Eula.Accepted(root)) return;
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

// End user licence: shown once (and again whenever its text changes) before the game opens; declining closes it.
static class Eula {
 public static bool Accepted(string root){
  string text=Path.Combine(root,"LICENCA.txt");
  if(!File.Exists(text))return true;
  string body=File.ReadAllText(text,Encoding.UTF8);
  string hash;
  using(var sha=System.Security.Cryptography.SHA256.Create())hash=BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(body))).Replace("-","");
  string mark=Path.Combine(root,"licenca-aceita.txt");
  if(File.Exists(mark)&&File.ReadAllText(mark).Trim()==hash)return true;
  bool ok=false;
  using(var form=new Form()){
   form.Text="Meridiano — Contrato de licença";form.ClientSize=new System.Drawing.Size(720,560);form.StartPosition=FormStartPosition.CenterScreen;
   form.FormBorderStyle=FormBorderStyle.FixedDialog;form.MaximizeBox=false;form.MinimizeBox=false;
   var intro=new Label();intro.SetBounds(16,12,688,22);intro.Text="Leia o contrato de licença. Para jogar, é preciso aceitá-lo.";form.Controls.Add(intro);
   var box=new TextBox();box.Multiline=true;box.ReadOnly=true;box.ScrollBars=ScrollBars.Vertical;box.WordWrap=true;box.SetBounds(16,40,688,460);
   box.Font=new System.Drawing.Font("Segoe UI",9.5f);box.Text=body.Replace("\r\n","\n").Replace("\n","\r\n");form.Controls.Add(box);
   var yes=new Button();yes.Text="Aceito";yes.SetBounds(496,514,100,32);yes.Click+=(a,b)=>{ok=true;form.Close();};form.Controls.Add(yes);
   var no=new Button();no.Text="Recusar";no.SetBounds(604,514,100,32);no.Click+=(a,b)=>form.Close();form.Controls.Add(no);
   form.AcceptButton=yes;form.CancelButton=no;
   form.Shown+=(a,b)=>{box.SelectionStart=0;box.SelectionLength=0;yes.Focus();};
   Application.Run(form);
  }
  if(ok){try{File.WriteAllText(mark,hash);}catch{}}
  return ok;
 }
}

// The open Meridiano window (Chrome app window titled after the game), its server, and bringing it forward.
static class Single {
 delegate bool EnumProc(IntPtr h,IntPtr l);
 [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p,IntPtr l);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
 [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h,int cmd);
 [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
 public static IntPtr GameWindow(){
  IntPtr found=IntPtr.Zero;
  EnumWindows((h,l)=>{ if(!IsWindowVisible(h)) return true; var s=new StringBuilder(256); GetWindowText(h,s,256); var t=s.ToString();
   if(t.StartsWith("MERIDIANO",StringComparison.Ordinal)&&!t.Contains("Instalador")) { found=h; return false; } return true; },IntPtr.Zero);
  return found;
 }
 public static void Front(IntPtr h){ if(IsIconic(h)) ShowWindow(h,9); SetForegroundWindow(h); }
 static bool Up(){ try { var r=(HttpWebRequest)WebRequest.Create("http://127.0.0.1:8766/status"); r.Timeout=1200; using(r.GetResponse()) return true; } catch { return false; } }
 /// The window may be open while its server died (an older updater shut it down): start it again.
 public static void EnsureServer(string root){
  if(Up()) return;
  var server=new ProcessStartInfo(Path.Combine(root,"runtime","node.exe"),"\""+Path.Combine(root,"desktop","server.mjs")+"\" --serve");
  server.WorkingDirectory=root;server.UseShellExecute=false;server.CreateNoWindow=true;
  Process.Start(server);
  for(int i=0;i<60&&!Up();i++) Thread.Sleep(250);
 }
}
