#!/usr/bin/env python3
"""Explicitly refresh local OFL font subsets; requires fonttools[woff].

Normal site builds do not run this command or access the network. Run it after
adding copy with new CJK characters. Font sources and licenses are Google's
official font repository; the pixel font is the app's existing licensed asset.
"""
from pathlib import Path
import urllib.request
from fontTools import subset
from fontTools.ttLib import TTFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
CACHE = ROOT / 'build/site-fonts'
DEST = HERE / 'assets/fonts'
SOURCES = {
    'Inter': ('inter', 'Inter%5Bopsz,wght%5D.ttf'),
    'NotoSansSC': ('notosanssc', 'NotoSansSC%5Bwght%5D.ttf'),
    'NotoSansTC': ('notosanstc', 'NotoSansTC%5Bwght%5D.ttf'),
    'NotoSansJP': ('notosansjp', 'NotoSansJP%5Bwght%5D.ttf'),
}


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    DEST.mkdir(parents=True, exist_ok=True)
    corpus = ''.join(p.read_text() for pattern in ('*.py', '*.template.html', '*.json', '*.js') for p in HERE.glob(pattern))
    text = ''.join(sorted(set(corpus)))
    for name, (directory, filename) in SOURCES.items():
        source = CACHE / (name + '.ttf')
        base = f'https://raw.githubusercontent.com/google/fonts/main/ofl/{directory}/'
        if not source.exists():
            urllib.request.urlretrieve(base + filename, source)
        urllib.request.urlretrieve(base + 'OFL.txt', HERE / (name + '-OFL.txt'))
        make_subset(source, name, text if name != 'Inter' else ''.join(c for c in text if ord(c) < 0x3000))
    make_subset(ROOT / 'RuaKey/Resources/Fonts/BoutiqueBitmap9x9_1.9.ttf', 'BoutiqueBitmap', text)


def make_subset(source, name, text):
    font = TTFont(source)
    options = subset.Options()
    options.flavor = 'woff2'
    sub = subset.Subsetter(options=options)
    sub.populate(text=text)
    sub.subset(font)
    font.flavor = 'woff2'
    font.save(DEST / (name + '.woff2'))
    print(name, (DEST / (name + '.woff2')).stat().st_size, 'bytes')


if __name__ == '__main__':
    main()
