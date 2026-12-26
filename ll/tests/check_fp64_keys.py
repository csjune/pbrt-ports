"""Reject partial stores to generated double traversal keys, even on zeroed stacks."""
from pathlib import Path
import re
import sys


def check(ir: str) -> None:
    # A key combines a double's 64 bits with a three-bit child number. All
    # eight lanes need the same slot width, even if sorting is bypassed.
    for suffix in ('tri', 'notri'):
        name = 'mbvh8_intersect_leaf_root_' + suffix
        body = ir.split('@' + name + '(', 1)[1].split('\n}', 1)[0]
        if '%keys = alloca [8 x i128]' not in body:
            raise ValueError(f'{name}: missing double key array')
        slots = re.findall(r'(%\w+) = getelementptr inbounds \[8 x (i\d+)\], ptr %keys,', body)
        if not slots or (suffix == 'tri' and ('%k0_p', 'i128') not in slots):
            raise ValueError(f'{name}: missing full-width single-hit key')
        for pointer, element in slots:
            accesses = re.findall(r'(?:load|store) (i\d+)[^\n]*?, ptr ' + pointer + r'\b', body)
            if element != 'i128' or not accesses or set(accesses) != {'i128'}:
                raise ValueError(f'{name}: {pointer} {element} accessed as {accesses}')


if __name__ == '__main__':
    check(Path(sys.argv[1]).read_text(encoding='utf-8'))
    print('PASS: FP64 MBVH8 traversal key widths')
