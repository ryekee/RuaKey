# RuaKey website

Four-language static website. The default local build omits analytics.

## Edit and preview

- `index.template.html` — homepage structure and interactive product preview.
- `changelog.template.html` — release timeline, shared navigation and footer.
- `faqs.template.html` — the standalone FAQ page.
- `header.template.html`, `footer.template.html` — shared navigation and footer.
- `download-facts.template.html` — identical Free / macOS 15+ / Apple silicon
  icon-and-text facts in the hero and download section.
- `style.css` — marketing tokens and responsive layout.
- `typography.css`, `assets/fonts/` — local Inter and Noto variable-font subsets,
  plus the app's Boutique Bitmap fallback for CJK pixel headings.
- `icons.py`, `assets/icons/` — local Phosphor SVGs, with consistent 20/256-unit
  strokes and individually animated parts. Source mapping and MIT license are included.
- `preview.css`, `preview.js`, `demo.css` — the dark product demo, fixed-height shell and typing interaction.
- `demo-stats.js` — aggregate-only, in-memory session counters.
- `demo-motion.js` — chart entrances and rolling numerals; presentation only.
- `demo_copy.py` — four-language demo and typing labels.
- `media/pale-blue-dot.png` — the original user-supplied photograph, served locally.
- `assets/logo-128.png` — the pixel R keycap for browser icons, navigation,
  the product preview and the download section.
- `media/pixel-r.svg` — the same pixel R without the keycap for the footer.
- `menu.js` — shared language menu and fixed-header scroll state.
- `site_copy.py` — new marketing translations, release headings and section labels.
- `i18n.py` — existing product-demo and FAQ translations (English source keys).
- `releases.json` — checked-in snapshot of published release metadata and four-language app notes.

```sh
python3 site/build.py
python3 -m http.server 8769 --bind 127.0.0.1 --directory site
```

Build requires only Python 3.9+ and the existing repository assets. It makes no
network calls. Local fonts, icon and sample GIF are inlined; the photograph is a
shared same-origin asset. The public pages use the Ryekee GA4 tag for site traffic. The demo sends no typing data.
The output paths are `/`, `/faqs/`, `/changelog/` and their `/zh-hans/`, `/zh-hant/`, `/ja/`
equivalents. Language changes preserve the current page type.

The product demo supports sidebar tabs, sample date ranges and pause/resume.
Heatmap keys have hover feedback only; physical typing updates their real counts.
The app window stays 650px high on desktop,
700px on intermediate widths, and 690px on small phones; long pages scroll inside.
Its layout and tokens follow the current `RKColor`, `RKComponents` and dashboard.

The source switch selects independent sample or webpage data. Web mode collects
physical `keydown` codes only inside the visible, active typing field. Aggregate
per-key counts have no timestamps; the rolling-minute buckets contain counts only.
The text remains transient in the textarea for correctness feedback. No events,
text or counters go to browser storage or a network endpoint. Reset/reload clears
all state; switching to samples suspends capture and preserves the current practice.
The switch is labeled Sample data / Live in English. Sample-only controls and
comparison labels retain their space in Live mode, keeping dashboard rows stable.

Feature and privacy highlights share a six-item icon grid on the page background.
The fixed header keeps a single row on phones, with accessible icon-only links.
The footer is a centered FAQs / Changelog / GitHub icon dock above a fading pixel R.
Release history lives on the Changelog page; the homepage has no release teaser.
Changelog categories use Phosphor sparkle / wrench / trend icons for New / Fixed /
Improved, with distinct hover motion and respect for reduced-motion preferences.

Pointer-driven demo page and source changes grow charts and roll numerals into their
final values. Rapid navigation cancels earlier motion and restores the original DOM.
Live keystrokes update immediately and never replay the entrance. Keyboard tab
navigation and reduced-motion preferences show final values immediately. Icon hover
motion is limited to fine pointers; each icon moves its own semantic parts.

Browser limitations are explicit: no native app attribution, physical device ID,
mouse metrics or invented fingerprint. IME/virtual keyboards without physical key
codes still receive text feedback, with a notice that keystrokes cannot be counted.
The typing text is a 709-character passage from
Carl Sagan's *Pale Blue Dot*, with attribution. Departure Mono text follows the
caret inside a bounded reading window. Correct characters gradually reveal the
original photograph from Earth's position; completion adds a quiet marker around
the dot. Errors do not advance the reveal, and reset returns it to the beginning.
Reduced-motion preferences disable transitions. Paste/drop are disabled for this
exercise. WPM uses five correct characters per word; KPM counts physical keystrokes.

Run the focused model and motion checks with `node --test site/tests/*.test.cjs`.
Also verify input, correction, pause, reset, mode separation, keyboard heat and
fixed window height in a browser; IME behavior needs a real input-method check.

Marketing titles use actual 900 weight across English, Chinese and Japanese.
Pixel headings use Departure Mono 400 with Boutique Bitmap 400 for CJK; browser
synthetic bold is disabled. App code and the app's font settings are unchanged.

If new copy introduces CJK characters missing from the local subsets, refresh them
explicitly with `python3 site/sync_fonts.py` (requires `fonttools[woff]`), then build.
This optional refresh downloads from Google's official font repository. Normal
builds and site visitors make no font-provider requests. OFL licenses are included.

## Update the changelog

After publishing an app release and updating `RuaKey/Resources/WhatsNew.json`:

```sh
python3 site/sync_releases.py
python3 site/build.py
```

The sync command uses authenticated `gh api` for read-only access to GitHub.
Only non-draft, non-prerelease versions also present in the app's four-language
changelog are included. Dates and download URLs come from published GitHub
release metadata. Other historical releases remain available via the GitHub
archive link. Add an optional editorial heading to `TITLES` in `site_copy.py`.

## Local and production builds

Local builds omit analytics. Run `python3 scripts/check_ga4.py site` to verify the
generated pages. For a production build only, the maintainer sets `RUAKEY_GA4_ID`
in the deployment environment for both the generator and the checker. Keep account
and routing configuration in an ignored local `wrangler.toml`.


## Image credit

[Voyager 1, Pale Blue Dot Revisited (PIA23645)](https://www.jpl.nasa.gov/images/pia23645-pale-blue-dot-revisited/) · Courtesy NASA/JPL-Caltech. The website uses a resized image. See the [JPL image policy](https://www.jpl.nasa.gov/jpl-image-use-policy/). The book excerpt has a separate rights holder.
