// Run with Node and librsvg. All marks use the approved D artwork.
import { readFileSync, copyFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

process.chdir(fileURLToPath(new URL('../', import.meta.url)))
const source = 'artwork/icon/pixel-r.svg'
const mark = readFileSync(source, 'utf8').match(/<path [^>]+\/>/)[0]
const brand = 'RuaKey/Resources/Brand'
const catalog = 'RuaKey/Assets.xcassets'
const appOnly = process.argv[2] === '--appicon'
const icons = appOnly ? process.argv[3] : catalog + '/AppIcon.appiconset'
function render(file, pixels, body, box = 256) {
  const input = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 ${box} ${box}">${body}</svg>`
  execFileSync('rsvg-convert', ['-w', String(pixels), '-o', file], { input })
}
function letter(x, y, height, ink) {
  return `<g fill="${ink}" transform="translate(${x} ${y}) scale(${height / 168}) translate(-74.5 -84)">${mark}</g>`
}
function keycap(name, ink) {
  const data = readFileSync(`artwork/icon/keycap-${name}.png`, 'base64')
  return `<image width="256" height="256" xlink:href="data:image/png;base64,${data}"/>
  ${letter(127.69, 106.25, 168 * 512 / 824, ink)}`
}

function retro(top, bottom, ink) {
  return `<defs><linearGradient id="bg" x2="0" y2="1"><stop stop-color="${top}"/><stop offset="1" stop-color="${bottom}"/></linearGradient>
    <filter id="glow"><feGaussianBlur stdDeviation="5"/></filter></defs>
    <rect width="256" height="256" fill="url(#bg)"/>
    <g filter="url(#glow)" opacity=".4">${letter(128, 128, 146, ink)}</g>${letter(128, 128, 146, ink)}`
}

// Runtime Dock icons use the 824/1024 macOS grid and a fifth-order superellipse.
const outline = Array.from({length: 512}, (_, i) => {
  const point = v => 128 + 128 * Math.sign(v) * Math.abs(v) ** 0.4
  const a = i * Math.PI / 256
  return point(Math.cos(a)) + ',' + point(Math.sin(a))
}).join(' ')
function padded(body) {
  return `<defs><clipPath id="edge"><polygon points="${outline}"/></clipPath></defs>
    <g transform="translate(25 25) scale(0.8046875)" clip-path="url(#edge)">${body}</g>`
}
const main = keycap('default', '#eaded9')
if (!appOnly) {
  copyFileSync(source, 'site/media/pixel-r.svg')
  const accent = letter(128, 128, 232, '#fab387')
  render(brand + '/logo-mark-amber.png', 192, accent)
  for (const scale of [1, 2, 3]) {
    const suffix = scale === 1 ? '' : '@' + scale + 'x'
    render(`${catalog}/LogoMark.imageset/logo-mark${suffix}.png`, 64 * scale, accent)
  }
  const states = {
    normal: '',
    paused: '<path d="M23 22h4v12h-4zM30 22h4v12h-4z"/>',
    disabled: '<path d="M3 3L33 33" stroke="white" stroke-width="3" stroke-linecap="round"/>'
  }
  for (const [state, badge] of Object.entries(states)) {
    const gap = state === 'paused' ? '<rect x="21" y="20" width="15" height="16"/>' :
      state === 'disabled' ? '<path d="M3 3L33 33" stroke="black" stroke-width="7"/>' : ''
    render(`${brand}/menubar-${state}.png`, 36, `
      <mask id="gap"><rect width="36" height="36" fill="white"/>${gap}</mask>
      <g mask="url(#gap)">${letter(18, 18, 30, 'white')}</g><g fill="white">${badge}</g>`, 36)
  }

  for (const [name, body] of Object.entries({
    default: main, orange: keycap('orange', '#ffead5'), white: keycap('white', '#19191c'),
    '8bit-dark': retro('#414151', '#141421', '#e2a075'),
    '8bit-light': retro('#fbf8f2', '#e6dccc', '#cf804f')
  })) {
    render(`${brand}/ruakey-appicon-${name}.png`, 1024, padded(body))
  }
  render('site/assets/logo-128.png', 128, padded(main))
}
for (const {filename, size, scale} of JSON.parse(readFileSync(icons + '/Contents.json')).images) {
  render(icons + '/' + filename, parseInt(size) * parseInt(scale), main)
}
