"""Make every relative @import in the parts of FOLDER point at a file that
exists (the code moved one directory down)."""
import re,sys,os
folder=sys.argv[1]
parts=set(f for f in os.listdir(folder) if f.endswith('.zig'))
for f in parts:
    p=os.path.join(folder,f); s=open(p).read()
    def fix(m):
        kw=m.group(1); x=m.group(2)
        if x in ('std','builtin','root') or (kw=='import' and not x.endswith('.zig') and '/' not in x): return m.group(0)
        if os.path.exists(os.path.join(folder,x)): return m.group(0)
        if os.path.exists(os.path.join(folder,'..',x)): return '@'+kw+'("../'+x+'")'
        sys.exit('cannot resolve import %s in %s' % (x, p))
    s2=re.sub(r'@(import|embedFile)\("([^"]+)"\)',fix,s)
    if s2!=s: open(p,'w').write(s2); print('fixed',f)
