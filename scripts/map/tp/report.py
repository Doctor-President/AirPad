import sys, os; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); from classify import *
# 2d fast-core try: from investigator H's tools (ws-mac build/runs/2d-s3-H/tools). bench_1439.sh TP=1 runs:
#   xctrace export (time-profile table) → <run>/tp.xml; tp.py <run>/tp.xml → tp.xml.pkl; report.py <run> → tp-report.txt
#   (main-thread samples in the input block by cause, ms per frame, and the share on E cores from the "core" column).
for run in sys.argv[1:]:
    d,a0,a1,fr,vit,by,main=run_tp(run)
    c=collections.Counter(); e=collections.Counter(); rec=collections.Counter(); kd=0
    other=collections.Counter()
    for r in main:
        bt=r[5] or []; k=cause(bt); w=r[1]/1e6
        c[k]+=w
        if 'E Core' in r[3]: e[k]+=w
        for f in bt:
            if 'PerfRecorder' in f: rec[f[:90]]+=w; break
        if bt and ('kdebug' in bt[0]): kd+=w
        if k in ('run loop / other','events: NSEvent fetch/convert (nextEvent)'): other[' < '.join(bt[:4])[:170]]+=w
    tot=sum(c.values())
    print('==',run,'frames',fr,'total ms/f %.2f'%(tot/fr),'E-core share %.0f%%'%(100*sum(e.values())/tot))
    for k,v in c.most_common(): print('  %5.3f ms/f  (E %3.0f%%)  %s'%(v/fr,100*e[k]/v if v else 0,k))
    print('  PerfRecorder frames anywhere: %.3f ms/f ; leaf kdebug: %.3f ms/f'%(sum(rec.values())/fr,kd/fr))
    for k,v in rec.most_common(6): print('     rec: %.3f %s'%(v/fr,k))
    for k,v in other.most_common(10): print('     other/fetch: %.3f %s'%(v/fr,k))
