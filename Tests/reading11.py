"""Synthetic geometry, historical anchors and stateless recovery. No real CLI calls."""
import os,sys,json,tempfile,runpy
from pathlib import Path
from types import SimpleNamespace as Args
import pymupdf as fitz

with tempfile.TemporaryDirectory(prefix='paperalong-11-') as work:
    os.environ['BANDU_HOME']=work
    path=Path(sys.argv[1]) if len(sys.argv)>1 else Path(__file__).resolve().parents[1]/'Source/bandu'
    module=runpy.run_path(str(path))
    api=module['generate'].__globals__
    api.update(output=lambda **kwargs:None,exe=Path('/fixture/runner'),agent='Test',choice='',engine='mock',effort='',used='')
    from flow import recover_notes
    from visuals import stale_crop
    def row(n,text,x,y,w):
        rect=[x,y,w,y+.015]
        return dict(id='p001-%02d'%n,page=1,text=text,rect=rect,lines=[rect])
    lines=[row(j+1,t,.15,.1+j*.021,w) for j,(t,w) in enumerate([
        ('• 第一项（超过十个不同条件，保持整行自然换行，',.821),
        ('本行恰好在一个中文词中间换行，折',.833),
        ('叠后不应出现空格，最后一行',.809),
        ('回到同一条说明）',.37),
        ('• 下一项不能和上一项合并。',.37),
        ('单独的短句。',.5)])]
    # A detached bullet glyph and body text are sometimes two physical spans.
    first=dict(lines[0],lines=[[.15,.10,.16,.115],[.18,.10,.821,.115]])
    assert len(api['merge_list_lines']([first]+lines[1:]))==3
    grouped=api['merge_list_lines'](lines)
    assert len(grouped)==3 and '折叠' in grouped[0]['text'] and len(grouped[0]['lines'])==4,grouped
    assert len(api['merge_list_lines']([row(1,'• left column',.1,.1,.46),row(2,'right column',.53,.121,.92)]))==2
    assert len(api['merge_list_lines']([row(1,'• first',.1,.1,.88),row(2,'2. second',.1,.121,.92)]))==2
    assert len(api['merge_list_lines']([row(1,'• first',.1,.1,.88),row(2,'new paragraph',.1,.18,.92)]))==2
    assert len(api['merge_list_lines']([row(1,'• short',.1,.1,.31),row(2,'adjacent short text',.1,.121,.34)]))==2
    assert len(api['merge_list_lines']([row(1,'• a full list item',.1,.1,.85),row(2,'Results and Discussion',.1,.121,.46)]))==2
    file=Path(work)/'fixture.pdf'
    with fitz.open() as doc:
        page=doc.new_page(width=600,height=800)
        page.insert_text((90,344),'Table 1: Synthetic chart with four labeled panels and a long title',fontsize=11)
        pix=fitz.Pixmap(fitz.csRGB,fitz.IRect(0,0,100,100),False);pix.clear_with(230)
        page.insert_image(fitz.Rect(90,372,510,632),pixmap=pix,keep_proportion=False)
        page.insert_text((90,650),'Caption underneath the raster image belongs to the combined chart.',fontsize=10)
        doc.save(file)
    b=dict(id='fake',title='Synthetic',path=str(file),pages=1,sha256=api['sha'](file))
    root=api['base']('fake')
    write=api['write']
    write(root/'visuals.json',dict(format=6,sha256=b['sha256'],items=[]))
    items=api['objects'](b,api['index'](b)['blocks'])
    assert len(items)==1 and items[0]['rect'][3]>=.79 and items[0]['rect'][1]<.43,items
    item=items[0];bad=dict(item,rect=[.1,.414,.9,.46])
    assert stale_crop(item,bad) and not stale_crop(item,item)
    key=item['id']
    old=api['snapshot']('first','','test','sample',[dict(ids=['p001-02'],claim='old',detail='')])
    old.update(insightIds={key:'before'},pendingInsights=[key])
    write(root/'history.json',dict(active='first',versions=[old]))
    write(root/'insights.json',dict(paper='fake',records=[dict(id='before',target=key,item=bad)]))
    write(root/'index.json',dict(layout=4,toc=[],blocks=lines,legacyVersions=['base'],legacyBlocks=lines[:2]))
    migrated=api['index'](b)
    assert api['edition_blocks'](migrated,'first')==lines
    assert api['edition_blocks'](migrated,'base')==lines[:2]
    assert not api['compatible'](migrated,old)
    assert migrated['mergedAnchors']['p001-02']=='p001-01'
    api['engine']='codex'
    def explain(q,**kwargs):
        assert '坐标轴' in q and '图例' in q
        assert len(kwargs['images'])==2 and fitz.Pixmap(kwargs['images'][0]).height>900
        return json.dumps(dict(kind='table',claim='说明',reading='图例',details='各分图')), 'test'
    api['run_reader']=explain
    for _ in range(2):api['insight'](b,Args(cmd='explain',target=key))
    assert len(api['read'](root/'insights.json',{})['records'])==2
    latest=api['select_version'](api['archive']('fake'))
    assert latest['units']==old['units'] and latest['insightIds'][key]!='before' and not latest['pendingInsights']
    print('Pass: wrapped lists, historical anchors, corrected image selection and single-chart retranslation')
    api['engine']='mock'
    paragraphs=[row(j+1,'Paragraph %d. This is a regular paragraph with enough words for reading.'%j,.1,.08+j*.06,.92) for j in range(4)]
    calls=[]
    def respond(q,**kwargs):
        if kwargs.get('usageRole')=='拾遗':
            context=json.loads(q.splitlines()[-1])
            missing=context['missing']
            calls.append(missing)
            assert any(r['note'] for r in context['context'])
            return json.dumps(dict(results=[dict(id=k,text='这段引出下一小节。' if k!='p001-04' else '',reason='原文残缺' if k=='p001-04' else '') for k in missing])),'mock'
        if kwargs.get('usageRole')=='译文':
            targets=json.loads(q.splitlines()[-1])['targets']
            return json.dumps(dict(translations=[dict(id=k,text='译文') for k,_ in targets])),'mock'
        if '"drafts":' in q:return json.dumps(dict(pairs=[dict(n=1,id='p001-01')])),'mock'
        return '【逐段伴读】\n首段讲解。','mock'
    api['run_reader']=respond
    for recover in (False,True):
        b['id']='retry'+str(recover)
        root=api['base'](b['id'])
        write(root/'index.json',dict(layout=5,toc=[],blocks=paragraphs))
        opts=Args(id=None,page=1,new=False,version=None,recover=recover,include_crop=[],prompt_overrides=False,translations_only=False,no_translation=False)
        try:api['generate'](b,opts)
        except ValueError as e:assert '未能可靠对齐' in str(e),e
        latest=api['select_version'](api['archive'](b['id']))
        assert len(latest['units'])==(3 if recover else 1)
        assert len(calls)==int(recover)
        if recover:
            assert latest['pendingReasons']=={'p001-04':'原文残缺'}
            assert latest['pendingIds']==['p001-04']
            assert calls[0]==['p001-02','p001-03','p001-04']
    opts.id='p001-01';opts.page=None
    api['generate'](b,opts)
    assert len(calls)==1
    assert not recover_notes('{"results":[{"id":"x","text":"x","reason":""},{"id":"x","text":"x","reason":""}]}',['x'],api['unique'])[0]
    print('Pass: opt-in recovery, no unnecessary calls, unknown and duplicate IDs rejected, unresolved source stays pending')
    # Translation runs in small batches. One bad batch keeps the earlier ones, and a later run fills only the gap.
    batches=[];broken=[True]
    def translator(q,**kwargs):
        if kwargs.get('usageRole')!='译文':return respond(q,**kwargs)
        ids=[k for k,_ in json.loads(q.splitlines()[-1])['targets']]
        batches.append(ids)
        if broken[0] and len(batches)==2:ids=ids[::-1]
        return json.dumps(dict(translations=[dict(id=k,text='译文 '+k) for k in ids])),'mock'
    api['run_reader']=translator
    b['id']='batches'
    root=api['base'](b['id'])
    write(root/'index.json',dict(layout=5,toc=[],blocks=[row(j+1,'Paragraph %d. This is a regular paragraph with enough words for reading.'%j,.1,.02+j*.04,.92) for j in range(20)]))
    opts=Args(id=None,page=1,new=False,version=None,recover=False,include_crop=[],prompt_overrides=False,translations_only=False,no_translation=False)
    try:api['generate'](b,opts)
    except ValueError as e:assert '第 2 / 3 批' in str(e) and '已保存先前批次' in str(e),e
    else:raise AssertionError('a reply with the wrong IDs must stop the run')
    edition=api['select_version'](api['archive'](b['id']))
    assert [len(x) for x in batches]==[8,8] and list(edition['translations'])==batches[0]
    prose=edition['units']
    assert len(prose)==1
    broken[0]=False;batches.clear()
    result=api['generate'](b,Args(version=None,translations_only=True))
    edition=api['select_version'](api['archive'](b['id']))
    assert result['version']==edition['id'] and edition['units']==prose,'completing translations must edit the edition in place'
    assert [len(x) for x in batches]==[8,4] and len(edition['translations'])==20
    assert edition['translations']['p001-03']=='译文 p001-03'
    batches.clear()
    assert '已完成' in api['generate'](b,Args(version=None,translations_only=True))['message'] and not batches
    assert api['read'](root/'history.json',{}) and api['compatible_translations'](api['index'](b),edition)==edition['translations']
    # With the switch off no translation request is sent, and the explicit fill still works.
    batches.clear();b['id']='optout'
    root=api['base'](b['id'])
    write(root/'index.json',dict(layout=5,toc=[],blocks=[row(j+1,'Paragraph %d. This is a regular paragraph with enough words for reading.'%j,.1,.02+j*.04,.92) for j in range(6)]))
    opts.no_translation=True
    try:api['generate'](b,opts)
    except ValueError as e:assert '未能可靠对齐' in str(e),e
    edition=api['select_version'](api['archive'](b['id']))
    assert edition['units'] and not edition.get('translations') and not batches
    api['generate'](b,Args(version=None,translations_only=True))
    assert len(api['select_version'](api['archive'](b['id']))['translations'])==6 and batches
    print('Pass: translation batches, ID check, partial save, resume without rewriting notes, opt-out sends no request')
