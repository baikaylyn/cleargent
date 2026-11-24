"""验证「自己训一个小模型」在这批数据上到底行不行。

纯 numpy 实现的多项式朴素贝叶斯，留一法交叉验证。
不装任何依赖，跑完就知道 13 项样本能不能训出可泛化的东西。
"""
import json, os, re
from collections import Counter, defaultdict

base = os.path.expanduser('~/Library/Application Support/ClearGent')
before = json.load(open('/tmp/last-scan.before.json'))
after = json.load(open(os.path.join(base, 'last-scan.json')))
after_by_name = {i['name']: i for i in after['items']}

# 标签用本地证据层的结果；被排除的项没有标签，不能进训练集
samples = []
for i in before['items']:
    r = after_by_name.get(i['name'])
    if not r:
        continue                       # 排除项无标签
    if r.get('confidence') != 'high':
        continue                       # 只取有确定身份的
    text = i['name'] + ' ' + ' '.join(i.get('evidence') or [])
    toks = [t for t in re.split(r'[._\-\s/]+', text.lower()) if len(t) >= 3]
    samples.append((toks, r['kind']))

labels = Counter(y for _, y in samples)
print('可训练样本:', len(samples))
print('类别分布:')
for k, v in labels.most_common():
    print(f'  {k:22} {v} 条')

if len(samples) < 3:
    raise SystemExit('样本太少，无法训练')

def train(train_set):
    vocab = set(t for toks, _ in train_set for t in toks)
    counts = defaultdict(Counter)
    totals = Counter()
    for toks, y in train_set:
        counts[y].update(toks)
        totals[y] += len(toks)
    prior = Counter(y for _, y in train_set)
    N = len(train_set)
    return vocab, counts, totals, prior, N

def predict(toks, model):
    vocab, counts, totals, prior, N = model
    best, best_score = None, None
    for y in prior:
        # 拉普拉斯平滑，词表大小加 1 防止除零
        score = prior[y] / N
        for t in toks:
            score *= (counts[y][t] + 1) / (totals[y] + len(vocab) + 1)
        if best_score is None or score > best_score:
            best, best_score = y, score
    return best

correct = 0
for idx, (toks, y) in enumerate(samples):
    train_set = samples[:idx] + samples[idx+1:]
    pred = predict(toks, train(train_set))
    ok = pred == y
    correct += ok
    print(f'  {y:22} -> 预测 {pred:22} {"✓" if ok else "✗"}')

print(f'\n留一法准确率: {correct}/{len(samples)} = {correct/len(samples):.0%}')
