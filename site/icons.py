"""Local Phosphor icons, split into semantic parts for pointer motion.

Source SVGs and MIT license are kept in the repository. Geometry is unchanged;
all strokes use 20/256 units (1.875px at the standard 24px size).
"""
from pathlib import Path
import json
import xml.etree.ElementTree as ET

ASSETS = Path(__file__).parent / 'assets/icons'
SHAPES = json.loads((ASSETS / 'source.json').read_text())['icons']
PARTS = {
    'faq': {0:'bubble', 1:'line-one', 2:'line-two'},
    'changelog': {0:'line-one', 1:'line-two', 2:'page', 3:'spine'},
    'language': {1:'meridian', 2:'latitude-one', 3:'latitude-two'},
    'download': {0:'arrow', 2:'arrow'},
    'keyboard': {1:'key-one', 2:'key-two', 3:'key-three', 4:'key-four', 5:'key-five'},
    'clock': {1:'hands'},
    'mac': {1:'light-one', 2:'light-two'},
    'shield': {1:'check'},
    'lock': {1:'shackle', 2:'keyhole', 3:'keyhole'},
    'mouse': {1:'wheel'},
    'github': {0:'head', 2:'tail'},
    'gift': {3:'bow-right', 4:'bow-left'},
    'cpu': {0:'core'},
    'new': {0:'sparkle', 1:'spark-one', 2:'spark-two', 3:'spark-one', 4:'spark-two'},
    'fixed': {0:'wrench'},
    'improved': {0:'trend', 1:'arrowhead'},
}


def icon(name):
    root = ET.parse(ASSETS / (SHAPES[name] + '.svg')).getroot()
    parts = []
    # The first element is the empty 256px drawing bounds.
    for i, element in enumerate(list(root)[1:]):
        element.tag = element.tag.split('}')[-1]
        if 'stroke-width' in element.attrib:
            element.set('stroke-width', '20')
        element.set('class', 'icon-part part-' + PARTS.get(name, {}).get(i, str(i)))
        element.set('style', f'--part:{i}')
        if name in ('shield', 'fingerprint', 'improved'):
            element.set('pathLength', '1')
        parts.append(ET.tostring(element, encoding='unicode'))
    return (f'<svg class="ui-icon icon-{name}" viewBox="0 0 256 256" '
            f'fill="currentColor" aria-hidden="true" focusable="false">' + ''.join(parts) + '</svg>')
