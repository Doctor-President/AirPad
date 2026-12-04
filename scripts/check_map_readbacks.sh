#!/bin/zsh
# 2d · stage 1 · 1.9 — the Map's read-back lint. SpriteKit is a READER of the MapModel: it writes orb sprites and the
# camera node from the model and reads nothing back. This fails on any READ of `.position` / `.xScale` / `.yScale` /
# `userData` / `hasActions()` in CorpusPhysicsScene.swift outside the reader's write blocks and the named allow-list
# below (dead code with no caller — `Ops/design-refs/sweep-2d/dead-parts.md`, listed not ported; purely visual nodes;
# renderer-private drawing; the proof harness observing what was drawn; values that are not nodes at all).
#   scripts/check_map_readbacks.sh [file]      → "READBACKS PASS" (exit 0) or each offending line + "READBACKS FAIL" (exit 1)
# Comments and string literals are ignored (string interpolations are code). Writes (`x.position = …`, `+=`,
# `x.position.x -= …`, `x.userData?["k"] = …`) are not reads. `model.camera.position` / `.scale` are the model's.
set -uo pipefail
R=${0:A:h:h}
F=${1:-$R/AirPad/Views/Canvas/CorpusPhysicsScene.swift}
exec python3 -I - "$F" <<'PY'
import re, sys
path = sys.argv[1]
src = open(path, encoding='utf-8').read()

# ── Allow-list: (enclosing declaration, receiver regex, reason). The receiver is the expression the property is read on.
# A declaration matches if it is ANY enclosing func / var / init (so a closure or nested func inside it counts).
DEAD = 'dead code, no caller (dead-parts.md; listed, not ported)'
ALLOW = [
    # dead code (dead-parts.md): legacy zoom (#7), über-nodes / drill-down (#2), neighbourhood forces (#4), strand dimming (#1)
    ('centerAndZoomNode',        r'.*', DEAD),
    ('resetZoom',                r'.*', DEAD + ' (called, always returns early)'),
    ('drillIntoUberNode',        r'.*', DEAD),
    ('beginDrill',               r'uber', DEAD + ' (2d · 2.2: the drill-down\'s origin, moved out of CanvasView)'),
    ('updateUberNodeSprite',     r'.*', DEAD),
    ('addUberNodeSprite',        r'.*', DEAD),
    ('applyNeighborhoodForces',  r'.*', DEAD),
    ('checkConvergence',         r'.*', DEAD),
    ('applyStrandDimming',       r'.*', DEAD),
    ('orbBaseWidth',             r'node', 'non-orb fallback only (orbs return 2 × the layout radius); used by the dead zoom'),
    # the reader's write blocks: save / restore around a write (renderer mechanics, no Map maths)
    ('applyOrbSpriteSize',       r'sp', 'writer: SKSpriteNode.size is scaled, so the size is written at scale 1 and the scale put back'),
    # purely visual / renderer-private nodes and state (not Map truth; design §2a "what stays out of the model")
    ('restyleLabel',             r'titleNode', 'title node (renderer): is it the focal title'),
    ('updateNodeSprite',         r'titleNode', 'title node (renderer): its text, to rebuild on change'),
    ('updateNodeSprite',         r'shape', 'only to create the dictionary for the dead neighbourhood-id write (dead-parts #4)'),
    ('inkBox',                   r'container', 'title container (renderer): the set type\'s ink box'),
    ('syncOutlineEmphasis',      r'sp', 'Outline look (renderer-private): the saved stroke width while the ring doubles'),
    ('syncLayoutRings',          r'ring', '-AuraLayoutRings debug ring (visual): its radius'),
    ('panBenchMountT',           r'^$|^self$', 'the scene\'s own debug mount time (PanBench), not an orb'),
    ('writeMapLayout',           r'^t$', '-ExportMapLayout: the title node\'s drawn lines / ink (renderer output being exported)'),
    # observers of the DRAWN output (they measure what SpriteKit drew; reading the model would test the model with itself)
    ('drawnBodyLocalRadius',     r'sp', '-AuraSizeScript audit: the drawn sprite\'s own size vs the layout radius'),
    ('auditOrbSizes',            r'sp', '-AuraSizeScript audit: the drawn sprite\'s own size vs the layout radius'),
    ('debugRings',               r'^q$', 'proof harness (2d · 4.0): reads each ring as SpriteKit draws it, through its node chain (-MapRingsSelfTest)'),
    ('proofFrame',               r'sp|ring|^n$', 'proof harness: logs what the frame DREW (the replay compares drawn places / scales / alphas; the model is the reader\'s input)'),
    ('proofActionsRunning',      r'.*', 'proof harness: asserts no stray SpriteKit action runs anywhere (a guard, not Map state)'),
    ('debugLookInputs',          r'^t$', 'proof harness (2d · 5.1): -MapLookInputsSelfTest reads each title\'s ink as drawn (the focal title skipped, as restyleLabel does)'),
    # not nodes at all
    ('touchesEnded',             r'first|last', 'pan samples (touch positions), not nodes'),
]

# ── Lexer: blank out comments and string literal text, keep interpolations (\( … )) as code. Keeps line structure.
out = []; i = 0; n = len(src)
stack = []   # string contexts: ('s', None) single-line, ('m', None) multi-line, ('i', depth) inside an interpolation
def mode(): return stack[-1][0] if stack else 'c'
while i < n:
    ch = src[i]; m = mode()
    if m in ('c', 'i'):
        if src.startswith('//', i):
            j = src.find('\n', i); j = n if j < 0 else j
            out.append(' ' * (j - i)); i = j; continue
        if src.startswith('/*', i):
            j = src.find('*/', i + 2); j = n if j < 0 else j + 2
            out.append(''.join('\n' if c == '\n' else ' ' for c in src[i:j])); i = j; continue
        if src.startswith('"""', i):
            stack.append(('m', None)); out.append('   '); i += 3; continue
        if ch == '"':
            stack.append(('s', None)); out.append(' '); i += 1; continue
        if m == 'i':
            if ch == '(':
                stack[-1] = ('i', stack[-1][1] + 1)
            elif ch == ')':
                if stack[-1][1] == 0:
                    stack.pop(); out.append(' '); i += 1; continue
                stack[-1] = ('i', stack[-1][1] - 1)
        out.append(ch); i += 1; continue
    # inside a string literal
    if ch == '\\' and i + 1 < n:
        if src[i + 1] == '(':
            stack.append(('i', 0)); out.append('  '); i += 2; continue
        out.append('  '); i += 2; continue
    if m == 'm' and src.startswith('"""', i):
        stack.pop(); out.append('   '); i += 3; continue
    if m == 's' and ch == '"':
        stack.pop(); out.append(' '); i += 1; continue
    if m == 's' and ch == '\n':   # unterminated (shouldn't happen): recover
        stack.pop()
    out.append('\n' if ch == '\n' else ' '); i += 1
code = ''.join(out)
assert len(code) == len(src), 'lexer length drift'

# ── Enclosing declarations: a stack of (name, brace depth at which its body opened).
DECL = re.compile(r'\b(?:func\s+([A-Za-z_]\w*)|(?:var|let)\s+([A-Za-z_]\w*)\s*(?::[^={]*)?\{|(init)\s*[(?]|(deinit)\b|subscript)')
lines = code.split('\n')
decl_stack = []; depth = 0; pending = None
line_stack = []
for ln in lines:
    # names on this line, in order, with their column
    marks = [(mm.start(), next(g for g in mm.groups() if g) if any(mm.groups()) else 'subscript') for mm in DECL.finditer(ln)]
    mi = 0
    snapshot = [d[0] for d in decl_stack]
    for col, c in enumerate(ln):
        while mi < len(marks) and marks[mi][0] <= col:
            pending = marks[mi][1]; mi += 1
        if c == '{':
            depth += 1
            if pending:
                decl_stack.append((pending, depth)); pending = None
        elif c == '}':
            while decl_stack and decl_stack[-1][1] == depth:
                decl_stack.pop()
            depth -= 1
    # a protocol requirement / abstract decl without body would leave pending set; clear at the line end if no '{'
    if pending and '{' not in ln[ln.rfind(pending) if pending in ln else 0:]:
        pending = None
    line_stack.append(sorted(set(snapshot + [d[0] for d in decl_stack]), key=lambda x: 0) or ['<top>'])
if depth != 0:
    print(f'lexer: brace depth ended at {depth} (lint cannot attribute lines)'); print('READBACKS FAIL'); sys.exit(2)

# ── Reads.
RECV = r'((?:[A-Za-z_]\w*(?:\[[^\]]*\])?\??\.)*[A-Za-z_]\w*(?:\[[^\]]*\])?\??)'
PROP = re.compile(RECV + r'\.(position|xScale|yScale)\b')
UD = re.compile(r'(?:' + RECV + r'\.)?\buserData\b')
HA = re.compile(r'(?:' + RECV + r'\.)?\bhasActions\s*\(')
WRITE_AFTER = re.compile(r'\s*(?:=(?!=)|\+=|-=|\*=|/=)')
WRITE_XY = re.compile(r'\.[xy]\s*(?:=(?!=)|\+=|-=|\*=|/=)')
UD_WRITE = re.compile(r'\s*(?:=(?!=)|\?\[[^\]]*\]\s*=(?!=)|\[[^\]]*\]\s*=(?!=))')
MODEL = re.compile(r'(^|\.)model\.camera$')   # MapCamera values (the model's); a bare `camera` is SKScene's NODE

hits = []
for no, ln in enumerate(lines, 1):
    for rx, kind in ((PROP, 'prop'), (UD, 'userData'), (HA, 'hasActions')):
        for mm in rx.finditer(ln):
            recv = (mm.group(1) or '').rstrip('?')
            rest = ln[mm.end():]
            if kind == 'prop':
                if WRITE_AFTER.match(rest) or WRITE_XY.match(rest): continue
                if MODEL.search(recv): continue
                what = mm.group(2)
            elif kind == 'userData':
                if UD_WRITE.match(rest): continue
                what = 'userData'
            else:
                what = 'hasActions()'
            hits.append((no, recv, what))

bad = []; allowed = {}
for no, recv, what in hits:
    stack = line_stack[no - 1]
    short = re.sub(r'\[[^\]]*\]', '[…]', recv.split('.')[-1] if recv else '')
    ok = None
    for fn, rrx, why in ALLOW:
        if fn in stack and re.search(rrx, short):
            ok = (fn, why); break
    if ok: allowed.setdefault(ok, []).append(no)
    else: bad.append((no, recv, what, '/'.join(stack)))

src_lines = src.split('\n')
print(f'{path.split("/")[-1]}: {len(hits)} reads of .position/.xScale/.yScale/userData/hasActions; '
      f'{len(hits) - len(bad)} allow-listed, {len(bad)} not')
for (fn, why), nos in sorted(allowed.items(), key=lambda kv: kv[1][0]):
    print(f'  allow {fn:24s} {len(nos):2d}  lines {",".join(map(str, nos))}  — {why}')
for no, recv, what, st in bad:
    print(f'  READ-BACK {no}: {recv or "self"}.{what}  in {st}\n      {src_lines[no - 1].strip()[:160]}')
print('READBACKS ' + ('FAIL' if bad else 'PASS'))
sys.exit(1 if bad else 0)
PY
