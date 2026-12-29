"""Offline comparison against installed Mozkey's ordinary macOS Mozc session."""
import ctypes, json, math, re, time, subprocess, statistics, sys
from pathlib import Path

work = Path('.uso/compare')
limit = int(sys.argv[1]) if __name__ == '__main__' and len(sys.argv) > 1 else 8
assert limit in (8, 32)
call = ctypes.CDLL(str(work/'mozc.dylib')).mozc_call
buffer = ctypes.create_string_buffer(1024*1024)

# Minimal encoding for the fields used from protocol/{commands,candidate_window}.proto.
def var(x):
    return bytes([x]) if x < 128 else bytes([128 | (x & 127)]) + var(x >> 7)

def f(k, x):
    if isinstance(x, int):
        return var(k*8) + var(x)
    return var(k*8+2) + var(len(x)) + x

def parse(data):
    it = iter(data)
    def number(b):
        return b if b < 128 else (b & 127) + (number(next(it)) << 7)
    def fields():
        result = {}
        for b in it:
            tag = number(b)
            k, t = divmod(tag, 8)
            if t == 4:
                break
            if t == 0:
                v = number(next(it))
            elif t == 3:
                v = fields()
            else:
                size = number(next(it)) if t == 2 else {1:8, 5:4}[t]
                v = bytes(next(it) for _ in range(size))
            result.setdefault(k, []).append(v)
        return result
    return fields()

def send(command, sid=0, data=b''):
    request = f(1, command) + f(2, sid) + data + f(14, 0)
    n = call(request, len(request), buffer, len(buffer))
    if n < 0:
        raise RuntimeError(n)
    output = parse(buffer[:n])
    assert not any(output.get(11, []) + output.get(30, [])), output.keys()
    return output

def convert(keys, context='', kana=False):
    sid = send(1)[1][0]
    try:
        send(17, sid, f(9, f(23, 1)))
        send(5, sid, f(4, f(1, 22)+f(3, 1)))
        def key(event):
            return send(3, sid, f(3, event)+f(6, f(1, context.encode())))
        start = time.perf_counter()
        if kana:
            output = key(f(5, keys.encode()) + f(6, 1))
            assert ''.join(x[4][0].decode() for x in parse(output[5][0])[2]) == keys
        else:
            for c in keys:
                output = key(f(1, ord(c)))
        typed = time.perf_counter()
        output = key(f(3, 4))
        space = time.perf_counter()
        segments = parse(output[5][0])[2]
        top = [s[4][0].decode() for s in segments]
        groups = []
        for i, word in enumerate(top):
            if i:
                output = key(f(3, 7))
            words = [parse(x)[4][0].decode() for x in parse(output[14][0]).get(2, [])]
            groups.append(list(dict.fromkeys([word]+words))[:limit])
        return groups, [(typed-start)*1000, (space-typed)*1000, (time.perf_counter()-typed)*1000]
    finally:
        send(2, sid)

# Mozc exposes a candidate list per segment, not joint sentence scores.
# Retain the requested number of sentences by sum of zero-based local ranks, then lexicographic ranks.
def beam(groups):
    paths = [(0, (), '')]
    for group in groups:
        paths = sorted((cost+i, ranks+(i,), prefix+word)
                       for cost, ranks, prefix in paths for i, word in enumerate(group))[:limit]
    return list(dict.fromkeys(p[2] for p in paths))

def guarded(words, scores):
    def priority(i):
        skip = i > 0 and re.search('[^ぁ-ゖァ-ヺー一-鿿a-zA-Z0-9々。、]', words[i]) is not None
        return (skip, math.log1p(i) - scores[i])
    if re.search('[a-zA-Z0-9]', words[0]):
        return words
    return [words[i] for i in sorted(range(len(words)), key=priority)]

def main():
    rows = [json.loads(line) for line in (work/'uso.log').read_text().splitlines() if line.startswith('{')]
    assert len(rows) == 43
    scorer = subprocess.Popen([work/'target/release/score'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    times = []
    for trial in range(4):
        for row in rows:
            groups, latency = convert(row['keys'], row['context'])
            words = beam(groups)
            assert all(not any(ch in word for ch in '\t\r\n') for word in words)
            print(row['context'], *words, sep='\t', file=scorer.stdin, flush=True)
            elapsed, scores = scorer.stdout.readline().split('\t')
            scores = json.loads(scores)
            # Keep Mozc's prior: one log-score unit per place down the list.
            order = sorted(range(len(words)), key=lambda i: i-scores[i])
            hybrid = [words[i] for i in order]
            if trial:
                times.append(latency+[float(elapsed),latency[-1]+float(elapsed)])
                assert words == row['mozc'] and hybrid == row['hybrid'], row['keys']
            else:
                row.update(mozc=words,hybrid=hybrid,scores=scores,segments=groups)
    scorer.stdin.close()
    assert scorer.wait() == 0
    # Exploratory second pass: softer rank prior, no promotion of symbols
    # or substitutions for existing ASCII text. Never remove candidates.
    for row in rows:
        row['guarded'] = guarded(row['mozc'], row['scores'])
    (work/f'results-{limit}.json').write_text(json.dumps(rows, ensure_ascii=False, indent=2))
    for weight in [0, 0.5, 1, 2]:
        hits = 0
        for r in rows:
            order = sorted(range(len(r['mozc'])), key=lambda i: weight*i-r['scores'][i])
            hits += r['mozc'][order[0]] == r['expected']
        print('penalty',weight,hits)
    for r in rows:
        print(r['keys'],r['context'],r['expected'],*(r[m][0] for m in ['uso','mozc','hybrid','guarded']),sep=' | ')
    for kind in ['all','existing','nn','phrase','typo','context']:
        subset = [r for r in rows if kind=='all' or r['kind']==kind or
                  (kind=='existing' and r['kind'] not in ['nn','phrase'])]
        print(kind,len(subset),*[tuple(sum(r['expected'] in r[m][:n] for r in subset) for n in [1,5,limit])
                                 for m in ['uso','mozc','hybrid','guarded']])
    for name, values in zip(['typing','space','collect','score','combined'],zip(*times)):
        print(name,round(statistics.median(values),2),round(sorted(values)[int(len(values)*0.95)],2))

if __name__ == '__main__':
    main()
