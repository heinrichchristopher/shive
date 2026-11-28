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
def php_fmt(x):
    x=x.replace("\\'","'").replace('\\"','"')
    return re.sub(r'\{\$[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])*','%s',x)
def php_messages(f):
    # PHP: the strings of validation errors, API failures and thrown errors (the GUI shows them)
    q=r"(?:\$e\[\]\s*=|\$err\[\]\s*=|return|fail\(|\$warn\[\]\s*=|\$warnings\[\]\s*=|\$errors\[\]\s*=|throw new \w+\(|'error'\s*=>|'hint'\s*=>|'msg'\s*=>)\s*"
    for n,line in enumerate(open(f),1):
        for rx in (q+r"'((?:[^'\\]|\\.)*)'", q+r'"((?:[^"\\]|\\.)*)"'):
            for m in re.finditer(rx,line):
                rest=line[m.end():].strip()
                if rest=='' or rest.startswith('.'): continue   # continued by concatenation: not a whole message
                yield n,php_fmt(m.group(1))
echo_dq=re.compile(r'\b(?:echo|printf)\s+(?:-n\s+)?(?=")')
echo_sq=re.compile(r"\b(?:echo|printf)\s+(?:-n\s+)?'((?:[^'\\]|\\.)*)'([^;|]*)")
for f in sys.argv[1:]:
    if f.endswith('.php'):
        if f.endswith('/i18n.php'): continue   # the translator itself
        for n,F in php_messages(f):
            if re.search(r'[A-Za-z]{3,}\s+[A-Za-z]{2,}',F) and not F.lstrip().startswith(('#','<','/')) and F.strip()!='%s': res.setdefault(F,f"{f.split('/')[-1]}:{n}")
        continue
    for n,line in enumerate(open(f),1):
        # "echo '...' >&2" - how the scripts report to the GUI where die/msg do not apply
        for m in echo_dq.finditer(line):
            c,i=dq_string(line,m.end())
            if '>&2' not in re.split(r'[;|]',line[i:])[0]: continue
            F=fmt(c)
            if re.search(r'[A-Za-z]{3}\s+[A-Za-z]{2,}',F) and F.strip()!='%s': res.setdefault(F,f"{f.split('/')[-1]}:{n}")
        for m in echo_sq.finditer(line):
            if '>&2' not in m.group(2): continue
            F=fmt(re.sub(r'\$\{[^}]*\}|\$\([^)]*\)|\$[A-Za-z_][A-Za-z0-9_]*','\x00',m.group(1)))
            if re.search(r'[A-Za-z]{3}\s+[A-Za-z]{2,}',F) and F.strip()!='%s': res.setdefault(F,f"{f.split('/')[-1]}:{n}")
for F,w in res.items(): print(f"{w}\t{F}")
