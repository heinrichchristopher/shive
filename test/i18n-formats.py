#!/usr/bin/env python3
# Message formats of the shell scripts, for test/i18n.sh: the string arguments of die, add_error,
# add_warning, msg <level> and notify <level>, with $VAR / ${..} / $(..) / $((..)) turned into %s -
# exactly the sentences include/i18n.php has to recognise. Prints "<file>:<line>\t<format>".
import re,sys,glob
def dq_string(s,i):
    """s[i]=='"'; return (content, end_index) honouring $( ... ) nesting and escapes"""
    j=i+1; out=''; 
    while j<len(s):
        c=s[j]
        if c=='\\': out+=s[j:j+2]; j+=2; continue
        if c=='"': return out,j+1
        if s.startswith('$((',j):
            k=s.index('))',j)+2
            out+='\x00'; j=k; continue
        if s.startswith('$(',j):
            d=0;k=j+1;q=None
            while k<len(s):
                ch=s[k]
                if q:
                    if ch=='\\': k+=2; continue
                    if ch==q: q=None
                elif ch in '"\'': q=ch
                elif ch=='(': d+=1
                elif ch==')':
                    d-=1
                    if d==0: break
                k+=1
            out+='\x00'; j=k+1; continue
        if s.startswith('${',j):
            k=s.index('}',j); out+='\x00'; j=k+1; continue
        m=re.match(r'\$([A-Za-z_][A-Za-z0-9_]*|[0-9#?$!@*])',s[j:])
        if m: out+='\x00'; j+=len(m.group(0)); continue
        out+=c; j+=1
    return out,j
def fmt(x):
    x=x.replace('\\"','"').replace('\\$','$').replace('\\`','`')
    x=re.sub('\x00+','%s',x)
    return x
pat=re.compile(r'\b(die|add_error|add_warning|msg (?:error|warning|stop|info)|notify (?:normal|warning|alert))\s+(?=")')
res={}
for f in sys.argv[1:]:
    for n,line in enumerate(open(f),1):
        for m in pat.finditer(line):
            i=m.end(); k=0
            while i<len(line) and line[i]=='"' and k<2:
                c,i=dq_string(line,i); k+=1
                F=fmt(c)
                if re.search(r'[A-Za-z]{3}',F) and F.strip()!='%s': res.setdefault(F,f"{f.split('/')[-1]}:{n}")
                while i<len(line) and line[i]==' ': i+=1
                if not m.group(1).startswith('notify'): break
for F,w in res.items(): print(f"{w}\t{F}")
