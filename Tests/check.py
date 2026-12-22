import os,sys,time,json,subprocess,tempfile
from pathlib import Path
import pymupdf as fitz
here=Path(__file__).resolve().parent
cli=Path(sys.argv[1]).resolve()
runner=str(here/'runner.py')
sandbox=tempfile.TemporaryDirectory(prefix='paperalong-test-')
root=Path(sandbox.name).resolve()
env=dict(os.environ,BANDU_HOME=str(root),CODEX_HOME=str(root/'mock-codex'))
print('Isolated library',root,flush=True)
def call(*args,ok=True,extra=None):
    p=subprocess.run([cli,*args],text=True,capture_output=True,env=dict(env,**(extra or {})),timeout=240)
    if ok:
        assert p.returncode==0,(p.stderr,p.stdout[-700:])
        return json.loads(p.stdout.splitlines()[-1])
    assert p.returncode!=0,p.stdout
    return p.stderr
def create(path,title):
    with fitz.open() as doc:
        for n in (1,2):
            pg=doc.new_page(width=600,height=780)
            pg.insert_text((48,55),title,fontsize=21)
            pg.insert_text((48,115),"Abstract" if n==1 else "Methods",fontsize=15)
            pg.insert_text((48,155),"Each element of a document connects a concrete statement to the original evidence.")
            pg.draw_rect((50,200,540,290),color=(.1,.35,.39))
            pg.insert_text((48,320),f"Figure {n}: Reading time of three methods over a range of documents and text sizes.")
            pg.insert_text((48,390),"The second experiment tests the effect of a longer training schedule on text quality.")
            pg.insert_text((48,445),f"Table {n}: Comparison of quality and speed on the benchmark for each method.")
            pg.insert_text((58,470),"Method                  Baseline               Time")
            pg.insert_text((48,560),"The controlled comparison is necessary to understand which factors influence the result.")
            pg.insert_text((140,601),"y = f(x) + 1")
            pg.insert_text((520,601),f"({n})")
            if n==2:pg.insert_text((48,645),"References",fontsize=18)
        doc.set_metadata(dict(title=title));doc.save(path)
one=root/'A.pdf';two=root/'B.pdf';three=root/'C.pdf'
create(one,'Paper 10 | Sequential Reading')
create(two,'Paper 2 | How to Read a Table')
create(three,'Paper 7 | A Study of the Night Sky')
a=call('add','--progress',one)['imported']['ids'][0]
b=call('add',two,'--attachment',two)['ids'][0]
saved=call('list')
assert two.exists() and str(two) not in next(k['paths'] for k in saved if k['id']==b)
call('rename',a,'--','  - Paper  10   ')
assert '不能为空' in call('rename',a,' ',ok=False)
assert call('add',one)['duplicates']==1
call('sync')
updated=next(i for i in call('list') if i['id']==a)
assert updated['title']=='- Paper 10' and updated['originalTitle'].startswith('Paper 10')
assert updated['addedAt']==next(i['addedAt'] for i in saved if i['id']==a)
assert call('rename',a,updated['originalTitle'])['title']==updated['originalTitle']
assert set(i['title'] for i in call('list'))==set(i['title'] for i in saved)
ping=call('test-agent','--runner',runner)
assert ping['answer']=='OK' and ping['message']=='Hello → OK'
ping=call('test-agent','--runner',str(here/'codex'),'--reader-model','fixture','--effort','high')
assert ping['usage']=='共消耗 16 Token',ping
assert ping['model']=='fixture'  and ping['message']=='Hello → OK'
assert '不符' in call('test-agent','--runner','/bin/cat',ok=False)
assert '没有返回正文' in call('test-agent','--runner','/usr/bin/true',ok=False)
agy=root/'agy'
agy.write_text("""#!/usr/bin/python3
import json,sys
assert '--conversation' not in sys.argv
assert json.load(sys.stdin)=={'event':'user','message':{'content':'Hello! Reply only OK.'}}
print(json.dumps({'event':'result','result':{'status':'SUCCESS','response':'OK'}}))
""")
agy.chmod(0o700)
assert call('test-agent','--runner',str(agy),'--reader-model','fixture-low')['answer']=='OK'
print('Pass: source paths, ephemeral attachment cleanup, timestamps, duplicate, rename/reset, sync, ping')
assert call('prompt-settings','--paper',a)['mainText']['end']==2
visuals=call('visuals',a)['items']
print('Detected',[(v['page'],v['label']) for v in visuals])
assert [v['kind'] for v in visuals]==['figure','table','equation']*2
args=['generate',a,'--main-text','--runner',runner]
err=call(*args,'--version','',ok=False,extra={'DEMO_INTERRUPT':'1'})
assert '退出码 7' in err,err
v=call('versions',a)
assert v['versions'][0]['count']==0
guide=call('insights',a)['records']
assert len(guide)==1 and guide[0]['target']=='guide' and guide[0]['links']
res=call(*args,'--version',v['active'])
assert res['count']>1
records=call('insights',a)['records']
assert [v['target'] for v in records]==['guide']+[v['id'] for v in visuals]
assert '已完成' in call(*args,'--version',res['version'])['message']
print('Pass: guide checkpoint before any paragraphs, interrupted resume, no repeat guide, visual order')
rows=[r for r in call('read',a,'--paragraphs','--version',res['version'])['blocks'] if r['unit']]
assert rows and all(r['translation']==('译文：'+r['text']) for r in rows)
assert '已完成' in call('generate',a,'--main-text','--translations-only','--runner',runner,'--version',res['version'])['message']
print('Pass: faithful translation saved with the edition, nothing left to translate')
call('rename',a,'Read Together')
assert call('versions',a)['active']==res['version']
assert call('read',a,'--paragraphs')['units']
assert call('rename',a,updated['originalTitle'])['title']==updated['originalTitle']
print('Pass: preserved reading history')
result=call('generate',a,'--pages','1','--new','--runner',str(here/'codex'))
assert result['count']>0
parts=[r for r in call('insights',a)['records'] if r.get('edition')==result['version']]
assert [r['target'] for r in parts]==['guide']+[v['id'] for v in visuals if v['page']==1]
print('Pass: streamed guide then paragraphs and visuals, scoped to page 1, no duplicate images')

assert '阅读 · ' in result['usageDetail'] and '对齐 · ' in result['usageDetail'],result
import re
details=[int(x) for x in re.findall(r'· ([0-9]+) Token',result['usageDetail'])]
assert sum(details)>=64 and result['usage']==f'共消耗 {sum(details)} Token',result
for streaming in (True,True,False):
    question=json.dumps(dict(anchor='@paper',question='讲一讲这篇论文',progress=streaming,dialog='synthetic'))
    p=subprocess.run([cli,'ask',a,'--runner',str(here/'codex')],input=question,capture_output=True,text=True,env=env,timeout=30)
    assert p.returncode==0 and 'should-not-appear' not in p.stdout,(p.stdout,p.stderr)
    events=[json.loads(line) for line in p.stdout.splitlines()]
    final=events[-1]
    assert final['usage']=='共消耗 16 Token',final
    if streaming:
        content=lambda channel:''.join(e['delta'] for e in events if e.get('channel')==channel)
        assert content('commentary')=='核对原文。'
        assert content('answer')==final['answer']=='这是一条完整的追问回复。'
    else:assert len(events)==1
print('Pass: public messages, single complete answer, resumed usage, role subtotals and duplicate snapshots')
