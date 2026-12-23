#!/usr/bin/env python3
"""Measure summed streaming TTFT over fixed five-step manual sessions."""
import json
from pathlib import Path
import sys

from finals_manual_ab import SECTIONS, make_prompt
from finals_prefix_gate import run, tokenize

FILTER = 'Which ticket should be used for the current intake filter replacement?'
FAN = 'Which inspection ticket is recorded after the fan test?'


def manual(name, fan, offset):
    lines = [f'Operations manual for the {name} fictional service station.']
    for i in range(1, 43):
        fact = (f'After the fan test, record inspection ticket {fan}.' if i == 18
                else SECTIONS[(i + offset) % len(SECTIONS)])
        lines.append(f'Section {i:02d}. {fact}')
    return '\n'.join(lines)


def sequence(first, second, initial, updated, other, fan):
    def step(name, doc, code, question, expected):
        data = doc + f'\nCurrent intake filter replacement ticket: {code}.'
        text = make_prompt(data, question)
        return dict(step=name, prompt=text, expected=expected, target_tokens=len(tokenize(text)))
    return [step('open', first, initial, FILTER, initial),
            step('follow_up', first, initial, FAN, fan),
            step('status_update', first, updated, FILTER, updated),
            step('switch_manual', second, other, FILTER, other),
            step('return', first, updated, FILTER, updated)]


def main():
    a = manual('Harbor', 'FAN28', 0)
    b = manual('Summit', 'FAN49', 1)
    plans = (('harbor-first', sequence(a, b, 'FILTER17', 'FILTER28', 'FILTER52', 'FAN28'), ('off', 'on')),
             ('summit-first', sequence(b, a, 'FILTER52', 'FILTER31', 'FILTER17', 'FAN49'), ('on', 'off')))
    all_valid = True
    with Path('mixed-inputs.jsonl').open('x', encoding='utf-8') as inputs:
        for name, steps, order in plans:
            print(json.dumps(dict(sequence=name, order=order, steps=steps)), file=inputs, flush=True)
            measurements = {}
            for arm in order:
                # Force request one cold in both arms to isolate each sequence from the previous arm.
                measurements[arm] = [run(f'{name}-{arm}-{s["step"]}', s['prompt'], arm == 'on' and i > 0)
                                     for i, s in enumerate(steps)]
            valid = True
            correct = dict(off=0, on=0)
            equal = 0
            for i, step in enumerate(steps):
                cold, hit = (measurements[arm][i] for arm in ('off', 'on'))
                ct, ht = cold['timings'], hit['timings']
                n = step['target_tokens']
                valid &= (ct['prompt_n'] == n and ct['cache_n'] == 0 and ht['prompt_n'] + ht['cache_n'] == n
                          and (i > 0 or ht['cache_n'] == 0) and all(r['ttft_s'] is not None for r in (cold, hit)))
                for arm, r in (('off', cold), ('on', hit)):
                    correct[arm] += r['text'].strip() == step['expected']
                equal += cold['text'] == hit['text']
            sums = {arm: sum(r['ttft_s'] for r in rs) if all(r['ttft_s'] is not None for r in rs) else None
                    for arm, rs in measurements.items()}
            print(json.dumps(dict(sequence=name, valid=valid, correct=correct, byte_equal=equal,
                                  total_ttft_s=sums, reduction_pct=100*(1-sums['on']/sums['off']) if valid else None)),
                  flush=True)
            all_valid &= valid
    return 0 if all_valid else 2


if __name__ == '__main__':
    sys.exit(main())
