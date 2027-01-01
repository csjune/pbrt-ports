"""Instrument pre-optimization LLVM IR in a disposable Linux x64 lml project.

The supported dialect has one instruction per line (possibly continued),
single-line wrappers, ordinary labels, PHIs, br, switch, ret and unreachable. Reject unsupported CFGs
instead of treating unknown branches as straight-line code.
"""

import re


_NAME = r'[-\w.$]+'
_DEFINE = re.compile(rf'^define\s+.*?@({_NAME})\(')
_LABEL = re.compile(rf'({_NAME}):')
_BRANCH = re.compile(rf'br\s+i1\s+(%{_NAME}|true|false),\s+label\s+%{_NAME},\s+label\s+%{_NAME}(?:, .*)?')
_SWITCH = re.compile(rf'switch\s+(i\d+)\s+(%{_NAME}),\s+label\s+%{_NAME}\s*\[(.*)\](?:, .*)?')
_CASE = re.compile(rf'\s*(i\d+)\s+(-?\d+),\s+label\s+%{_NAME}')
_TERMINATORS = {'ret', 'br', 'switch', 'unreachable'}
# A counter store violates these claims, including at cross-module call sites.
_EFFECTS = re.compile(r'\bmemory\([^)]*\)|\b(?:speculatable|nosync)\b')

# All workers and processes write the same byte value. Atomic stores avoid
# data races. Volatile prevents dead-store removal even under full LTO.
_HIT = """
define internal void @__ir_cov.hit(i64 %index) nounwind alwaysinline {
entry:
  %base = load ptr, ptr @__ir_cov.base, align 8
  %slot = getelementptr i8, ptr %base, i64 %index
  store atomic volatile i8 1, ptr %slot monotonic, align 1
  ret void
}
"""


def runtime(size, fd):
    # lml/core Linux syscall ID 3 is mmap. MAP_SHARED avoids an exit hook:
    # error paths may use lml_exit directly instead of returning from main.
    return f"""
@__ir_cov.base = hidden global ptr null, align 8
define internal void @__ir_cov.init() nounwind {{
entry:
  %addr = call i64 @lml_linux_syscall6_by_id(i32 3, i64 0, i64 {size}, i64 3, i64 1, i64 {fd}, i64 0)
  %bad = icmp ugt i64 %addr, -4096
  br i1 %bad, label %failed, label %mapped
failed:
  call void @lml_exit(i32 125)
  unreachable
mapped:
  %base = inttoptr i64 %addr to ptr
  store ptr %base, ptr @__ir_cov.base, align 8
  ret void
}}
"""


def _hit(index):
    return f'  call void @__ir_cov.hit(i64 {index})\n'


def _arms(term, index):
    """Report distinct decisions, including switch cases sharing a successor."""
    if m := _BRANCH.fullmatch(term):
        slot = f'%__ir_cov.{index}'
        return ['true', 'false'], (
            f'  {slot} = select i1 {m[1]}, i64 {index}, i64 {index + 1}\n' + _hit(slot))
    if m := _SWITCH.fullmatch(term):
        ty, value, cases = m.groups()
        names, slot, code = ['default'], index, ''
        cases = cases.strip()
        while cases:
            case = _CASE.match(cases)
            if not case or case[1] != ty:
                raise ValueError(f'unsupported case: {cases[:120]}')
            n = index + len(names)
            name = f'%__ir_cov.{n}'
            code += (f'  {name}.test = icmp eq {ty} {value}, {case[2]}\n'
                     f'  {name} = select i1 {name}.test, i64 {n}, i64 {slot}\n')
            names.append(case[2])
            slot = name
            cases = cases[case.end():].strip()
        return names, code + _hit(slot)
    if term.startswith(('ret ', 'br label ', 'unreachable')):
        return [], ''
    raise ValueError(f'unsupported terminator: {term[:120]}')


def _blocks(lines, begin, end):
    """Yield non-comment instruction starts and their source offsets."""
    label, block = None, []
    for i in range(begin, end):
        text = lines[i].partition(';')[0].strip()
        if not text:
            continue
        if match := _LABEL.fullmatch(text):
            if block:
                yield label, block
            label, block = match[1], []
            continue
        # The current IR wraps some instruction operands and switch tables.
        if text.startswith(('[', '<', ']', '},')) or re.match(r'i\d+\s+', text):
            if not block:
                raise ValueError(f'unexpected continuation at {i+1}')
            block[-1][1] += ' ' + text
            continue
        if text.startswith('%'):
            lhs, eq, rhs = text.partition('=')
            if not eq or not re.fullmatch('%' + _NAME, lhs.strip()):
                raise ValueError(f'unsupported operand at {i+1}: {text[:80]}')
            text = rhs.strip()
        op = text.split()[0]
        if op in {'invoke', 'callbr', 'indirectbr', 'landingpad', 'resume', 'catchswitch'}:
            raise ValueError(f'unsupported {op} at {i+1}')
        block.append([i, text, op])
    if block:
        yield label, block


def _reachable(lines, begin, end):
    # The compiler may emit predecessor-free match fallthroughs containing
    # only "unreachable". Keep precisely the blocks reachable from entry.
    blocks = dict(_blocks(lines, begin, end))
    pending, reached = [next(iter(blocks))], set()
    while pending:
        name = pending.pop()
        if name in reached:
            continue
        reached.add(name)
        pending.extend(re.findall(rf'label\s+%({_NAME})', blocks[name][-1][1]))
    return [block for name, block in blocks.items() if name in reached]


def instrument(path, functions, start_index=0, *, include=lambda symbol: True, startup=None):
    """Modify one staged IR file. Return the next free bitmap offset."""
    lines = path.read_text().splitlines(keepends=True)
    index = start_index
    initialization = None
    additions = {}
    for i, line in enumerate(lines):
        if '__ir_cov.' in line:
            raise ValueError(f'counter name collision: {path}:{i+1}')
        if line.lstrip().startswith(('define ', 'declare ', 'attributes ')) or 'memory(' in line:
            # Never rewrite constants, comments or inline assembly.
            code, sep, comment = line.partition(';')
            if '"' not in code:
                lines[i] = _EFFECTS.sub('', code) + sep + comment
        if not line.startswith('define '):
            continue
        m = _DEFINE.match(line)
        if not m:
            raise ValueError(f'unsupported definition: {path}:{i+1}')
        name = m[1]
        count = include(name)
        if not count and name != startup:
            continue
        if lines[i].partition(';')[0].rstrip().endswith('}'):
            # Compact wrappers can put a call, conversion and return together.
            # Preserve the original line number for all of these instructions.
            head, body = lines[i].split('{', 1)
            statements = re.split(rf'\s+(?=%{_NAME}\s*=|ret\s)', body.split('}')[0].strip())
            if (name == startup or not statements[-1].startswith('ret ') or
                    not all(re.match(rf'(?:%{_NAME}\s*=|call\s)', x) for x in statements[:-1])):
                raise ValueError(f'unsupported compact function: {path}:{i+1}')
            lines[i] = head + '{\n' + _hit(index) + body
            blocks = [[index, i + 1, len(statements), i + 1, []]]
            functions.append({'name': name, 'line': i + 1, 'blocks': blocks})
            index += 1
            continue
        begin = i
        while not lines[begin].partition(';')[0].rstrip().endswith('{'):
            begin += 1
        end = next(j for j in range(begin + 1, len(lines)) if lines[j].partition(';')[0].strip() == '}')
        blocks = []
        for block in _reachable(lines, begin + 1, end):
            entry = next(j for j, _, op in block if op != 'phi')
            if name == startup and initialization is None:
                initialization = entry
            if not count:
                break
            last, term, op = block[-1]
            if op not in _TERMINATORS or any(item[2] in _TERMINATORS for item in block[:-1]):
                raise ValueError(f'unsupported block at {path}:{last+1}: {term[:80]}')
            arms, code = _arms(term, index + 1)
            # Preserve PHI adjacency and keep the terminator after its decision.
            if code:
                additions[last] = code
            additions[entry] = _hit(index) + additions.get(entry, '')
            blocks.append([index, block[0][0] + 1, len(block), last + 1, arms])
            index += 1 + len(arms)
        if count:
            if not blocks:
                raise ValueError(f'empty function {name}')
            functions.append({'name': name, 'line': i + 1, 'blocks': blocks})
    if startup and initialization is None:
        raise ValueError(f'no startup function {startup} in {path}')
    for i, snippet in additions.items():
        lines[i] = snippet + lines[i]
    if startup:
        lines[initialization] = '  call void @__ir_cov.init()\n' + lines[initialization]
    if index != start_index:
        if not startup:
            lines.append('\n@__ir_cov.base = external hidden global ptr\n')
        lines.append(_HIT)
    path.write_text(''.join(lines))
    return index
