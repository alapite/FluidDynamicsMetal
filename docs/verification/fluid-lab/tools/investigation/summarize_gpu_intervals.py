import sys, xml.etree.ElementTree as ET, collections, statistics
root = ET.parse(sys.argv[1]).getroot()
byid = {}
def val(e):
    if e is None: return None
    if 'ref' in e.attrib: e = byid[e.attrib['ref']]
    return e
rows = []
for row in root.iter('row'):
    for e in row.iter():
        if 'id' in e.attrib: byid[e.attrib['id']] = e
    cells = list(row)
    def get(tag):
        for c in cells:
            c2 = val(c)
            if c.tag == tag or c2.tag == tag: return c2
        return None
    dur = get('duration'); ch = get('gpu-channel-name'); lab = get('formatted-label'); depth = get('metal-nesting-level')
    label = lab.attrib.get('fmt', '') if lab is not None else ''
    rows.append((ch.text if ch is not None else '?', int(dur.text) if dur is not None else 0, label, depth.text if depth is not None else '?'))
agg = collections.defaultdict(list)
for ch, d, label, depth in rows: agg[(depth, ch, label.split(' 0x')[0].strip())].append(d / 1000)
for (depth, ch, label), v in sorted(agg.items(), key=lambda kv: -sum(kv[1])):
    if len(v) < 50: continue
    print(f"depth {depth} {ch:9s} {label[:60]:60s} n={len(v):5d} median {statistics.median(v):8.1f} µs  mean {statistics.mean(v):8.1f} µs")
