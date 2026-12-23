#!/usr/bin/env python3
"""Refresh the site's release snapshot from published GitHub releases + app copy.

Read-only remote operation. No browser-side API calls; draft/unreleased app
versions are excluded. Run after publishing a release, then run build.py.
"""
import json
import pathlib
import subprocess

HERE = pathlib.Path(__file__).resolve().parent
REPO = 'ryekee/RuaKey'

def main():
    published = json.loads(subprocess.check_output([
        'gh', 'api', f'repos/{REPO}/releases', '--paginate', '--slurp'
    ], text=True))
    by_version = {
        r['tag_name'].removeprefix('v'): r
        for page in published for r in page
        if not r['draft'] and not r['prerelease'] and r['published_at']
    }
    app = json.loads((HERE.parent / 'RuaKey/Resources/WhatsNew.json').read_text())
    result = []
    for version in app['versions']:
        release = by_version.get(version['version'])
        if not release:
            continue
        for section in version['sections']:
            for item in section['items']:
                assert all(item.get(lang) for lang in ('en','zh-Hans','zh-Hant','ja')), version['version']
        result.append({
            **version,
            'published_at': release['published_at'],
            'url': release['html_url'],
            'download': next((a['browser_download_url'] for a in release['assets']
                              if a['name'].lower().endswith('.dmg')), release['html_url']),
        })
    result.sort(key=lambda r:r['published_at'], reverse=True)
    assert result, 'No published releases matched the app changelog'
    (HERE/'releases.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(f"Saved {len(result)} published releases; latest {result[0]['version']}")

if __name__ == '__main__':
    main()
