using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Windows.Forms;
using Microsoft.Win32;

class InstallForm:Form {
 Label info=new Label();ProgressBar progress=new ProgressBar();Button install=new Button();CheckBox open=new CheckBox();
 string target=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Programs","Meridiano");
 bool silent;
 bool completed;
 public InstallForm(bool quiet){
  silent=quiet;Text="Instalar Meridiano — Comando Global";Width=600;Height=270;StartPosition=FormStartPosition.CenterScreen;FormBorderStyle=FormBorderStyle.FixedDialog;MaximizeBox=false;
  info.SetBounds(24,24,540,72);info.Text="Meridiano — Comando Global\r\nCampanha estratégica e batalha detalhada.\r\nDestino: "+target;Controls.Add(info);
  progress.SetBounds(24,112,540,24);Controls.Add(progress);
  open.SetBounds(24,152,360,24);open.Text="Abrir o jogo depois de instalar";open.Checked=!quiet;Controls.Add(open);
  install.SetBounds(414,184,150,32);install.Text="Instalar";install.Click+=(s,e)=>{if(completed)Close();else BeginInstall();};Controls.Add(install);
  if(quiet)Shown+=(s,e)=>BeginInstall();
 }
 void BeginInstall(){
  install.Enabled=false;
  var worker=new BackgroundWorker();worker.WorkerReportsProgress=true;
  worker.ProgressChanged+=(s,e)=>{progress.Value=e.ProgressPercentage;info.Text="Instalando Meridiano… "+e.ProgressPercentage+"%\r\n"+target;};
  worker.DoWork+=(s,e)=>Extract(worker);
  worker.RunWorkerCompleted+=(s,e)=>{
   if(e.Error!=null){info.Text="Não foi possível instalar: "+e.Error.Message;install.Enabled=true;if(silent)Environment.Exit(1);return;}
   info.Text="Meridiano instalado.\r\nUse o atalho Meridiano na área de trabalho.";
   completed=true;install.Text="Concluir";install.Enabled=true;
   if(open.Checked)Process.Start(Path.Combine(target,"Meridiano.exe"));
   if(silent)Close();
  };
  worker.RunWorkerAsync();
 }
 void Extract(BackgroundWorker worker){
  string executable=Assembly.GetExecutingAssembly().Location;
  using(var file=File.OpenRead(executable)){
   if(file.Length<16)throw new Exception("Instalador incompleto");
   file.Seek(-16,SeekOrigin.End);var reader=new BinaryReader(file);long offset=reader.ReadInt64();long expected=reader.ReadInt64();
   if(offset<1||expected!=file.Length-offset-16)throw new Exception("Pacote do instalador inválido");
   using(var section=new OffsetStream(file,offset,expected))
   using(var zip=new ZipArchive(section,ZipArchiveMode.Read)){
    Directory.CreateDirectory(target);
    string marker=Path.Combine(target,".meridiano-install");
    if(Directory.GetFileSystemEntries(target).Length>0&&!File.Exists(marker))throw new Exception("O destino contém arquivos de outro projeto. Escolha outra instalação.");
    // Keep one fixed backup of the source/configuration files replaced by an update.
    string backup=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Meridiano_BACKUP.zip");
    if(File.Exists(marker)){
     using(var backupFile=File.Open(backup,FileMode.Create,FileAccess.ReadWrite))
     using(var previous=new ZipArchive(backupFile,ZipArchiveMode.Create)){
      foreach(var entry in zip.Entries){
       string existing=SafePath(entry.FullName);
       if(File.Exists(existing))
        previous.CreateEntryFromFile(existing,entry.FullName,CompressionLevel.Optimal);
      }
     }
    }
    int done=0;
    foreach(var entry in zip.Entries){
     string destination=SafePath(entry.FullName);
     Directory.CreateDirectory(Path.GetDirectoryName(destination));
     if(!entry.FullName.EndsWith("/")){using(var source=entry.Open())using(var output=File.Create(destination))source.CopyTo(output);}
     done++;if(done%10==0)worker.ReportProgress(done*100/zip.Entries.Count);
    }
    File.WriteAllText(marker,"Meridiano 0.2.0 — revisão 001",Encoding.UTF8);
    MakeShortcut(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),"Meridiano.lnk"));
    string programs=Environment.GetFolderPath(Environment.SpecialFolder.Programs);
    MakeShortcut(Path.Combine(programs,"Meridiano.lnk"));
    using(var key=Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\MeridianoGame")){
     key.SetValue("DisplayName","Meridiano — Comando Global");key.SetValue("DisplayVersion","0.2.0");key.SetValue("Publisher","Meridiano");
     key.SetValue("InstallLocation",target);key.SetValue("DisplayIcon",Path.Combine(target,"Meridiano.exe"));
     key.SetValue("UninstallString","\""+Path.Combine(target,"Meridiano.exe")+"\" --uninstall");
    }
    worker.ReportProgress(100);
   }
  }
 }
 string SafePath(string relative){
  string destination=Path.GetFullPath(Path.Combine(target,relative.Replace('/',Path.DirectorySeparatorChar)));
  if(!destination.StartsWith(Path.GetFullPath(target)+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase))throw new Exception("Caminho inválido no pacote");
  return destination;
 }
 void MakeShortcut(string destination){
  Type type=Type.GetTypeFromProgID("WScript.Shell");dynamic shell=Activator.CreateInstance(type);
  dynamic shortcut=shell.CreateShortcut(destination);shortcut.TargetPath=Path.Combine(target,"Meridiano.exe");shortcut.WorkingDirectory=target;shortcut.Description="Meridiano — Comando Global";shortcut.Save();
 }
 [STAThread] static void Main(string[] args){Application.EnableVisualStyles();Application.Run(new InstallForm(args.Length>0&&args[0]=="/quiet"));}
}
class OffsetStream:Stream {
 readonly Stream source;readonly long start,length;long position;
 public OffsetStream(Stream s,long offset,long size){source=s;start=offset;length=size;position=0;}
 public override bool CanRead{get{return true;}}public override bool CanSeek{get{return true;}}public override bool CanWrite{get{return false;}}
 public override long Length{get{return length;}}public override long Position{get{return position;}set{Seek(value,SeekOrigin.Begin);}}
 public override int Read(byte[] buffer,int offset,int count){source.Position=start+position;int n=source.Read(buffer,offset,(int)Math.Min(count,length-position));position+=n;return n;}
 public override long Seek(long offset,SeekOrigin origin){position=origin==SeekOrigin.Begin?offset:origin==SeekOrigin.Current?position+offset:length+offset;return position;}
 public override void Flush(){}public override void SetLength(long value){throw new NotSupportedException();}public override void Write(byte[] buffer,int offset,int count){throw new NotSupportedException();}
}

