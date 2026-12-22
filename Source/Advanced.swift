import SwiftUI

private extension View {
    func readingBlock()->some View {
        let shape=RoundedRectangle(cornerRadius:12,style:.continuous)
        return padding(.horizontal,13).padding(.vertical,10).background(card,in:shape)
            .overlay(shape.strokeBorder(detailInk.opacity(0.075)).allowsHitTesting(false))
    }
}
private struct Option:Identifiable {
    let id,title,symbol:String
    init(_ key:String,_ name:String,_ icon:String){id=key;title=name;symbol=icon}
}
private let writingOptions=[
    Option("reading","逐段伴读","text.alignleft"),
    Option("guide","全局导读","book"),
    Option("visual","图表与公式","photo.on.rectangle"),
    Option("alignment","对齐 Agent","link"),
    Option("ask","追问","bubble.left.and.bubble.right"),
    Option("classify","论文分类","folder")
]
private let toolsOption=Option("tools","外部 Agent","square.on.square")
struct AdvancedOptions:View {
    @ObservedObject var s:Store
    @Environment(\.dismiss) private var dismiss
    @State private var key:String
    let quick:Bool
    @State private var fixed=[String:String]()
    @State private var mode:String
    @State private var fromPage:String
    @State private var toPage:String
    @State private var mainText:BodyCut?
    @State private var drafts=[String:String]()
    @State private var saved=[String:String]()
    @State private var defaults=[String:String]()
    @State private var scripts=[String:String]()
    @State private var waiting=false
    @State private var failure=""
    @State private var status=""
    @ObservedObject private var agent=ReadingAgent.shared
    @AppStorage("reader.recover") private var recover=false
    @AppStorage("reader.translate") private var translate=true
    enum Panel {case model,prompts,history}
    @State private var expanded:Panel?
    @State private var contentHeight:CGFloat=260
    @State private var preview=false
    @State private var confirmReset=false
    @State private var confirmCancel=false
    init(s:Store,initial:String,quick:Bool=false,expanded:Panel?=nil){
        self.quick=quick
        let initialRange=s.activeSpan
        _mode=State(initialValue:s.active.isEmpty ? "main":initialRange.mode)
        _fromPage=State(initialValue:String(initialRange.start))
        _toPage=State(initialValue:String(initialRange.end))
        _expanded=State(initialValue:expanded ?? (quick && !ReadingAgent.shared.ready ? .model:nil))
        self.s=s
        _key=State(initialValue:initial)
    }
    private var dirty:Bool {drafts != saved}
    private var empty:Option? {writingOptions.first{(drafts[$0.id] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}}
    private var custom:Bool {drafts[key] != defaults[key]}
    private var current:String {drafts[key] ?? ""}
    private var title:String {writingOptions.first{$0.id==key}?.title ?? toolsOption.title}
    private func fetch(save:Bool=false) {
        guard !waiting else{return}
        failure="";status="";waiting=true
        let data=save ? try? JSONEncoder().encode(["original":saved,"prompts":drafts]):nil
        var args=["prompt-settings"]
        if save {args.append("--save")}
        if quick,let b=s.book {args+=["--paper",b.id]}
        Job().run(args,data){result,error in
            waiting=false
            guard let f=result?.fixed,let d=result?.defaults,let a=result?.prompts,let t=result?.scripts,
                  writingOptions.allSatisfy({d[$0.id] != nil && a[$0.id] != nil && t[$0.id] != nil}) else{
                failure=error ?? "未能读取提示词"
                return
            }
            mainText=result?.mainText
            fixed=f;defaults=d;saved=a;drafts=a;scripts=t
            if save {status="已保存，下次生成时生效"}
        }
    }
    private func nav(_ opt:Option)->some View {
        Button {
            key=opt.id;status="";preview=false
        } label:{
            HStack(spacing:9) {
                Image(systemName:opt.symbol).frame(width:17)
                Text(opt.title).fontWeight(key==opt.id ? .semibold:.regular)
                Spacer(minLength:0)
                if saved[opt.id] != drafts[opt.id] {Circle().fill(accent).frame(width:6,height:6)}
            }.padding(.horizontal,11).frame(height:35)
                .foregroundStyle(key==opt.id ? accent:ink)
                .background(key==opt.id ? selectedTint:.clear,in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(key==opt.id ? .isSelected:[])
    }
    private var sidebar:some View {
        VStack(alignment:.leading,spacing:4) {
            Text("高级选项").font(.system(size:17,weight:.semibold)).padding(.leading,10).padding(.bottom,19)
            Text("提示词").font(.callout).foregroundStyle(muted).padding(.leading,10).padding(.bottom,3)
            ForEach(writingOptions){opt in nav(opt)}
            Divider().padding(.vertical,9)
            nav(toolsOption)
            Spacer()
        }.padding(.horizontal,12).padding(.top,22).frame(width:198).background(paper)
    }
    private var editor:some View {
        let id=key
        return VStack(alignment:.leading,spacing:12) {
            HStack(spacing:9){
                Text(title+"提示词").font(.system(size:17,weight:.semibold))
                Text(custom ? "自定义":"默认").font(.caption.weight(.medium))
                    .foregroundStyle(accent).padding(.horizontal,8).padding(.vertical,4).background(selectedTint,in:Capsule())
                Spacer()
                if custom {
                    Button("查看默认"){preview=true}.buttonStyle(.plain).foregroundStyle(accent)
                        .popover(isPresented:$preview){
                            VStack(alignment:.leading,spacing:14){
                                Text(title+" · 默认提示词").font(.headline)
                                ScrollView {Text(defaults[id] ?? "").textSelection(.enabled).lineSpacing(5).frame(maxWidth:.infinity,alignment:.leading)}
                            }.frame(width:415).frame(maxHeight:325).padding(18)
                        }
                }
                Tool(symbol:"doc.on.doc",hint:"复制提示词"){copy(current);status="已复制提示词"}
            }.frame(height:30)
            promptField(id)
            FixedInstructions(key:id,rules:fixed,compact:false).id(id)
            HStack(spacing:6) {
                Text(key=="classify" ? "用于 AI 整理论文和复制分类任务。":"保存后应用于所有论文。")
                    .font(.callout).foregroundStyle(muted)
                Spacer()
                Button("恢复默认"){confirmReset=true}.disabled(!custom)
            }
        }
    }
    private func promptField(_ id:String)->some View {
        TextEditor(text:Binding(get:{drafts[id] ?? ""},set:{drafts[id]=$0;status=""}))
                .id(id).font(.system(size:14)).lineSpacing(5).foregroundStyle(ink)
                .scrollContentBackground(.hidden).padding(10)
                .background(card,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(ink.opacity(0.16)))
                .accessibilityLabel(title+"提示词")
                .frame(minHeight:quick ? 108:120)
    }
    private var pages:Int {s.book?.pages ?? 1}
    private var range:ReadingSpan? {
        if mode=="full" {return .all(pages)}
        if mode=="body" {return s.activeSpan}
        if mode=="main" {
            guard let cut=mainText else{return nil}
            return ReadingSpan(start:1,end:cut.end,total:pages,mode:mode,stop:cut.stop,shared:cut.shared)
        }
        guard let start=Int(fromPage),let end=Int(toPage),start>=1,start<=end,end<=pages else{return nil}
        if start==1 && end==pages {return .all(pages)}
        return ReadingSpan(start:start,end:end,total:pages,mode:"custom")
    }
    private var changedRange:Bool {!s.active.isEmpty && range != nil && range != s.activeSpan}
    private func field(_ text:Binding<String>,_ name:String)->some View {
        TextField(name,text:text).textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
            .frame(width:54).accessibilityLabel(name)
    }
    private var bodyLabel:String {
        guard let cut=mainText else{return waiting ? "识别正文中…":"只读正文"}
        return "正文 · 第 "+(cut.end==1 ? "1":"1–\(cut.end)")+" 页"
    }
    private var rangeEditor:some View {
        VStack(alignment:.leading,spacing:9){
            HStack(spacing:8){
                Image(systemName:"doc.text").foregroundStyle(accent).frame(width:22)
                Text("伴读范围").fontWeight(.semibold)
                Spacer()
                Picker("伴读范围",selection:$mode){
                    Text(bodyLabel).tag("main")
                    Text("全文 · \(pages) 页").tag("full")
                    Text("自定义页码").tag("custom")
                    if s.activeSpan.mode=="body" {Text(s.activeSpan.label).tag("body")}
                }.labelsHidden().pickerStyle(.menu).fixedSize().disabled(waiting)
                    .onChange(of:mode){old,new in
                        if new=="custom",old=="main",let cut=mainText {fromPage="1";toPage=String(cut.end)}
                    }
            }.frame(minHeight:25)
            if mode=="custom" {
                HStack(spacing:6){
                    Text("第")
                    field($fromPage,"起始页")
                    Text("至")
                    field($toPage,"结束页")
                    Text("页")
                    Spacer()
                    if range != nil {Text("PDF 共 \(pages) 页").foregroundStyle(muted)}
                    else {Text("有效页码 1–\(pages)").foregroundStyle(.orange)}
                }.padding(.leading,30)
            } else if mode=="main",!waiting {
                if let cut=mainText {
                    Text("共 \(pages) 页，读到\(cut.reason)前。").font(.callout).foregroundStyle(muted).padding(.leading,30)
                } else {
                    Text("未识别到正文终点，请选全文或自定义页码。").font(.callout).foregroundStyle(.orange)
                }
            }
        }.readingBlock()
    }
    private func block<Content:View>(_ panel:Panel,_ title:String,_ symbol:String,_ value:String,
                                     @ViewBuilder contents:()->Content)->some View {
        let open=expanded==panel
        return VStack(alignment:.leading,spacing:11) {
            Button{expanded=open ? nil:panel} label:{
                HStack(spacing:8){
                    if panel == .model {RoleMark(.tutor,size:22)}
                    else {Image(systemName:symbol).foregroundStyle(accent).frame(width:22)}
                    Text(title).fontWeight(.semibold).fixedSize()
                    Spacer(minLength:8)
                    Text(value).font(.callout).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
                    Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
                        .rotationEffect(.degrees(open ? 180:0)).foregroundStyle(muted)
                }.frame(minHeight:23).contentShape(Rectangle())
            }.buttonStyle(TouchStyle(scale:0.987)).accessibilityValue(open ? "已展开":"已收起")
            if open {
                Divider()
                contents().transition(.opacity.combined(with:.offset(y:-4)))
            }
        }.readingBlock().respond(to:open,with:Motion.slide).id(panel)
    }
    private var prompts:some View {
        Group {
            if !saved.isEmpty {
                HStack {
                    Picker("编辑提示词",selection:$key){
                        ForEach(writingOptions.prefix(4)){item in Text(item.title).tag(item.id)}
                    }.pickerStyle(.menu).labelsHidden().fixedSize().onChange(of:key){_,_ in status=""}
                    Spacer()
                    if saved[key] != drafts[key] {
                        Button("还原这项"){drafts[key]=saved[key];status=""}.buttonStyle(.link)
                    }
                    if dirty {
                        Button("保存为常用"){fetch(save:true)}.disabled(empty != nil || waiting)
                            .help("应用于以后的论文，未保存的修改仅用于本次生成")
                    }
                }
                promptField(key).frame(height:118).disabled(waiting)
                FixedInstructions(key:key,rules:fixed,compact:true,span:range).id(key)
            }
        }
    }
    private var modelValue:String {
        if agent.test != nil {return "等待模型回复…"}
        if !agent.ready {return "请选择可用模型"}
        return agent.caption+(agent.hasModel && agent.effort != "default" ? " · "+effortName(agent.effort):"")
    }
    private var promptsValue:String {
        if dirty {return "本次已修改"}
        return writingOptions.prefix(4).contains(where:{saved[$0.id] != defaults[$0.id]}) ? "自定义":"默认"
    }
    private func quickBlocks(_ plan:ReadingPlan)->some View {
        VStack(alignment:.leading,spacing:8){
            if plan.hasVersion {
                VStack(alignment:.leading,spacing:6){
                    HStack(spacing:7){
                        Image(systemName:plan.readThrough ? "checkmark.circle.fill":"book")
                            .foregroundStyle(accent)
                        Text(plan.summary).font(.system(size:13,weight:.medium)).foregroundStyle(detailInk)
                    }
                }.padding(.horizontal,6).padding(.bottom,5)
            }
            rangeEditor
            block(.model,"模型","",modelValue){AgentSettings(agent:agent,embedded:true)}
            block(.prompts,"提示词","text.alignleft",promptsValue){prompts}
            VStack(alignment:.leading,spacing:5){
                Toggle("同时生成译文",isOn:$translate).toggleStyle(.switch).controlSize(.small)
                    .font(.system(size:13,weight:.medium)).tint(accent)
                Text("伴读时顺便生成每段的忠实译文，会多一轮请求。关闭后可随时在伴读栏点「补全译文」。")
                    .font(.caption).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:5){
                Toggle("启用拾遗 Agent",isOn:$recover).toggleStyle(.switch).controlSize(.small)
                    .font(.system(size:13,weight:.medium)).tint(accent)
                Text("伴读结束后，结合上下文补讲漏段。遇到重复或过渡段，会简要说明为什么可以略读。仅在需要补讲时额外消耗 Token。")
                    .font(.caption).foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
                if let reasons=s.edition?.pendingReasons,
                   let key=plan.missing.first(where:{reasons[$0] != nil}),let reason=reasons[key] {
                    Text("待补读 · "+(s.byID[key].map{"第 \($0.page) 页 · "} ?? "")+reason)
                        .font(.caption).foregroundStyle(detailInk).lineLimit(2).help(reason)
                }
            }.padding(.horizontal,10).padding(.vertical,5)
            if !s.editions.isEmpty {
                let index=s.editions.firstIndex(where:{$0.id==s.active}) ?? 0
                block(.history,"版本与进度","clock.arrow.circlepath","v\(index+1)  ·  共 \(s.editions.count) 版"){
                    HistoryPanel(s:s)
                    if let run=s.readingRun,run.versionID==s.active,run.title==s.book?.title {
                        Divider()
                        RunDetail(run:run)
                    }
                }
            }
            if !failure.isEmpty {
                Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)
                Button("重新读取"){fetch()}
            } else if let item=empty,!saved.isEmpty {Text(item.title+"提示词不能为空").foregroundStyle(.orange)}
            else if !status.isEmpty {Text(status).font(.callout).foregroundStyle(accent)}
        }.padding(14)
    }
    private func submit(newVersion:Bool) {
        guard let selectedRange=range else{return}
        let values=drafts.filter{["reading","guide","visual","alignment"].contains($0.key)}
        dismiss()
        s.generate(fresh:newVersion,overrides:values,range:selectedRange)
    }
    private func footer(_ plan:ReadingPlan)->some View {
        let unavailable=waiting || range==nil || empty != nil || s.isGenerating || saved.isEmpty || !s.busy.isEmpty || !agent.ready || agent.test != nil || s.index.blocks.isEmpty
        return HStack(spacing:14) {
            if plan.hasVersion && !changedRange {
                if waiting {ProgressView().controlSize(.small)}
                else if !plan.finished {
                    Button{submit(newVersion:false)}label:{
                        Label(plan.action,systemImage:"text.badge.plus").font(.callout)
                    }.buttonStyle(.plain).foregroundStyle(muted).disabled(unavailable)
                        .help((plan.detail(s) ?? "仅补充本版缺少的内容")+"\n保留已有讲解")
                }
                Spacer(minLength:0)
                Button("生成新版"){submit(newVersion:true)}.buttonStyle(.plain).foregroundStyle(detailInk)
                    .disabled(unavailable).help("按当前设置重新生成，保留原版")
                Button(dirty ? "取消":"完成"){dismiss()}.buttonStyle(PrimaryAction()).keyboardShortcut(.cancelAction)
            } else {
                if waiting {ProgressView().controlSize(.small)}
                else {Text(changedRange ? "范围已变，保留原版":"先生成全局导读").font(.callout).foregroundStyle(muted)}
                Spacer(minLength:0)
                Button("取消"){dismiss()}.buttonStyle(.plain).foregroundStyle(muted).keyboardShortcut(.cancelAction)
                Button{submit(newVersion:changedRange)}label:{
                    HStack(spacing:6){
                        LeafCompanions(width:37)
                        Text(changedRange ? "生成新版":"一键伴读").fontWeight(.semibold)
                    }.padding(.leading,8).padding(.trailing,14).frame(height:34)
                }.buttonStyle(CompanionButtonStyle()).disabled(unavailable).opacity(unavailable ? 0.55:1)
            }
        }.padding(.horizontal,18).frame(height:56).background(card)
    }
    private var quickEditor:some View {
        let plan=s.readingPlan
        return VStack(spacing:0){
            ScrollViewReader {proxy in
                ScrollView {
                    quickBlocks(plan).background(GeometryReader{g in
                        Color.clear.onChange(of:g.size.height,initial:true){_,height in contentHeight=height}
                    })
                }.frame(height:min(contentHeight,410)).scrollBounceBehavior(.basedOnSize)
                    .onChange(of:expanded,initial:true){_,panel in
                        if let panel {DispatchQueue.main.async {proxy.scrollTo(panel,anchor:.top)}}
                    }
            }
            Divider()
            footer(plan)
        }.frame(width:412).background(paper).font(.system(size:13)).tint(accent).foregroundStyle(ink)
            .onAppear{if saved.isEmpty {fetch()}}
    }
    private func task(_ label:String,_ scope:String,available:Bool=true)->some View {
        Button {
            let mode=scope.contains("classify") ? "classify":"reading"
            if let script=scripts[mode] {s.agent(scope,script:script);status="已复制"+label+"任务"}
        } label:{
            HStack {Text(label);Spacer();Image(systemName:"doc.on.doc").foregroundStyle(accent)}
                .padding(.horizontal,12).frame(height:33).background(paper,in:RoundedRectangle(cornerRadius:6)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available || dirty).accessibilityLabel("复制"+label+"任务")
    }
    private var externalTools:some View {
        VStack(alignment:.leading,spacing:6){
            Text("外部 Agent").font(.system(size:17,weight:.semibold)).frame(height:30)
            Text(dirty ? "保存提示词后即可复制任务。":"点击复制任务，粘贴到外部 Agent 中使用。")
                .foregroundStyle(muted).padding(.bottom,6)
            Text("逐段伴读").font(.callout).foregroundStyle(muted)
            task("当前段落","paragraph",available:s.selection != nil)
            task("本页伴读","page",available:s.book != nil)
            task("全文补充","all",available:s.book != nil)
            task("全文独立新版","new",available:s.book != nil)
            Text("论文分类").font(.callout).foregroundStyle(muted).padding(.top,6)
            task("未分类论文","classify")
            task("全库重新分类","reclassify")
            Spacer(minLength:2)
            HStack {
                Button("复制论文 ID"){if let b=s.book {copy(b.id);status="已复制论文 ID"}}.disabled(s.book==nil)
                Button("查看接口文档"){NSWorkspace.shared.open(resources.appendingPathComponent("Agent.md"))}
            }
        }
    }
    var body:some View {
        if quick {quickEditor} else {settings}
    }
    private var settings:some View {
        HStack(spacing:0){
            sidebar
            Divider()
            VStack(spacing:0){
                Group {
                    if saved.isEmpty {
                        if waiting {ProgressView()}else{Button("重新读取"){fetch()}}
                    }else if key=="tools" {externalTools}
                    else {editor}
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    .padding(20).disabled(waiting)
                Divider()
                HStack {
                    if !failure.isEmpty {Text(failure).font(.callout).foregroundStyle(.red).lineLimit(2).help(failure)}
                    else if !saved.isEmpty,let item=empty {Text(item.title+"提示词不能为空").foregroundStyle(.orange)}
                    else {Text(status.isEmpty && dirty ? "有未保存的修改":status).font(.callout).foregroundStyle(accent)}
                    Spacer()
                    Button(dirty ? "取消":"完成"){if dirty {confirmCancel=true}else{dismiss()}}.keyboardShortcut(.cancelAction)
                    if dirty {Button("保存"){fetch(save:true)}.buttonStyle(PrimaryAction()).keyboardShortcut("s").disabled(empty != nil)}
                }.padding(.horizontal,20).frame(height:56).disabled(waiting)
            }.background(card)
        }.frame(width:790,height:510).foregroundStyle(ink).tint(accent)
            .interactiveDismissDisabled(dirty || waiting)
            .onAppear{fetch()}
            .alert("恢复"+title+"的默认提示词？",isPresented:$confirmReset){
                Button("取消",role:.cancel){}
                Button("恢复默认"){drafts[key]=defaults[key];status=""}
            }message:{Text("只恢复这一项。点击保存后生效。")}
            .alert("放弃未保存的修改？",isPresented:$confirmCancel){
                Button("继续编辑",role:.cancel){}
                Button("放弃修改",role:.destructive){dismiss()}
            }
    }
}

private struct FixedInstructions:View {
    let key:String
    let rules:[String:String]
    let compact:Bool
    var span:ReadingSpan?=nil
    @State private var expanded=false
    @ObservedObject var agent=ReadingAgent.shared
    private var contents:String {
        let keys:[String]
        switch key {
        case "alignment":
            keys=["alignment"]+(agent.isCodex ? []:[agent.isAgy ? "agy":"cli"])
        case "ask","classify":keys=[key]
        default:keys=["reader",key]+(["guide","visual"].contains(key) && !agent.isCodex ? ["textOnly"]:[])
        }
        var lines=keys.compactMap{rules[$0]}
        if let span {
            if span.mode != "full",let rule=rules[key=="alignment" ? "mapRange":"readRange"] {
                lines.append(rule.replacingOccurrences(of:"{pages}",with:"第 "+span.pages+" 页")
                    .replacingOccurrences(of:"{count}",with:String(span.end-span.start+1)))
                if span.mode=="main",key != "alignment",let rule=rules["mainOnly"] {lines.append(rule)}
            } else if key != "alignment",let all=rules["allPages"] {lines.append(all)}
        }
        return lines.joined(separator:"\n\n")
    }
    @ViewBuilder private var text:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(contents).textSelection(.enabled)
            if key=="alignment" {
                DisclosureGroup("格式重试指令与 JSON 结构"){
                    Text([rules["retry"],rules["schema"]].compactMap{$0}.joined(separator:"\n"))
                        .font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                }
            }
        }.lineSpacing(3).font(.system(size:12)).foregroundStyle(muted)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            Button{if compact{expanded.toggle()}}label:{
            HStack(spacing:6){
                Image(systemName:"lock").font(.system(size:11))
                Text(key=="classify" ? "复制时附加 · 只读":"随请求发送 · 只读").font(.system(size:12,weight:.medium))
                Spacer()
                if compact {Image(systemName:expanded ? "chevron.up":"chevron.down").font(.caption)}
            }.foregroundStyle(muted).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!compact).accessibilityLabel(expanded ? "收起固定指令":"查看固定指令")
            if !compact || expanded {
                ScrollView {text.padding(.trailing,5)}.frame(height:compact ? 110:133)
            }
        }.padding(11).background(ink.opacity(0.035),in:RoundedRectangle(cornerRadius:9))
    }
}
