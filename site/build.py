#!/usr/bin/env python3
"""Build static home, FAQ and changelog pages in four languages.

No build-time network access or third-party Python dependencies. Release copy is
read from releases.json, an explicitly refreshed snapshot of published versions.
Run `python3 site/sync_releases.py` after a release, then `python3 site/build.py`.
"""
import base64
from datetime import datetime
from html import escape
import json
import os
import pathlib
import re
import sys

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
from i18n import LOCALES
from site_copy import COPY, LABELS, LANGS, TITLES
from icons import icon, SHAPES
from demo_copy import DEMO_COPY

ORIGIN = 'https://ruakey.ryek.ee'
ARROW = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true"><path d="M5 12h14m-5-5 5 5-5 5"/></svg>'
ASSETS = {
    '{{FONT_B64}}': ROOT / 'artwork/fonts/DepartureMono-Regular.otf',
    '{{LOGO_B64}}': HERE / 'assets/logo-128.png',
    '{{PET_B64}}': ROOT / 'artwork/gif/cat2.gif',
    '{{INTER_B64}}': HERE / 'assets/fonts/Inter.woff2',
    '{{CJK_PIXEL_B64}}': HERE / 'assets/fonts/BoutiqueBitmap.woff2',
}
SOURCES = {
    '{{PREVIEW_CSS}}': 'preview.css',
    '{{DEMO_CSS}}': 'demo.css',
    '{{STATS_JS}}': 'demo-stats.js',
    '{{SITE_CSS}}': 'style.css',
    '{{SITE_JS}}': 'preview.js',
    '{{MOTION_JS}}': 'demo-motion.js',
    '{{MENU_JS}}': 'menu.js',
    '{{TYPE_CSS}}': 'typography.css',
}


def path_for(subdir, page=''):
    return '/' + '/'.join(p for p in (subdir, page) if p) + ('/' if subdir or page else '')


def date_label(iso, lang):
    date = datetime.fromisoformat(iso.replace('Z', '+00:00'))
    if lang.startswith('zh'):
        return f'{date.year} 年 {date.month} 月 {date.day} 日'
    if lang == 'ja':
        return f'{date.year}年{date.month}月{date.day}日'
    return f'{date:%b} {date.day}, {date.year}'


def title_for(release, lang):
    if release['version'] in TITLES:
        return TITLES[release['version']][LANGS.index(lang)]
    return 'RuaKey ' + release['version']


def render_releases(releases, lang):
    labels = LABELS[lang]
    rows = []
    for i, release in enumerate(releases):
        sections = []
        for section in release['sections']:
            kind = section['kind']
            label = labels[kind]
            items = ''.join(f'<li>{escape(item[lang])}</li>' for item in section['items'])
            sections.append(f'<div class="release-section" data-kind="{kind}"><h4>{icon(kind)}<span>{label}</span></h4><ul>{items}</ul></div>')
        latest = f'<span class="release-latest">{labels["latest"]}</span>' if i == 0 else ''
        title = f'<h3>{escape(title_for(release,lang))}</h3>' if release['version'] in TITLES else ''
        rows.append(f'''<article class="release" id="v{escape(release['version'])}" aria-labelledby="release-{escape(release['version'])}">
<div class="release-meta"><h2 id="release-{escape(release['version'])}">{escape(release['version'])}</h2><time datetime="{release['published_at'][:10]}">{date_label(release['published_at'],lang)}</time>{latest}</div>
<div class="release-content">{title}{''.join(sections)}<a class="release-link" href="{escape(release['url'],quote=True)}" target="_blank" rel="noopener">{labels['release']}{ARROW}</a></div></article>''')
    return ''.join(rows)


def analytics():
    measurement_id = os.environ.get('RUAKEY_GA4_ID', '')
    if not measurement_id:
        return ''
    if not re.fullmatch(r'G-[A-Z0-9]{6,20}', measurement_id):
        raise SystemExit('Invalid RUAKEY_GA4_ID')
    return f"""<script async src="https://www.googletagmanager.com/gtag/js?id={measurement_id}"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){{dataLayer.push(arguments);}}
  gtag('js', new Date());
  gtag('config', '{measurement_id}');
</script>"""


def main():
    templates = {p: (HERE / f'{p}.template.html').read_text() for p in ('index', 'changelog', 'faqs')}
    for page in templates:
        for partial in ('header', 'footer', 'download-facts'):
            templates[page] = templates[page].replace('{{' + partial.upper().replace('-', '_') + '}}', (HERE / f'{partial}.template.html').read_text())
        for marker, source in SOURCES.items():
            templates[page] = templates[page].replace(marker, (HERE / source).read_text())
    corpus = '\n'.join(templates.values())
    # Every existing translation must still have a source, across both templates.
    for subdir, table in LOCALES.items():
        for key in table:
            assert key in corpus, f'[{subdir}] orphaned translation: {key[:80]!r}'
    for row in COPY:
        assert row[0] in corpus, f'Orphaned marketing copy: {row[0]}'
    releases = json.loads((HERE / 'releases.json').read_text())
    assert releases and len({r['version'] for r in releases}) == len(releases)
    for release in releases:
        assert re.fullmatch(r'\d+\.\d+\.\d+', release['version'])
        assert release['url'] == f"https://github.com/ryekee/RuaKey/releases/tag/v{release['version']}"
        for section in release['sections']:
            for item in section['items']:
                assert all(item.get(lang) for lang in LANGS), release['version']
    assert releases == sorted(releases, key=lambda r:r['published_at'], reverse=True)
    assets = {marker: base64.b64encode(path.read_bytes()).decode('ascii') for marker,path in ASSETS.items()}
    for n, (subdir, legacy) in enumerate(LOCALES.items()):
        lang = LANGS[n]
        table = {**legacy, **{row[0]:row[n] for row in COPY}}
        for page, template in templates.items():
            html = template
            for key in sorted(table, key=len, reverse=True):
                html = html.replace(key, table[key])
            route = '' if page == 'index' else page
            home = path_for(subdir)
            changelog = path_for(subdir,'changelog')
            canonical = ORIGIN + path_for(subdir,route)
            html = re.sub(r'(<link rel="canonical" href=")[^"]+', lambda m:m[1]+canonical, html)
            html = re.sub(r'(<meta property="og:url" content=")[^"]+', lambda m:m[1]+canonical, html)
            # Language selection stays on the same page type.
            for locale_dir in LOCALES:
                old = path_for(locale_dir)
                new = path_for(locale_dir, route)
                html = html.replace(f'<a href="{old}" lang=', f'<a href="{new}" lang=')
                html = html.replace(f'href="{ORIGIN}{old}"', f'href="{ORIGIN}{new}"') if route else html
            if page == 'changelog':
                page_title = f"{next(row[n] for row in COPY if row[0] == 'Changelog')} · RuaKey"
                html = re.sub(r'<title>.*?</title>',f'<title>{page_title}</title>',html)
                html = re.sub(r'(<meta property="og:title" content=")[^"]+',lambda m:m[1]+page_title,html)
                description = next(row[n] for row in COPY if row[0]=='The latest additions, improvements, and fixes.')
                html = re.sub(r'(<meta (?:name="description"|property="og:description") content=")[^"]+',lambda m:m[1]+description,html)
                html = html.replace('data-nav="changelog"','data-nav="changelog" aria-current="page"')
            if page == 'faqs':
                page_title = ['FAQs', '常见问题', '常見問題', 'よくある質問'][n] + ' · RuaKey'
                description = next(row[n] for row in COPY if row[0]=='A few good questions')
                html = re.sub(r'<title>.*?</title>', f'<title>{page_title}</title>', html)
                html = re.sub(r'(<meta property="og:title" content=")[^"]+', lambda m:m[1]+page_title, html)
                html = re.sub(r'(<meta (?:name="description"|property="og:description") content=")[^"]+', lambda m:m[1]+description, html)
                html = html.replace('data-nav="faqs"', 'data-nav="faqs" aria-current="page"')
            cjk_font = ['SC', 'SC', 'TC', 'JP'][n]
            replacements = {
                '{{ANALYTICS}}': analytics(),
                '{{HOME}}': home,
                '{{DEMO_LABELS}}': json.dumps({key: value[n] for key, value in DEMO_COPY.items()}, ensure_ascii=False),
                **{'{{D.' + key + '}}': escape(value[n], quote=True) for key, value in DEMO_COPY.items()},
                '{{CHANGELOG}}': changelog,
                '{{FAQS}}': path_for(subdir, 'faqs'),
                '{{CJK_SANS_B64}}': base64.b64encode((HERE / f'assets/fonts/NotoSans{cjk_font}.woff2').read_bytes()).decode('ascii') if n else '',
                '{{VERSION}}': releases[0]['version'],
                '{{DOWNLOAD}}': releases[0]['download'],
                '{{ARROW}}': ARROW,
                '{{RELEASES}}': render_releases(releases,lang),
                **assets,
            }
            for name in SHAPES:
                marker = '{{ICON_' + name.upper() + '}}'
                while marker in html:
                    html = html.replace(marker, icon(name), 1)
            for marker,value in replacements.items():
                html = html.replace(marker,value)
            if not n:
                html = re.sub(r"@font-face\{font-family:'RuaKey CJK';.*?\}", '', html)
            assert not re.search(r'\{\{[A-Z_]+\}\}',html), 'Unfilled template marker'
            outdir = HERE / subdir / route
            outdir.mkdir(parents=True,exist_ok=True)
            out = outdir/'index.html'
            out.write_text(html)
            print(f'wrote {out.relative_to(HERE)} ({len(html.encode())//1024} KB)')
    for name in ('DepartureMono-OFL.txt', 'BoutiqueBitmap9x9-OFL.txt'):
        (HERE/name).write_bytes((ROOT/'RuaKey/Resources/Licenses'/name).read_bytes())

if __name__ == '__main__':
    main()
