"""AJIMEE-Bench JWTD_v2/v1. Compare conversion from identical readings, not keystrokes."""
import json, statistics, subprocess, sys, time, urllib.request
import compare

work = compare.work
compare.limit = 32
rows = json.loads((work/'ajime.json').read_text())
for r in rows:
    r['left'] = r['context_text'][-40:]
    r['kana'] = ''.join(chr(ord(c)-96) if 'ァ' <= c <= 'ヶ' else c for c in r['input'])

def generate(kana, left):
    prompt = ('\uee02'+left if left else '')+'\uee00'+kana+'\uee01'
    params = dict(prompt=prompt, temperature=0, n_predict=160, cache_prompt=False)
    req = urllib.request.Request('http://127.0.0.1:18476/completion',json.dumps(params).encode(),
                                 {'Content-Type':'application/json'})
    start = time.perf_counter()
    with urllib.request.urlopen(req, timeout=10) as response:
        result = json.load(response)
    elapsed = (time.perf_counter()-start)*1000
    assert not result['truncated'] and result['stop_type'] != 'limit'
    return result['content'], elapsed

def naga():
    generate('キョウ','')
    with (work/'naga.jsonl').open('w') as out:
        for r in rows:
            word, ms = generate(r['input'],r['left'])
            plain = generate(r['input'],'')[0] if r['left'] else word
            print(json.dumps([word, ms, plain],ensure_ascii=False),file=out,flush=True)

def candidates():
    data = ''.join(r['left']+'\t'+r['kana']+'\n' for r in rows)
    result = subprocess.run(['.build/input-evaluation','--kana'],input=data,text=True,
                            stdout=subprocess.PIPE,check=True)
    uso = [json.loads(line) for line in result.stdout.splitlines() if line.startswith('[')]
    assert len(uso)==len(rows)
    scorer = subprocess.Popen([work/'target/release/score'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    with (work/'public.jsonl').open('w') as out:
        for r, words in zip(rows, uso):
            groups, latency = compare.convert(r['kana'],r['left'],kana=True)
            mozc = compare.beam(groups)
            assert all(not any(c in s for c in '\r\n\t') for s in mozc)
            print(r['left'], *mozc, sep='\t', file=scorer.stdin,flush=True)
            ms, scores = scorer.stdout.readline().split('\t')
            scores = json.loads(scores)
            print(json.dumps([words,mozc,compare.guarded(mozc,scores),latency,float(ms)],ensure_ascii=False),file=out,flush=True)
    scorer.stdin.close()
    assert scorer.wait()==0

def summary():
    results = [json.loads(x) for x in (work/'public.jsonl').read_text().splitlines()]
    naga = [json.loads(x) for x in (work/'naga.jsonl').read_text().splitlines()]
    assert len(rows)==len(results)==len(naga)==200
    for r,(uso,mozc,hybrid,t,score),(word,ms,plain) in zip(rows,results,naga):
        r.update(uso=uso,mozc=mozc,hybrid=hybrid,naga=[word],plain=[plain],ms=ms,score=score,space=t[1],collect=t[2])
    def hit(r,model,k=1):
        return bool(set(r[model][:k]).intersection(r['expected_output']))
    for name,subset in [('all',rows),('left',[r for r in rows if r['left']]),('none',[r for r in rows if not r['left']]),
                        ('short',[r for r in rows if len(r['input'])<=15]),('long',[r for r in rows if len(r['input'])>15])]:
        print(name,len(subset),{model:[sum(hit(r,model,k) for r in subset) for k in [1,5,32]] for model in ['uso','mozc','hybrid','naga','plain']})
    for base,new in [('mozc','hybrid'),('hybrid','naga'),('uso','naga'),('plain','naga')]:
        print(base,new,'gained/lost',sum(hit(r,new) and not hit(r,base) for r in rows),sum(hit(r,base) and not hit(r,new) for r in rows))
    for base in ['uso','mozc','hybrid']:
        for r in rows:
            original = r[base]
            r['added'] = list(dict.fromkeys(original[:1]+r['naga']+original[1:]))
        print(base, 'top 2/5 before and after', [[sum(hit(r,m,k) for r in rows) for k in [2,5]] for m in [base,'added']])
    for field in ['space','collect','score','ms']:
        vals = sorted(r[field] for r in rows)
        print(field,statistics.median(vals),vals[189],vals[-1],sum(v<=250 for v in vals))
    print('within 250ms with hybrid fallback',sum(hit(r,'naga' if r['ms']<=250 else 'hybrid') for r in rows))

if __name__ == '__main__':
    {'naga':naga,'candidates':candidates,'summary':summary}[sys.argv[1]]()
