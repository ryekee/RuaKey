"""Sample the reviewed Kubai SVG animations offline. Run after export.py (Chrome + librsvg)."""
import html
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
resources = here.parents[1] / "RuaKey/Resources"
art = json.loads((here / "art.json").read_text())
indices = json.loads((resources / "RKIcons.json").read_text())
if indices != {name: i for i, item in enumerate(art) for name in item["names"]}:
    raise SystemExit("Run artwork/icons/export.py before rendering the motion atlas.")

# The Kubai rendering tools are a local authoring dependency, not app resources.
kubai = Path(os.environ.get("KUBAI_ICONS_DIR", Path.home() / ".agents/skills/kubai-icons"))


def runtime(style, exports):
    path = kubai / "styles" / style / "motion.mjs"
    if not path.is_file():
        raise SystemExit(f"Missing {path}. Set KUBAI_ICONS_DIR to your local Kubai Icons directory.")
    code = path.read_text().replace("export ", "")
    return f"(() => {{\n{code}\nreturn {{{exports}}};\n}})()"


source = """<!doctype html><body><script>
let now=0, tick;
performance.now=()=>now;
window.requestAnimationFrame=fn=>{tick=fn; return 1};
window.cancelAnimationFrame=()=>{tick=null};
window.matchMedia=()=>({matches:false});
const fillMotion = """ + runtime("duotone", "animate,duration") + """;
const {attach} = """ + runtime("line", "attach") + """;
const art = """ + json.dumps(art) + """;
const host=document.createElement('div');
document.body.append(host);
let result=[];
for (const {svg, motion, fx} of art) {
  host.innerHTML=svg;
  const node=host.firstElementChild;
  let step;
  if (fx) {
    const model=attach(node,fx);
    step=q=>model.at(q*model.length);
  } else {
    const {animate,duration}=fillMotion;
    const ms=duration(motion);
    now=0;
    const model=animate(node,motion);
    model.hover(true);
    step=q=>{
      now=q*(ms+360);
      if (now>=ms && model.hovered) {
        tick(ms);
        const end=now;
        now=ms; model.hover(false); now=end;
      }
      if(tick) tick(now);
    };
  }
  const frames=[];
  for(let i=1;i<=20;i++){
    step(i/21);
    frames.push(node.outerHTML);
  }
  result.push(frames);
}
document.body.textContent=JSON.stringify(result);
</script>"""
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'motion.html'
    path.write_text(source)
    chrome = os.environ.get('CHROME', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    dom = subprocess.check_output([chrome, '--headless', '--no-first-run', '--disable-gpu',
        '--disable-background-networking',
        '--user-data-dir='+tmp+'/profile', '--dump-dom', path.as_uri()], text=True)
    frames = json.loads(html.unescape(dom.split('<body>')[1].split('</body>')[0]))

# A single template mask per frame keeps the caller's tint and both tone levels.
side = 48
sheet = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{side*20}" height="{side*len(art)}">']
for row, poses in enumerate(frames):
    for column, svg in enumerate(poses):
        uid = f'i{row}_{column}_'
        svg = svg.replace('UNIQ', uid).replace('RKFILLUID', uid)
        svg = re.sub(r'(width|height)="24"', rf'\1="{side}"', svg, count=2)
        svg = svg.replace('var(--hi)', 'white').replace('var(--lo)', '#9e9e9e')
        sheet.append(f'<g transform="translate({column*side} {row*side})"><mask id="{uid}" maskUnits="userSpaceOnUse" x="0" y="0" width="{side}" height="{side}">{svg}</mask><rect width="{side}" height="{side}" fill="white" mask="url(#{uid})"/></g>')
sheet.append('</svg>')
subprocess.run(['rsvg-convert', '-o', resources/'RKMotion.png'], input=''.join(sheet).encode(), check=True)
print(len(art), "motions")
