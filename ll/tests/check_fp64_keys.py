"""Verify single-hit initialization and FP64 bounds in generated MBVH8 traversal."""
from pathlib import Path
import re
import sys


def function(ir: str, name: str) -> str:
    match = re.search(r'^define [^\n]*@' + name + r'\([^\n]*\{\n(.*?)^}', ir, re.M | re.S)
    if not match:
        raise ValueError(f'{name}: missing definition')
    return match[1]


def check(ir: str) -> None:
    # A single child must initialize all eight queue bytes. The old packed
    # distance keys could leave high bits of a stack slot uninitialized.
    order = function(ir, 'active_children')
    if not re.search(r'(%\w+) = zext i8 %mask to i64\s+ret i64 \1\b', order):
        raise ValueError('active_children: missing full-width single-hit mask')
    if '%result = or i64 %acc, %high' not in order or 'ret i64 %result' not in order:
        raise ValueError('active_children: incomplete multi-hit queue')
    if '%struct.SlabRes = type { i8, <8 x double> }' not in ir:
        raise ValueError('SlabRes: expected eight full-precision near distances')
    for suffix in ('tri', 'notri'):
        name = 'mbvh8_intersect_leaf_root_' + suffix
        body = function(ir, name)
        # Child masks and slab distances are now separate. Check both paths,
        # including an inclusive bound when the ray ends on the hit.
        for instruction in (
            '%order = call i64 @active_children(',
            '%queue = phi i64 [ %order,',
            '%first = trunc i64 %queue to i8',
            '%rest = lshr i64 %queue, 8',
            '%slab_t0 = extractvalue %struct.SlabRes %sr, 1',
            '%cur_tm = phi double [ %tmax_in,',
            '%vt = extractelement <8 x double> %slab_t0,',
            '%pruned = fcmp ogt double %vt, %cur_tm',
        ):
            if instruction not in body:
                raise ValueError(f'{name}: missing {instruction}')


if __name__ == '__main__':
    check(Path(sys.argv[1]).read_text(encoding='utf-8'))
    print('PASS: FP64 MBVH8 child masks and traversal distances')
