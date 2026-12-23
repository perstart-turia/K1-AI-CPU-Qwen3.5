#!/usr/bin/env python3
"""Probe slot-local prefix reuse with one resident llama-server."""
import json
import sys
from time import perf_counter
from urllib.request import Request, urlopen

BASE = 'http://127.0.0.1:18080'


def post(route, payload):
    return urlopen(Request(BASE + route, json.dumps(payload).encode(),
                           {'Content-Type': 'application/json'}), timeout=900)


def tokenize(prompt):
    with post('/tokenize', {'content': prompt, 'add_special': True}) as response:
        return json.load(response)['tokens']


def run(name, prompt, cache):
    payload = dict(prompt=prompt, id_slot=0, cache_prompt=cache, stream=True,
                   n_predict=16, temperature=0, top_k=1, seed=42)
    start = perf_counter()
    first, outputs, meta = None, [], None
    with post('/completion', payload) as response:
        for line in response:
            if not line.startswith(b'data:'):
                continue
            data = line[5:].strip()
            if data == b'[DONE]':
                break
            event = json.loads(data)
            output = event.get('content', '')
            if event.get('stop'):
                meta = event
            if output:
                if first is None:
                    first = perf_counter() - start
                outputs.append(output)
    if meta is None:
        raise RuntimeError(f'{name}: missing final event')
    result = dict(case=name, cache_prompt=cache, ttft_s=first, text=''.join(outputs),
                  timings=meta.get('timings'), tokens_cached=meta.get('tokens_cached'),
                  tokens_evaluated=meta.get('tokens_evaluated'), stop_type=meta.get('stop_type'))
    print(json.dumps(result, ensure_ascii=False), flush=True)
    return result


def prompt(document, code, question):
    return ('<|im_start|>system\nAnswer with the station code only.<|im_end|>\n'
            '<|im_start|>user\n' + document + f'\nStation code: {code}\n{question}'
            '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n')


def correct(result, expected):
    return result['ttft_s'] is not None and result['text'].strip() == expected


def main():
    smoke = run('short_smoke', prompt('Reference sheet.', 'ALPHA', 'What is the station code?'), False)
    if not correct(smoke, 'ALPHA'):
        print(json.dumps(dict(gate_pass=False, reason='short smoke')), flush=True)
        return 2
    lines = [f'Maintenance record {i:02d}: inspect the filter under normal lighting. '
             'If dust is present, remove it using the dry brush.' for i in range(38)]
    document = 'Reference sheet for a laboratory controller.\n' + '\n'.join(lines)
    first = prompt(document, 'ALPHA', 'Copy the value after Station code.')
    target = prompt(document, 'ALPHA', 'What is the station code?')
    changed = prompt(document, 'OMEGA', 'What is the station code?')
    lengths = [len(tokenize(s)) for s in (first, target, changed)]
    print(json.dumps(dict(target_lengths=lengths)), flush=True)
    run('prime', first, False)
    hit = run('hit_target', target, True)
    different = run('changed_target', changed, True)
    cold = run('cold_target', target, False)
    cn = (cold.get('timings') or {}).get('prompt_n')
    hn = (hit.get('timings') or {}).get('prompt_n')
    dn = (different.get('timings') or {}).get('prompt_n')
    gate = bool(cn and hn is not None and 0 <= hn <= cn * 0.5
                and dn is not None and dn > 0 and cold['ttft_s'] is not None
                and hit['ttft_s'] is not None and cold['text'].strip() == 'ALPHA'
                and hit['text'].strip() == 'ALPHA' and different['text'].strip() == 'OMEGA')
    print(json.dumps(dict(gate_pass=gate)), flush=True)
    return 0 if gate else 2


if __name__ == '__main__':
    sys.exit(main())
