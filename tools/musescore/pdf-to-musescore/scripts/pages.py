# /// script
# dependencies = ["pymupdf"]
# ///
"""Render a one-based inclusive PDF page range and inventory vector content."""
import argparse
from pathlib import Path
import pymupdf

cli = argparse.ArgumentParser(description=__doc__)
cli.add_argument('pdf', type=Path)
cli.add_argument('first', type=int)
cli.add_argument('last', type=int)
cli.add_argument('directory', type=Path)
cli.add_argument('--dpi', type=int, default=200)
args = cli.parse_args()
with pymupdf.open(args.pdf) as doc:
    if not 1 <= args.first <= args.last <= len(doc):
        cli.error('Page range falls outside the PDF')
    args.directory.mkdir(parents=True, exist_ok=False)
    for number in range(args.first, args.last + 1):
        page = doc[number - 1]
        page.get_pixmap(dpi=args.dpi, alpha=False).save(args.directory / f'page-{number}.png')
        print(number, 'paths', len(page.get_drawings()), 'text spans',
              sum(len(line['spans']) for block in page.get_text('dict')['blocks']
                  for line in block.get('lines', [])))
