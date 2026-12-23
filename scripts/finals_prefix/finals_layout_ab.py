#!/usr/bin/env python3
"""Compare two prompt layouts for a manual with a mutable status field."""
import json
from pathlib import Path
import sys

from finals_manual_ab import SECTIONS, make_prompt
from finals_prefix_gate import run, tokenize

MANUAL = 'Operations manual for a fictional service station.\n' + '\n'.join(
    f'Section {i:02d}. {SECTIONS[i % len(SECTIONS)]}' for i in range(1, 43))
QUESTION = 'Which ticket should be used for the current intake filter replacement?'


def render(layout, code):
    status = f'Current intake filter replacement ticket: {code}.'
    fields = (status, MANUAL) if layout == 'status-first' else (MANUAL, status)
    return make_prompt('\n'.join(fields), QUESTION)


def main():
    passed = True
    with Path('layout-inputs.jsonl').open('x', encoding='utf-8') as out:
        for round_id, (old, new) in enumerate((('FILTER17', 'FILTER28'), ('FILTER28', 'FILTER31')), 1):
            layouts = ('status-first', 'manual-first') if round_id == 1 else ('manual-first', 'status-first')
            for layout in layouts:
                name = f'{round_id}-{layout}'
                previous, target = render(layout, old), render(layout, new)
                old_ids, ids = tokenize(previous), tokenize(target)
                shared = next((i for i, (a, b) in enumerate(zip(old_ids, ids)) if a != b),
                              min(len(old_ids), len(ids)))
                order = ('cold', 'update') if round_id == 1 else ('update', 'cold')
                print(json.dumps(dict(pair=name, layout=layout, cold_update_order=order,
                                      previous=previous, target=target, expected=new,
                                      target_tokens=len(ids), shared_prefix_tokens=shared)), file=out, flush=True)
                results = {}
                for condition in order:
                    if condition == 'update':
                        results['prime'] = run(name + '-prime', previous, False)
                    results[condition] = run(name + '-' + condition, target, condition == 'update')
                cold, update, prime = (results[k] for k in ('cold', 'update', 'prime'))
                ct, ut = cold['timings'], update['timings']
                valid = (ct['cache_n'] == 0 and ct['prompt_n'] == len(ids)
                         and 0 <= ut['cache_n'] <= shared and ut['cache_n'] + ut['prompt_n'] == len(ids)
                         and all(r['ttft_s'] is not None for r in results.values()))
                exact = prime['text'].strip() == old and cold['text'].strip() == update['text'].strip() == new
                print(json.dumps(dict(pair=name, layout=layout, valid=valid, exact=exact,
                                      byte_equal=cold['text'] == update['text'], shared_prefix_tokens=shared)), flush=True)
                passed = passed and valid and exact
    return 0 if passed else 2


if __name__ == '__main__':
    sys.exit(main())
