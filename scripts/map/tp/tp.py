#!/usr/bin/env python3
"""tp.py <run>/tp.xml: every sample row of an exported Time Profiler table (xctrace export, schema time-profile) →
<run>/tp.xml.pkl as (sample time ns, weight ns, thread, core, state, backtrace); report.py windows and classifies them."""
import sys, collections, xml.etree.ElementTree as ET
path=sys.argv[1]
byid={}
def resolve(e):
    r=e.get('ref')
    return byid[r] if r is not None else e
rows=[]
for ev,e in ET.iterparse(path, events=('end',)):
    i=e.get('id')
    if i is not None: byid[i]=e
    if e.tag=='row':
        rows.append(e)
out=[]
for row in rows:
    st=wt=th=bt=core=state=None
    for c in row:
        c2=resolve(c)
        if c.tag=='sample-time': st=int(c2.text)
        elif c.tag=='weight': wt=int(c2.text)
        elif c.tag=='thread': th=c2.get('fmt')
        elif c.tag=='core': core=c2.get('fmt')
        elif c.tag=='thread-state': state=c2.get('fmt')
        elif c.tag in ('backtrace','tagged-backtrace'):
            fr=[]
            for f in c2.iter('frame'):
                f2=resolve(f)
                if f2.tag=='frame': fr.append(f2.get('name') or f2.get('addr'))
            bt=fr
    out.append((st,wt,th,core,state,bt))
import pickle
pickle.dump(out, open(path+'.pkl','wb'))
print('rows',len(out))
