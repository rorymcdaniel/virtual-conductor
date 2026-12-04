"""Export a score with each format in its own MuseScore process."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('score', type=Path)
parser.add_argument('directory', type=Path, help='new export directory')
parser.add_argument('formats', nargs='+', choices=['mscz', 'mid', 'pdf', 'musicxml', 'wav'])
args = parser.parse_args()
app = os.environ.get('MUSESCORE_BIN') or shutil.which('mscore') or '/Applications/MuseScore 4.app/Contents/MacOS/mscore'
args.directory.mkdir(parents=True, exist_ok=False)
for fmt in dict.fromkeys(args.formats):
    out = args.directory / (args.score.stem + '.' + fmt)
    subprocess.run([app, '-o', str(out.resolve()), str(args.score.resolve())], check=True)
    if not out.is_file() or not out.stat().st_size:
        raise SystemExit(f'Empty or missing export: {out}')
