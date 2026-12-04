"""Monta o app e publica a atualização que o Meridiano instalado baixa sozinho.

  python desktop/publish_update.py            # monta e prepara em %TEMP%/MeridianoBuild/update
  python desktop/publish_update.py --publish  # também envia para a Release 'meridiano' do GitHub
"""
import argparse, json, shutil, subprocess, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = Path(tempfile.gettempdir()) / "MeridianoBuild"
OUT = BUILD / "update"
TAG = "meridiano"


def gh(*args, check=True):
    return subprocess.run(["gh", *args], cwd=ROOT, check=check, capture_output=True, text=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--publish", action="store_true")
    args = parser.parse_args()

    subprocess.run(["python", str(ROOT / "desktop" / "build_release.py"),
                    "--output", str(BUILD / "Meridiano_Instalador.exe")], check=True)
    shutil.rmtree(OUT, ignore_errors=True)
    build = int(time.time() // 60)  # minutos desde 1970: só precisa crescer a cada publicação
    subprocess.run([str(BUILD / "app" / "Meridiano.exe"), "--make-manifest",
                    str(BUILD / "app"), str(OUT), str(build)], check=True)
    manifest = json.loads((OUT / "update.json").read_text(encoding="utf-8"))
    print("VERSAO", build, "arquivos", len(manifest["files"]), "pacotes", manifest["blobs"])
    if not args.publish:
        return

    if gh("release", "view", TAG, check=False).returncode:
        gh("release", "create", TAG, "--title", "Meridiano (atualização automática)",
           "--notes", "Arquivos usados pelo app para se atualizar.", "--target", "backup/completo-2026-12-04")
    old = [a["name"] for a in json.loads(gh("release", "view", TAG, "--json", "assets").stdout)["assets"]]
    # Os pacotes sobem antes do update.json, para o app nunca ver uma versão incompleta.
    for name in manifest["blobs"]:
        gh("release", "upload", TAG, str(OUT / name), "--clobber")
    gh("release", "upload", TAG, str(OUT / "update.json"), "--clobber")
    # Mantém a versão atual e a anterior.
    numbers = sorted({n.split("-")[1] for n in old if n.startswith("meridiano-")})
    for name in old:
        if name.startswith("meridiano-") and name.split("-")[1] in numbers[:-1]:
            gh("release", "delete-asset", TAG, name, "--yes")
    print("PUBLICADO", build)


if __name__ == "__main__":
    main()
