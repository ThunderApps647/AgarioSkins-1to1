import json, os, re
root = r'C:\Users\Hudson\Downloads\io game recovery\AgarioSkins-5'
retail = r'C:\Users\Hudson\Downloads\io game recovery\original_ipa\Payload\agar.io.app'
gc = json.load(open(os.path.join(retail,'GameConfiguration.json'), encoding='utf-8'))['gameConfig']
vm = json.load(open(os.path.join(retail,'ValueMap.json'), encoding='utf-8'))['valueMap']
rows = gc['Default Settings - Gameplay']
retail_map = {}
for r in rows:
    key = r.get('key',{}).get('_value')
    ffa = r.get('free_for_all',{})
    if '_key' in ffa: v = vm.get(ffa['_key'])
    else: v = ffa.get('_value')
    if key and v not in (None,'undefined'): retail_map[key]=v
src = open(os.path.join(root,'OriginalGameplay.swift'), encoding='utf-8').read()
vals = {}
for m in re.finditer(r'static let (\w+)\s*(?::\s*[\w<>\[\]\.]+)?\s*=\s*([^\n/]+)', src):
    name, expr = m.group(1), m.group(2).strip()
    num = re.findall(r'-?\d+\.?\d*(?:e-?\d+)?', expr)
    if num:
        try: vals[name] = float(num[-1]) if 'e' not in num[-1].lower() else float(num[-1])
        except: pass
norm = lambda s: re.sub(r'[^a-z0-9]', '', s.lower())
rmap = {norm(k):(k,v) for k,v in retail_map.items()}
mismatch=[]; matched=0
for n,v in vals.items():
    nn=norm(n)
    hit=None
    for k,(kn,kv) in rmap.items():
        if k==nn or (len(kn)>4 and (k.startswith(nn) or nn.startswith(k))):
            hit=(kn,kv); break
    if hit:
        matched+=1
        try:
            if abs(float(hit[1]) - v) > max(1e-6, abs(float(hit[1]))*1e-9):
                mismatch.append((n, v, hit[0], hit[1]))
        except: pass
print('clone constants parsed', len(vals), 'matched to retail', matched)
print('MISMATCHES:', len(mismatch))
for m in mismatch: print('  clone', m[0], '=', m[1], ' retail', m[2], '=', m[3])
unmapped = [k for k in retail_map if not any(norm(k)==norm(n) or (len(k)>4 and (norm(k).startswith(norm(n)) or norm(n).startswith(norm(k)))) for n in vals)]
print('retail keys with no clone constant:', len(unmapped))
print(sorted(unmapped)[:40])