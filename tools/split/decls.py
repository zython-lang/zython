import re,sys
def decls(path):
    L=open(path).read().split('\n'); out=[]
    for i,l in enumerate(L):
        m=re.match(r'^(pub )?(inline )?(fn|const|var|test)\s+("?[\w ]+"?|\w+)',l)
        if m: out.append((i+1,m.group(3),m.group(4).strip('"'),l[:100]))
    return L,out
if __name__=='__main__':
    L,d=decls(sys.argv[1])
    for k,(ln,kind,name,txt) in enumerate(d):
        nxt=d[k+1][0] if k+1<len(d) else len(L)
        print(f"{ln:6d} {nxt-ln:5d} {kind:5s} {name}")
