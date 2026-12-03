import sys, os; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); from win_tp import *
# markers searched from ROOT to LEAF; the first one hit names the top-level cause
M=[('map frame: New tick (MapMetalLinkTarget.step)', ['MapMetalLinkTarget.step']),
   ('map frame: Today SKView render', ['SKView','SKDisplayLink','-[SKScene','CorpusPhysicsScene']),
   ('SwiftUI display link (ViewGraphDisplayLink)', ['ViewGraphDisplayLink']),
   ('other display link items', ['CA::Display::DisplayLinkItem::dispatch_']),
   ('CA commit (flush at end of update)', ['_UIApplicationFlushCATransaction','CA::Transaction::commit','CA::Transaction::flush']),
   ('events: AppKit/UIKit dispatch (sendEvent)', ['-[NSApplication(NSEventRouting) sendEvent:','-[NSApplication sendEvent:','-[UIApplication sendEvent:','UIEventDispatcher','_UIGestureEnvironment','-[UINSApplicationDelegate','__dispatchPreprocessedEventFromEventQueue','__processEventQueue','-[NSWindow(NSEventRouting) sendEvent:','_handleHIDEvent','-[NSWindow sendEvent:']),
   ('display timing observer (UINSSceneView)', ['UINSSceneView updateDisplayTiming','_installDisplayTimingRunLoopObserver']),
   ('NSApplication updateWindows', ['-[NSApplication updateWindows]']),
   ('UIKit update cycle (other)', ['_UIUpdateSequenceRunNext','UC::DriverCore']),
   ('SwiftUI / AttributeGraph (other)', ['AG::Graph','ViewGraph','GraphHost','SwiftUI']),
   ('tooltips timer', ['NSToolTipManager','NSViewDynamicToolTipManager']),
   ('events: NSEvent fetch/convert (nextEvent)', ['_DPSNextEvent','-[NSApplication(NSEventRouting) _nextEventMatchingEventMask','ReceiveNextEventCommon']),
]
def cause(bt):
    for name,keys in M:
        if any(k in f for f in bt for k in keys): return name
    return 'run loop / other'
def run_tp(run, extra=None):
    d,wall,a0,a1,fr,vit,by=window(run); ts=trace_start(run)
    o=pickle.load(open(run+'/tp.xml.pkl','rb'))
    t0=(a0+wall-ts)*1e9; t1=(a1+wall-ts)*1e9
    main=[r for r in o if r[2].startswith('Main Thread') and t0<=r[0]<=t1]
    return d,a0,a1,fr,vit,by,main
