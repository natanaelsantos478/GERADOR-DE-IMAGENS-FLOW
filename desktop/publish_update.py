"""Monta o app e publica a atualização que o Meridiano instalado baixa sozinho.

  python desktop/publish_update.py                         # monta e prepara em %TEMP%/MeridianoBuild/update
  python desktop/publish_update.py --publish               # também envia para a Release 'meridiano' do GitHub
  python desktop/publish_update.py --publish --skip-build  # publica o app já montado em %TEMP%/MeridianoBuild/app

Só sobem os pedaços (~256 KB) que ainda não existem na Release: uma versão nova costuma enviar poucos MB.
"""
import argparse, json, shutil, subprocess, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = Path(tempfile.gettempdir()) / "MeridianoBuild"
OUT = BUILD / "update"
TAG = "meridiano"


def gh(*args, check=True):
    return subprocess.run(["gh", *args], cwd=ROOT, check=check, capture_output=True, text=True)


def blobs_of(path):
    return set(json.loads(path.read_text(encoding="utf-8"))["blobs"]) if path.exists() else set()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--publish", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()

    if not args.skip_build:
        subprocess.run(["python", str(ROOT / "desktop" / "build_release.py"),
                        "--output", str(BUILD / "Meridiano_Instalador.exe")], check=True)
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    prev = BUILD / "update-prev"
    shutil.rmtree(prev, ignore_errors=True)
    prev.mkdir()
    # O índice publicado diz onde cada pedaço já está; sem ele (1ª vez) vale o update.json do formato antigo.
    if gh("release", "view", TAG, check=False).returncode:
        gh("release", "create", TAG, "--title", "Meridiano (atualização automática)",
           "--notes", "Arquivos usados pelo app para se atualizar.", "--target", "backup/completo-2026-12-04")
    for name in ("update2.json", "update.json"):
        gh("release", "download", TAG, "-p", name, "-D", str(prev), "--clobber", check=False)
    previous = prev / "update2.json" if (prev / "update2.json").exists() else prev / "update.json"
    build = int(time.time() // 60)  # minutos desde 1970: só precisa crescer a cada publicação
    cmd = [str(BUILD / "app" / "Meridiano.exe"), "--make-manifest", str(BUILD / "app"), str(OUT), str(build)]
    if previous.exists():
        cmd.append(str(previous))
    subprocess.run(cmd, check=True)
    manifest = json.loads((OUT / "update2.json").read_text(encoding="utf-8"))
    fresh = sorted(p.name for p in OUT.glob("*.bin"))
    size = sum((OUT / n).stat().st_size for n in fresh)
    print("VERSAO", build, "arquivos", len(manifest["files"]), "novos", fresh, round(size / 2**20), "MB", flush=True)
    if not args.publish:
        return

    # Os pacotes sobem antes do índice, para o app nunca ver uma versão incompleta.
    for name in fresh:
        gh("release", "upload", TAG, str(OUT / name), "--clobber")
    gh("release", "upload", TAG, str(OUT / "update2.json"), "--clobber")
    # Fica o que o índice novo, o anterior (quem está no meio de uma atualização) e o update.json antigo usam.
    keep = set(manifest["blobs"]) | blobs_of(prev / "update2.json") | blobs_of(prev / "update.json")
    for asset in json.loads(gh("release", "view", TAG, "--json", "assets").stdout)["assets"]:
        if asset["name"].endswith(".bin") and asset["name"] not in keep:
            gh("release", "delete-asset", TAG, asset["name"], "--yes")
    print("PUBLICADO", build, flush=True)


if __name__ == "__main__":
    main()
