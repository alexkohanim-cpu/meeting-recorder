"""Fetch the speech models (about 1.1 GB) into this computer's model folder.

  python setup_models.py               download what is missing
  python setup_models.py --from DIR    copy them from another computer's model folder (USB stick, share)
  python setup_models.py --check       only report what is there
"""
import argparse
import shutil
import sys
import tarfile
import urllib.request
from pathlib import Path

import portable

BASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download"
MODELS = [  # (folder or file in the model folder, download, a file that proves it is complete)
    ("sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming",
     f"{BASE}/asr-models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming.tar.bz2", "joiner.int8.onnx"),
    ("sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8",
     f"{BASE}/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2", "joiner.int8.onnx"),
    ("silero_vad.onnx", f"{BASE}/asr-models/silero_vad.onnx", None),
    ("nemo_en_titanet_large.onnx", f"{BASE}/speaker-recongition-models/nemo_en_titanet_large.onnx", None),
]


def present(dest, name, proof):
    p = dest / name
    return (p / proof).exists() if proof else p.exists() and p.stat().st_size > 0


def download(url, target):
    tmp = target.with_name(target.name + ".part")
    with urllib.request.urlopen(url) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        done, shown, live = 0, -1, sys.stdout.isatty()
        while chunk := r.read(1 << 20):
            f.write(chunk)
            done += len(chunk)
            if total and live:
                print(f"\r  {done / 1e6:7.0f} / {total / 1e6:.0f} MB", end="", flush=True)
            elif total and done * 10 // total > shown:  # in a log: every 10%
                shown = done * 10 // total
                print(f"  {shown * 10}% of {total / 1e6:.0f} MB", flush=True)
    if live:
        print()
    tmp.replace(target)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--from", dest="source", type=Path)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    dest = portable.models_dir()
    dest.mkdir(parents=True, exist_ok=True)
    print(f"Model folder: {dest}")
    missing = []
    for name, url, proof in MODELS:
        if present(dest, name, proof):
            print(f"  ok       {name}")
            continue
        if args.check:
            print(f"  MISSING  {name}")
            missing.append(name)
            continue
        if args.source:
            src = args.source / name
            if not src.exists():
                print(f"  MISSING  {name} (not in {args.source})")
                missing.append(name)
                continue
            print(f"  copying  {name}")
            (shutil.copytree if src.is_dir() else shutil.copy2)(src, dest / name)
            continue
        print(f"  fetching {name}")
        if url.endswith(".tar.bz2"):
            archive = dest / (name + ".tar.bz2")
            download(url, archive)
            with tarfile.open(archive) as t:
                t.extractall(dest, filter="data")
            archive.unlink()
        else:
            download(url, dest / name)
        if not present(dest, name, proof):
            missing.append(name)
    if missing:
        print("Not ready:", ", ".join(missing))
        return 1
    print("All models are in place.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
