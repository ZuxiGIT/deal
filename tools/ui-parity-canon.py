#!/usr/bin/env python3
"""Canonicalizes a dealui dump for byte-diffing.

The JVM's Map.copyOf iteration order (the action nominal numbering in the
generated session source) is randomized per process by the JDK's
immutable-collection hash salt, so the action-keyed arm ordering is normalized
to the sorted action-name order before comparison: nominal ids are renumbered
canonically, the UiAction declaration lines and the route/validate/nextState/
effectCommand arms are sorted by the canonical id, and the if/else-if chain
prefixes are reworded to match.
"""

import re
import sys


def canonicalize(text: str) -> str:
    mapping = {}
    for m in re.finditer(r'nominal(\d+)\?: app\.(\w+);', text):
        mapping[m.group(2)] = int(m.group(1))
    canonical = {mapping[n]: i for i, n in enumerate(sorted(mapping.keys()))}
    text = re.sub(r'nominal(\d+)', lambda m: 'nominal%d' % canonical[int(m.group(1))], text)
    for fn in ('route', 'actionRoute'):
        text = re.sub(fn + r'\((\d+), (\d+), (\-?\d+), (\-?\d+)\)',
            lambda m: '%s(%d, %d, %d, %d)' % (fn, canonical[int(m.group(1))],
                canonical[int(m.group(2))], int(m.group(3)),
                canonical[int(m.group(4))] if int(m.group(4)) >= 0 else -1), text)
    text = re.sub(r'updateId === (\d+)', lambda m: 'updateId === %d' % canonical[int(m.group(1))], text)
    text = re.sub(r'actionId === (\d+)', lambda m: 'actionId === %d' % canonical[int(m.group(1))], text)
    text = re.sub(r'valid(\d+)', lambda m: 'valid%d' % canonical[int(m.group(1))], text)
    lines = text.split('\n')
    si = None
    for i, l in enumerate(lines):
        if l.strip() == 'slot: number;':
            si = i
            break
    if si is not None:
        decl = [l for l in lines[si + 1:] if re.match(r'  nominal\d+\?: app\.\w+;', l)]
        others = [l for l in lines[si + 1:] if not re.match(r'  nominal\d+\?: app\.\w+;', l)]
        decl.sort()
        lines = lines[:si + 1] + decl + others
    text = '\n'.join(lines)

    def sort_runs(source, pattern, key):
        lines = source.split('\n')
        out = []
        run = []
        def flush():
            nonlocal run
            if run:
                run.sort(key=key)
                out.extend(run)
                run = []
        for l in lines:
            if re.match(pattern, l):
                run.append(l)
            else:
                flush()
                out.append(l)
        flush()
        return '\n'.join(out)

    def sort_chain(source, pattern, key):
        lines = source.split('\n')
        out = []
        run = []
        def flush():
            nonlocal run
            if run:
                run.sort(key=key)
                for idx, l in enumerate(run):
                    body = re.sub(r'^  (else if|if) \(', '', l)
                    run[idx] = ('  if ' if idx == 0 else '  else if ') + '(' + body
                out.extend(run)
                run = []
        for l in lines:
            if re.match(pattern, l):
                run.append(l)
            else:
                flush()
                out.append(l)
        flush()
        return '\n'.join(out)

    text = sort_chain(text, r'^  (?:if|else if) \(routeValue\.updateId === (\d+)\)',
        lambda a: int(re.match(r'^  (?:if|else if) \(routeValue\.updateId === (\d+)\)', a).group(1)))
    text = sort_chain(text, r'^  (?:if|else if) \(routeValue\.actionId === (\d+)\)',
        lambda a: int(re.match(r'^  (?:if|else if) \(routeValue\.actionId === (\d+)\)', a).group(1)))
    text = sort_runs(text, r'^  let valid(\d+): ',
        lambda a: int(re.match(r'^  let valid(\d+): ', a).group(1)))
    text = sort_runs(text, r'^  let nominal(\d+): ',
        lambda a: int(re.match(r'^  let nominal(\d+): ', a).group(1)))
    return text


if __name__ == '__main__':
    print(canonicalize(sys.stdin.read()), end='')
