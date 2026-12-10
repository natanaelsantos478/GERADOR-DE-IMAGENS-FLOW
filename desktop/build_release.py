"""Build the Windows installer using existing Node, Python, Godot and .NET runtimes.
Intermediate bundles stay in the system temporary directory, never in Documents/Codex.
"""
import argparse, importlib.metadata as metadata, importlib.util, json, os, shutil, struct, subprocess, sys, tempfile, time, zipfile
from pathlib import Path
from packaging.requirements import Requirement

ROOT=Path(__file__).resolve().parents[1]
BUILD=Path(tempfile.gettempdir())/"MeridianoBuild"
PAYLOAD=BUILD/"app"
CSC=Path(os.environ["WINDIR"])/"Microsoft.NET"/"Framework64"/"v4.0.30319"/"csc.exe"
def copy(source,target):
    target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(source,target)
def copytree(source,target,skip=()):
    shutil.copytree(source,target,dirs_exist_ok=True,ignore=shutil.ignore_patterns("__pycache__","*.pyc",*skip))
def run(args, log=None):
    print("RUN",args[0],args[1:3],flush=True)
    if log:
        with log.open("w",encoding="utf-8") as out:
            result=subprocess.run(args,cwd=ROOT,stdout=out,stderr=subprocess.STDOUT)
        if result.returncode:
            print(log.read_text(encoding="utf-8",errors="replace")[-8000:])
            raise RuntimeError("Build failed: "+str(log))
    else: subprocess.run(args,cwd=ROOT,check=True)
def package_python():
    target=PAYLOAD/"runtime"/"python"
    base=Path(sys.base_prefix)
    for p in base.iterdir():
        if p.is_file() and p.suffix.lower() in (".exe",".dll",".zip"):copy(p,target/p.name)
    copytree(base/"DLLs",target/"DLLs",("*.pdb","*.lib"))
    copytree(base/"Lib",target/"Lib",("site-packages","test","tests","idlelib","tkinter","turtledemo","ensurepip","venv","__phello__"))
    packages=["numpy","Pillow","certifi","truststore","overturemaps"]
    included=set()
    while packages:
        name=packages.pop()
        distribution=metadata.distribution(name)
        canonical=distribution.metadata["Name"].lower().replace("_","-")
        if canonical in included:continue
        included.add(canonical)
        for requirement in distribution.requires or []:
            spec=Requirement(requirement)
            if spec.marker is None or spec.marker.evaluate({"extra":""}):packages.append(spec.name)
        for rel in distribution.files or []:
            if ".." in rel.parts or "__pycache__" in rel.parts or rel.suffix in (".pyc",".pdb",".lib"):continue
            source=Path(distribution.locate_file(rel))
            if source.is_file():copy(source,target/"Lib"/"site-packages"/rel)
    (target/"python314._pth").write_text("python314.zip\n.\nDLLs\nLib\nLib/site-packages\n../../tools/godot\nimport site\n",encoding="ascii")
    print("PYTHON PACKAGES",sorted(included),flush=True)
def compile_csharp(source,target,installer=False,extra=()):
    refs=["System.dll","System.Core.dll","System.Windows.Forms.dll","System.Drawing.dll"]
    if installer:refs+=["System.IO.Compression.dll","System.IO.Compression.FileSystem.dll","Microsoft.CSharp.dll"]
    else:refs+=["System.Web.Extensions.dll"]
    sources=[BUILD/p.name for p in (source,*extra)]
    for original,short in zip((source,*extra),sources):copy(original,short)
    run([str(CSC),"/nologo","/target:winexe","/platform:x64","/optimize+","/out:"+str(target),"/codepage:65001",*["/reference:"+r for r in refs],*map(str,sources)])
def main():
    parser=argparse.ArgumentParser();parser.add_argument("--output",type=Path,required=True);parser.add_argument("--skip-pack",action="store_true")
    args=parser.parse_args()
    BUILD.mkdir(exist_ok=True)
    shutil.rmtree(PAYLOAD,ignore_errors=True)  # sem sobras de montagens anteriores
    PAYLOAD.mkdir()
    node=shutil.which("node")
    godot=Path(os.environ["LOCALAPPDATA"])/"Programs"/"Godot"/"Godot_v4.7.2-stable_win64_console.exe"
    run([node,"node_modules/typescript/bin/tsc","--noEmit"])
    run([node,"node_modules/vite/bin/vite.js","build","--outDir",str(BUILD/"web-dist")],BUILD/"web-build.log")
    if not args.skip_pack:
        run([str(godot),"--headless","--path",str(ROOT/"godot"),"--export-pack","Windows Desktop",str(BUILD/"Meridiano.pck")],BUILD/"godot-export.log")
        log=(BUILD/"godot-export.log").read_text(encoding="utf-8",errors="replace")
        if "SCRIPT ERROR:" in log or "Failed to" in log:raise RuntimeError("Godot export contains script or resource errors")
    copytree(BUILD/"web-dist",PAYLOAD/"dist")
    copy(ROOT/"desktop"/"server.mjs",PAYLOAD/"desktop"/"server.mjs")
    copy(ROOT/"desktop"/"LICENCA.txt",PAYLOAD/"LICENCA.txt")  # end user licence, accepted at first launch (Launcher.cs)
    for pattern in ("*.py", "*.mjs"):
        for p in (ROOT/"tools"/"godot").glob(pattern):copy(p,PAYLOAD/"tools"/"godot"/p.name)
    # O gerador de mapas lê as cores do chão direto destes PNG (fora do PCK).
    for p in (ROOT/"godot"/"assets"/"ground").glob("*_alb_ht.png"):copy(p,PAYLOAD/"godot"/"assets"/"ground"/p.name)
    for name in ("@mapbox/vector-tile", "@mapbox/point-geometry", "pbf"):
        copytree(ROOT/"node_modules"/name,PAYLOAD/"node_modules"/name)
    package_python()
    copy(Path(node),PAYLOAD/"runtime"/"node.exe")
    copy(godot.with_name("Godot_v4.7.2-stable_win64.exe"),PAYLOAD/"runtime"/"Godot.exe")
    copy(BUILD/"Meridiano.pck",PAYLOAD/"runtime"/"Meridiano.pck")
    for dll in (ROOT/"godot"/"addons"/"terrain_3d"/"bin").glob("*windows*x86_64.dll"):
        copy(dll,PAYLOAD/"runtime"/"addons"/"terrain_3d"/"bin"/dll.name)
    compile_csharp(ROOT/"desktop"/"Launcher.cs",PAYLOAD/"Meridiano.exe",extra=(ROOT/"desktop"/"Updater.cs",))
    # A fresh install knows which build it is: without this the first launch would "update" it to whatever older build
    # the release feed still has. Same numbering as publish_update.py (minutes since 1970).
    (PAYLOAD/"installed.json").write_text(json.dumps({"build":int(time.time()//60),"blobs":[],"files":[]}),encoding="utf-8")
    manifest={"product":"Meridiano","version":"0.2.0","revision":"001","node":subprocess.check_output([node,"--version"],text=True).strip(),"python":sys.version.split()[0],"godot":"4.7.2-stable","files":[]}
    manifest["files"]=[str(p.relative_to(PAYLOAD)).replace(os.sep,"/") for p in PAYLOAD.rglob("*") if p.is_file()]
    (PAYLOAD/"install-manifest.json").write_text(json.dumps(manifest,ensure_ascii=False,indent=1),encoding="utf-8")
    archive=BUILD/"payload.zip"
    with zipfile.ZipFile(archive,"w",zipfile.ZIP_DEFLATED,compresslevel=5,allowZip64=True) as z:
        files=[p for p in PAYLOAD.rglob("*") if p.is_file()]
        for i,p in enumerate(files):
            z.write(p,str(p.relative_to(PAYLOAD)))
            if i%250==0:print("PACK",i,len(files),flush=True)
    installer=BUILD/"Installer.exe"
    compile_csharp(ROOT/"desktop"/"Installer.cs",installer,True)
    args.output.parent.mkdir(parents=True,exist_ok=True)
    # The exact installer path is retained for future revisions; one fixed backup is sufficient.
    if args.output.exists():shutil.copy2(args.output,args.output.with_name(args.output.stem+"_BACKUP"+args.output.suffix))
    with args.output.open("wb") as output:
        with installer.open("rb") as source:shutil.copyfileobj(source,output)
        offset=output.tell()
        with archive.open("rb") as source:shutil.copyfileobj(source,output)
        output.write(struct.pack("<qq",offset,archive.stat().st_size))
    with zipfile.ZipFile(args.output) as z:
        corrupt=z.testzip()
        if corrupt:raise RuntimeError("Corrupt entry: "+corrupt)
    print("INSTALLER",args.output,args.output.stat().st_size,flush=True)
if __name__=="__main__":main()

