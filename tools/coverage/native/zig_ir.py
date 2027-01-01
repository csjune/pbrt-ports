"""Instrument Zig 0.17.1's pre-optimization LLVM bitcode after llvm-dis.

Count defined functions and blocks owned by zig/src, including generic
instantiations, and observe br i1 / switch outcomes at the terminator.
"""

from __future__ import annotations

import json
from pathlib import Path
import re


def metadata(source: Path, root: Path):
    files, scopes, definitions, locations = {}, {}, {}, {}
    unsafe_attrs = set()
    with source.open() as stream:
        for line in stream:
            if line.startswith('attributes #') and re.search(r'\b(?:naked|speculatable|memory\()', line):
                unsafe_attrs.add(line.split()[1])
            if not line.startswith('!'):
                continue
            record = re.match(r'!(\d+) = (?:distinct )?!DI(\w+)\(', line)
            if not record:
                continue
            index, kind = record.groups()
            if kind == 'File':
                match = re.search(r'filename: "([^"]+)", directory: "([^"]*)"', line)
                if match:
                    path = (Path(match[2]) / match[1]).resolve()
                    if path.is_relative_to(root / 'src') and path.suffix == '.zig':
                        files[index] = path.relative_to(root.parent).as_posix()
            elif kind in ('Subprogram', 'LexicalBlock', 'LexicalBlockFile'):
                file = re.search(r'file: !(\d+)', line)
                if file:
                    scopes[index] = file[1]
                if kind == 'Subprogram' and file:
                    name = re.search(r'linkageName: "([^"]+)"', line) or re.search(r'name: "([^"]+)"', line)
                    start = re.search(r'line: (\d+)', line)
                    if name and start:
                        definitions[index] = (file[1], name[1], int(start[1]))
            elif kind == 'Location':
                match = re.search(r'line: (\d+), .*?scope: !(\d+)', line)
                if match and int(match[1]):
                    locations[index] = (match[2], int(match[1]))
    functions = {idx: (files[f], name, start) for idx, (f, name, start) in definitions.items()
                 if f in files}
    rows = {idx: (files[scopes[s]], row) for idx, (s, row) in locations.items()
            if scopes.get(s) in files}
    if not functions or not rows:
        raise ValueError('No project debug metadata. Check Zig version and -fno-strip.')
    return functions, rows, unsafe_attrs


def hit(slot, index):
    return (f'  %cov.ptr.{slot} = getelementptr i8, ptr %cov.base, i64 {index}\n'
            f'  store atomic volatile i8 1, ptr %cov.ptr.{slot} unordered, align 1\n')


def block(lines, first, file, rows, slot):
    # Insert behind all PHIs. Named SSA temporaries preserve unnamed IDs.
    i = 1
    while i < len(lines) and (' = phi ' in lines[i] or lines[i].startswith('    #dbg_')):
        i += 1
    prefix = '  %cov.base = load ptr, ptr @pbrt_hits, align 8\n' if first else ''
    prefix += hit(slot, slot)
    debug_rows = []
    for line in lines:
        location = re.search(r'!dbg !(\d+)', line)
        if location:
            path, row = rows.get(location[1], (None, None))
            if path == file:
                debug_rows.append(row)

    # Conditional edges are independent of block hits. A PHI can merge both
    # successors, so marking the successors alone would overstate coverage.
    arms, probes, end = [], '', len(lines)
    for n, line in enumerate(lines):
        if line.startswith(('  indirectbr ', '  invoke ', '  callbr ')):
            raise ValueError(f'Unexpected renderer terminator: {line}')
        if line.startswith('  br i1 '):
            cond = re.fullmatch(r'  br i1 (%[\w.$-]+|true|false), label .+\n', line)
            if not cond:
                raise ValueError(f'Unexpected conditional branch: {line}')
            end = n
            arms = ['false', 'true']
            probes = (f'  %cov.arm.{slot} = select i1 {cond[1]}, i64 {slot+2}, i64 {slot+1}\n'
                      + hit(slot + 1, f'%cov.arm.{slot}'))
        elif line.startswith('  switch '):
            switch = re.match(r'  switch (i\d+) (%[\w.$-]+), label .+ \[', line)
            if not switch:
                raise ValueError(f'Unexpected switch: {line}')
            end = n
            typ, cond = switch.groups()
            arms = ['default']
            index = slot + 1
            for case in lines[n + 1:]:
                if case.startswith('  ]'):
                    break
                arm = re.match(rf'    {typ} (-?\d+|true|false), label ', case)
                if not arm:
                    raise ValueError(f'Unexpected switch arm: {case}')
                arms.append(arm[1])
                arm_slot = slot + len(arms)
                probes += (f'  %cov.cmp.{arm_slot} = icmp eq {typ} {cond}, {arm[1]}\n'
                           f'  %cov.arm.{arm_slot} = select i1 %cov.cmp.{arm_slot}, '
                           f'i64 {arm_slot}, i64 {index}\n')
                index = f'%cov.arm.{arm_slot}'
            probes += hit(slot + 1, index)
    row = debug_rows[-1] if debug_rows else 0
    data = dict(slot=slot, lines=sorted(set(debug_rows)))
    if arms:
        data.update(arms=arms, line=row)
    return [*lines[:i], prefix, *lines[i:end], probes, *lines[end:]], data


def instrument(source: Path, output: Path, root: Path, mapping: Path):
    functions, rows, unsafe = metadata(source, root)
    entries, slots = [], 0
    with source.open() as src, output.open('w') as dst:
        for line in src:
            dst.write(line)
            if not line.startswith('define '):
                continue
            header = re.search(r'(#\d+) !dbg !(\d+) \{$', line)
            if not header:
                raise ValueError(f'Unexpected Zig function header: {line[:100]}')
            if header[2] not in functions:
                continue
            if header[1] in unsafe:
                raise ValueError(f'Unsupported function attributes: {line[:100]}')
            file, name, start = functions[header[2]]
            blocks, pending = [], []
            for body in src:
                if body.startswith('}') or re.match(r'^[-\w.$]+:', body):
                    if pending:
                        rewritten, data = block(pending, not blocks, file, rows, slots)
                        dst.writelines(rewritten)
                        slots += 1 + len(data.get('arms', []))
                        blocks.append(data)
                    if body.startswith('}'):
                        dst.write(body)
                        break
                    pending = [body]
                elif pending and (body.startswith(' ') or body == '\n'):
                    pending.append(body)
                else:
                    raise ValueError(f'Unexpected block syntax: {body[:100]}')
            if not blocks:
                raise ValueError(f'No blocks in {name}')
            entries.append(dict(file=file, name=name, start=start, blocks=blocks))
        dst.write('\n@pbrt_hits = external global ptr\n')
    if not entries or not any(e['file'] == 'zig/src/apps/pbrt_main.zig' for e in entries):
        raise ValueError('Missing Zig renderer entry')
    mapping.write_text(json.dumps(dict(slots=slots, functions=entries), separators=(',', ':')))
    return slots
