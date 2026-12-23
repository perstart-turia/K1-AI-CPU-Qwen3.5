#!/usr/bin/env python3
"""Measure matched cold/hit requests on one resident 4B server per matrix."""
import json
from pathlib import Path
import sys

from finals_prefix_gate import correct, prompt, run, tokenize


CODES = ('ALPHA', 'OMEGA', 'GAMMA', 'DELTA', 'SIGMA', 'BETA')
QUESTIONS = ('What is the station code?', 'Which station code is listed?',
             'Give the station code from the reference.', 'Report the station code.',
             'Read the station code in the sheet.', 'Return the station code from the record.')


def emit(**record):
    print(json.dumps(record, ensure_ascii=False), flush=True)


def document(rows):
    return 'Reference sheet for a laboratory controller.\n' + '\n'.join(
        f'Maintenance record {i:03d}: inspect the filter under normal lighting. '
        'If dust is present, remove it using the dry brush.' for i in range(rows))


def measure(name, text, cache, memory_path, memory_output):
    try:
        with memory_path.open('r+b', buffering=0) as peak:
            peak.write(b'0')
            result = run(name, text, cache)
            peak.seek(0)
            reset_peak = int(peak.read())
    except OSError as exc:
        # Older kernels or non-root cgroups may expose only a lifetime peak.
        if 'result' not in locals():
            result = run(name, text, cache)
        reset_peak = None
        memory_error = str(exc)
    else:
        memory_error = None
    with memory_output.open('a', encoding='utf-8') as out:
        print(json.dumps(dict(case=name, request_window_peak_bytes=reset_peak,
                              service_lifetime_peak_bytes=int(memory_path.read_text()),
                              reset_error=memory_error)), file=out)
    return result


def main():
    group, memfile = sys.argv[1:]
    rows, count = {'1k': (38, 6), '3.5k': (132, 3)}[group]
    memory_path = Path(memfile)
    memory_output = Path('ab-memory.jsonl')
    doc = document(rows)
    passed = True
    with Path('ab-inputs.jsonl').open('x', encoding='utf-8') as inputs:
        for i in range(count):
            code = CODES[i]
            primer = prompt(doc, code, 'Copy the value after Station code.')
            target = prompt(doc, code, QUESTIONS[i])
            tokens = tokenize(target)
            order = ('cold', 'hit') if i % 2 == 0 else ('hit', 'cold')
            tag = f'{group}-{i + 1:02d}'
            print(json.dumps(dict(pair=tag, expected=code, target=target, primer=primer,
                                  order=order, target_tokens=len(tokens))), file=inputs, flush=True)
            answers = {}
            primer_result = None
            for condition in order:
                if condition == 'hit':
                    primer_result = measure(tag + '-prime', primer, False, memory_path, memory_output)
                answers[condition] = measure(tag + '-' + condition, target, condition == 'hit',
                                             memory_path, memory_output)
            cold, hit = answers['cold'], answers['hit']
            cn, hn = [a['timings']['prompt_n'] for a in (cold, hit)]
            cached = hit['timings'].get('cache_n', 0)
            full_cold = cn == len(tokens) and cold['timings'].get('cache_n', 0) == 0
            valid = (full_cold and cached > 0 and 0 < hn < cn and cached + hn == cn
                     and all(a['ttft_s'] is not None for a in (cold, hit)))
            cold_correct, hit_correct = correct(cold, code), correct(hit, code)
            byte_equal = cold['text'] == hit['text']
            ok = cold_correct and hit_correct and byte_equal
            passed = passed and valid and ok
            emit(pair=tag, order=order, expected=code, full_cold=full_cold, valid=valid,
                 cold_correct=cold_correct, hit_correct=hit_correct, byte_equal=byte_equal,
                 correct_and_equal=ok, prime_correct=correct(primer_result, code),
                 cold_prompt_n=cn, hit_prompt_n=hn, hit_cache_n=cached,
                 pair_pass=bool(valid and ok))
    return 0 if passed else 2


if __name__ == '__main__':
    sys.exit(main())
