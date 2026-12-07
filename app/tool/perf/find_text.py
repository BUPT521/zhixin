import sys
import xml.etree.ElementTree as ET

label = sys.argv[1]
path = sys.argv[2] if len(sys.argv) > 2 else 'ui-live.xml'
try:
    root = ET.parse(path).getroot()
except Exception:  # noqa: BLE001
    print('none')
    sys.exit(0)

exact = []
partial = []
for node in root.iter('node'):
    text = (node.get('text') or '').strip()
    desc = (node.get('content-desc') or '').strip()
    hay = text + '|' + desc
    if label not in hay:
        continue
    bounds = node.get('bounds') or ''
    try:
        left_top, right_bottom = bounds.split('][')
        lx, ly = left_top.strip('[').split(',')
        rx, ry = right_bottom.strip(']').split(',')
        lx, ly, rx, ry = int(lx), int(ly), int(rx), int(ry)
    except Exception:  # noqa: BLE001
        continue
    area = (rx - lx) * (ry - ly)
    entry = (area, (lx + rx) // 2, (ly + ry) // 2)
    if text == label or desc == label:
        exact.append(entry)
    else:
        partial.append(entry)

pool = exact if exact else partial
if not pool:
    print('none')
else:
    pool.sort(key=lambda e: e[0])
    print(f'{pool[0][1]} {pool[0][2]}')
