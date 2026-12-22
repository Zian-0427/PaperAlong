#!/usr/bin/python3
"""Minimal offline runner with a deliberately slow second turn."""
import json,os,re,sys,time
q=sys.stdin.read()
if q.strip()=="Hello! Reply only OK.":
    print("OK")
elif '将全局导读对齐' in q:
    entries=json.loads(q.splitlines()[-1])['candidates']
    print(json.dumps(dict(target='guide',links=[entries[0][0]])))
elif '"drafts":' in q:
    data=json.loads(q.splitlines()[-1])
    print(json.dumps(dict(pairs=[dict(n=n,id=row[0]) for (n,t),row in zip(data['drafts'],data['original'])])))
elif '论文翻译员' in q:
    data=json.loads(q.splitlines()[-1])
    print(json.dumps(dict(translations=[dict(id=k,text='译文：'+text) for k,text in data['targets']]),ensure_ascii=False))
elif '【全局导读】' in q:
    assert '【逐段伴读】' not in q
    print("【全局导读】\n先看方法的假设，再看实验如何检验它。\n\n[[图 1@1]]")
else:
    time.sleep(float(os.getenv('DEMO_DELAY','0')))
    if os.getenv('DEMO_INTERRUPT'):sys.exit(7)
    if '【逐段伴读】' in q:
        print("【逐段伴读】")
        for n,para in enumerate(re.findall('^¶ (.+)',q,re.M)):
            print(f"这是第 {n+1} 段的示例讲解。这里是正文的细节。\n")
    if '【图表与公式】' in q:
        print("【图表与公式】")
        for name in re.findall(r'^(图 \d+|表 \d+|公式 \d+|算法 \d+)（第 \d+ 页）',q,re.M):
            print(name+"：先看图中的对照，再结合左侧原文，观察不同方法的表现。这里使用的是本地测试样例。\n")
