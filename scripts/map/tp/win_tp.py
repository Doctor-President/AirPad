import json,sys,os,pickle,datetime,re,collections,bisect
def window(run):
    d=json.load(open(os.path.join(run,'recording.json'))); wall=d.get('wallOffset',0)
    steps=[]
    for l in open(os.path.join(run,'rperf.txt')):
        m=re.match(r"^(\S+) (\S+) .* at (\d+)", l)
        if m: steps.append((int(m.group(3))/1000-wall, m.group(1)))
    tmap=min(t for t,n in steps if n=='view-map')
    after=sorted(t for t,n in steps if t>tmap+0.01); tin=after[0]-0.05
    inp=sorted(r[1] for r in d['inputs'] if r[2] in (1,4,5) and r[1]>=tin)
    a0,a1=inp[0],inp[-1]
    by=collections.defaultdict(list)
    for t,c,v in d['probe']: by[int(c)].append((t,v))
    ids=collections.Counter(int(v) for t,v in by[30] if a0<=t<=a1).most_common(1)
    vid=ids[0][0] if ids else None
    shown=sorted(t for t,v in by[32] if vid is not None and int(v)==vid+100000)
    if not shown: shown=sorted(t for t,v in by[20] if v>0)
    fr=sum(1 for t in shown if a0<=t<=a1)
    vit=[v for v in d['vitals'] if a0+1<=v[0]<=a1]
    by['shown']=shown
    return d,wall,a0,a1,fr,vit,by
def trace_start(run):
    import subprocess
    toc=subprocess.run(['xcrun','xctrace','export','--input',os.path.join(run,'tp.trace'),'--toc'],capture_output=True,text=True).stdout
    s=re.search(r'<start-date>(.*?)</start-date>',toc).group(1)
    return datetime.datetime.fromisoformat(s).timestamp()
