#!/usr/bin/env python3
"""Measure a mid- and late-document update against a cold target."""
import json
from pathlib import Path
import sys
from finals_prefix_gate import run, tokenize
from finals_manual_ab import make_prompt, SECTIONS


def manual(section, code):
    return 'Operations manual for a fictional service station.\n' + '\n'.join(
        f'Section {i:02d}. ' + (f'When replacing the intake filter, record service ticket {code}.'
                               if i == section else SECTIONS[i % len(SECTIONS)])
        for i in range(1, 43))


def main():
    question = 'Which service ticket should be recorded when replacing the intake filter?'
    good = True
    with Path('update-inputs.jsonl').open('x', encoding='utf-8') as f:
        for i, section in enumerate((3, 18, 39)):
            name = f'update-{section:02d}'
            previous, target = (make_prompt(manual(section, code), question)
                                for code in ('FILTER17', 'FILTER28'))
            old_ids, ids = tokenize(previous), tokenize(target)
            shared = next((j for j, (a, b) in enumerate(zip(old_ids, ids)) if a != b),
                          min(len(old_ids), len(ids)))
            order = ('cold', 'update') if i % 2 == 0 else ('update', 'cold')
            print(json.dumps(dict(pair=name, section=section, previous=previous, target=target,
                                  target_tokens=len(ids), shared_prefix_tokens=shared, order=order)),
                  file=f, flush=True)
            results = {}
            for condition in order:
                if condition == 'update':
                    results['prime'] = run(name + '-prime', previous, False)
                results[condition] = run(name + '-' + condition, target, condition == 'update')
            c, u, p = [results[k] for k in ('cold', 'update', 'prime')]
            ct, ut = c['timings'], u['timings']
            valid = (ct['cache_n'] == 0 and ct['prompt_n'] == len(ids)
                     and 0 <= ut['cache_n'] <= shared
                     and ut['cache_n'] + ut['prompt_n'] == len(ids)
                     and c['ttft_s'] is not None and u['ttft_s'] is not None)
            exact = p['text'].strip() == 'FILTER17' and c['text'].strip() == u['text'].strip() == 'FILTER28'
            good = good and valid and exact
            print(json.dumps(dict(pair=name, section=section, valid=valid, exact=exact,
                                  byte_equal=c['text'] == u['text'], shared_prefix_tokens=shared)), flush=True)
    return 0 if good else 2


if __name__ == '__main__':
    sys.exit(main())
