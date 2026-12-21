import re, sys
src = open(sys.argv[1], encoding='utf-8').read()
out = []; i = 0; n = len(src)
while i < n:
    c = src[i]
    if src.startswith('--[[', i):
        j = src.find(']]', i); i = n if j < 0 else j + 2; continue
    if src.startswith('--', i):
        j = src.find('\n', i); i = n if j < 0 else j; continue
    if c in '"\'':
        j = i + 1
        while j < n and src[j] != c:
            if src[j] == '\\': j += 1
            if src[j] == '\n': print('unterminated string near offset', i); break
            j += 1
        out.append('""'); i = j + 1; continue
    out.append(c); i += 1
code = ''.join(out)
toks = re.findall(r'[A-Za-z_][A-Za-z0-9_]*|[(){}\[\]]', code)
depth = 0; pending_loop = 0; br = {'(':0,'{':0,'[':0}; pairs = {')':'(', '}':'{', ']':'['}
for t in toks:
    if t in ('function','if'): depth += 1
    elif t in ('for','while'): depth += 1; pending_loop += 1
    elif t == 'do':
        if pending_loop: pending_loop -= 1
        else: depth += 1
    elif t == 'repeat': depth += 1
    elif t in ('end','until'): depth -= 1
    elif t in br: br[t] += 1
    elif t in pairs: br[pairs[t]] -= 1
print('block depth at EOF:', depth, '| brackets:', br)
