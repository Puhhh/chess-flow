#!/usr/bin/env python3
"""Prepare the pinned, unmodified engine and its matching official source archive."""
import hashlib
import io
from pathlib import Path
import shutil
import subprocess
import tarfile
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
URL = "https://github.com/official-stockfish/Stockfish/releases/download/sf_19/stockfish-macos-universal.tar.gz"
ARCHIVE_SHA256 = "a1f0e3bcc5a6927a11fe6fc8e54a779754645f3c2bae2cf13420fd1957adaa77"
ENGINE_SHA256 = "8eed61129d1493c5d1f2fd9323f0c54c47ac49319911fbde18c6b9c87e8b13c5"
SIGNED_ENGINE_SHA256 = "90e22de2eec95bedfd536d7521f29a46d9c81ae2b150b7cbe82021279bc54830"
CACHE = ROOT / ".build/engine-deps/stockfish-19.tar.gz"
STAGE = ROOT / ".build/engine-stage"


def digest(path):
    with path.open("rb") as handle:
        result = hashlib.sha256()
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            result.update(chunk)
        return result.hexdigest()


def main():
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    if not CACHE.exists():
        partial = CACHE.with_suffix(".download")
        try:
            with urllib.request.urlopen(URL, timeout=30) as response, partial.open("wb") as output:
                total = 0
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > 150 * 1024 * 1024:
                        raise ValueError("Engine download exceeds 150 MiB")
                    output.write(chunk)
            if digest(partial) != ARCHIVE_SHA256:
                raise ValueError("Stockfish archive integrity mismatch")
            partial.replace(CACHE)
        finally:
            if partial.exists():
                partial.unlink()
    if digest(CACHE) != ARCHIVE_SHA256:
        raise ValueError("Stockfish archive integrity mismatch")
    STAGE.mkdir(parents=True, exist_ok=True)
    with tarfile.open(CACHE, "r:gz") as archive:
        members = archive.getmembers()
        if len(members) > 2000 or sum(item.size for item in members) > 500 * 1024 * 1024:
            raise ValueError("Engine archive exceeds declared limits")
        for item in members:
            path = Path(item.name)
            if path.is_absolute() or ".." in path.parts or not (item.isfile() or item.isdir()):
                raise ValueError("Unsafe engine archive entry")
        for member_name, destination in [("stockfish/stockfish-macos-universal", "stockfish"),
                                         ("stockfish/Copying.txt", "Copying.txt")]:
            member = archive.getmember(member_name)
            with archive.extractfile(member) as source, (STAGE / destination).open("wb") as output:
                shutil.copyfileobj(source, output)
    if digest(STAGE / "stockfish") != ENGINE_SHA256:
        raise ValueError("Stockfish executable integrity mismatch")
    (STAGE / "stockfish").chmod(0o755)
    subprocess.run(["codesign", "--force", "--sign", "-", "--identifier", "org.stockfish.sf19",
                    "--timestamp=none", str(STAGE / "stockfish")], check=True)
    if digest(STAGE / "stockfish") != SIGNED_ENGINE_SHA256:
        raise ValueError("Signed engine integrity differs from pinned local signature; verify toolchain before updating pin")
    shutil.copyfile(CACHE, STAGE / "stockfish-19-official-source-and-binary.tar.gz")
    (STAGE / "SOURCE.txt").write_text(
        "Stockfish 19, official macOS universal executable (arm64 + x86_64), locally ad-hoc signed.\n"
        "License: GNU GPL version 3, see Copying.txt.\n"
        "The included official archive contains src/, Makefile, README, license and executable.\n"
        "Source tag: https://github.com/official-stockfish/Stockfish/tree/sf_19\n"
        "Matching source archive: https://github.com/official-stockfish/Stockfish/archive/refs/tags/sf_19.zip\n"
        "Build instructions and default NNUE network identity: archive src/Makefile and src/evaluate.h.\n"
        "Official distribution: " + URL + "\nArchive SHA256: " + ARCHIVE_SHA256 +
        "\nOriginal executable SHA256: " + ENGINE_SHA256 + "\nSigned executable SHA256: " + SIGNED_ENGINE_SHA256 + "\n", encoding="utf-8")
    print("Pinned Stockfish 19 verified and staged in .build/engine-stage")


if __name__ == "__main__":
    main()
