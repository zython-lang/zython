"""Members of top-level structs in the parts of FOLDER become pub (they
were reached from the same file before the split). Only lines inside a
top-level `const X = struct {` ... `};` block, at 4 spaces."""
import re,sys,os
folder=sys.argv[1]
for f in os.listdir(folder):
    if not f.endswith('.zig'): continue
    p=os.path.join(folder,f); L=open(p).read().split('\n'); inside=False; ch=False
    for i,l in enumerate(L):
        if re.match(r'^(pub )?const \w+ = (extern |packed )?(struct|union|enum)\b.*\{$', l): inside=True; continue
        if inside and l.startswith('};'): inside=False; continue
        if inside:
            m=re.match(r'^    (inline )?fn ', l)
            if m: L[i]='    pub '+l[4:]; ch=True
            m=re.match(r'^    const \w+ = ', l)
            if m: L[i]='    pub '+l[4:]; ch=True
    if ch: open(p,'w').write('\n'.join(L)); print('pub members',f)
