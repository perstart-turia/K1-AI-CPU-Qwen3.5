#!/usr/bin/env python3
"""Paired retrieval from a fixed synthetic operations manual."""
import json
from pathlib import Path
import sys

from finals_prefix_gate import run, tokenize

FACTS = {
    3: ('When replacing the intake filter, record the service ticket FILTER17.',
        'Which service ticket should be recorded when replacing the intake filter?', 'FILTER17'),
    18: ('After the fan test, record the inspection ticket FAN28.',
         'Which inspection ticket is recorded after the fan test?', 'FAN28'),
    33: ('Before archiving the shift log, enter reference LOG39.',
         'Which reference is entered before archiving the shift log?', 'LOG39'),
}
SECTIONS = (
    'Inspect the panel under normal lighting and note any visible damage.',
    'Keep the work surface clean and place removed covers on the service cart.',
    'During the routine walk-around, mark each completed step on the sheet.',
    'File observations in the daily maintenance record before leaving the area.',
)


def make_prompt(manual, question):
    return ('<|im_start|>system\nUse the supplied manual. Reply with only the exact ticket or reference code.'
            '<|im_end|>\n<|im_start|>user\n' + manual + '\nQuestion: ' + question +
            '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n')


def main():
    manual = 'Operations manual for a fictional service station.\n' + '\n'.join(
        f'Section {i:02d}. ' + (FACTS[i][0] if i in FACTS else SECTIONS[i % len(SECTIONS)])
        for i in range(1, 43))
    questions = list(FACTS.items())
    results = []
    with Path('manual-inputs.jsonl').open('x', encoding='utf-8') as file:
        for index, (section, (_, question, expected)) in enumerate(questions):
            tag = f'manual-{index + 1:02d}'
            target = make_prompt(manual, question)
            prime = make_prompt(manual, questions[(index + 1) % len(questions)][1][1])
            length = len(tokenize(target))
            order = ('cold', 'hit') if index % 2 == 0 else ('hit', 'cold')
            print(json.dumps(dict(pair=tag, section=section, expected=expected, target=target,
                                  prime=prime, order=order, target_tokens=length)), file=file, flush=True)
            measured = {}
            for condition in order:
                if condition == 'hit':
                    run(tag + '-prime', prime, False)
                measured[condition] = run(tag + '-' + condition, target, condition == 'hit')
            cold, hit = measured['cold'], measured['hit']
            ct, ht = cold['timings'], hit['timings']
            valid = (ct['cache_n'] == 0 and ct['prompt_n'] == length and ht['cache_n'] > 0
                     and ht['cache_n'] + ht['prompt_n'] == length
                     and cold['ttft_s'] is not None and hit['ttft_s'] is not None)
            exact = cold['text'].strip() == hit['text'].strip() == expected
            results.append(valid and exact)
            print(json.dumps(dict(pair=tag, section=section, expected=expected, valid=valid,
                                  exact=exact, byte_equal=cold['text'] == hit['text'])), flush=True)
    return 0 if all(results) else 2


if __name__ == '__main__':
    sys.exit(main())
