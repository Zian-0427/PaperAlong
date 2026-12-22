import AppKit
import SwiftUI

struct BodyCut:Decodable {
    let end:Int
    let stop,reason:String
    let shared:Bool
}
struct ReadingSpan:Decodable,Equatable {
    let start,end,total:Int
    let mode:String
    var stop:String?=nil
    var shared:Bool?=nil
    static func all(_ pages:Int)->Self {Self(start:1,end:pages,total:pages,mode:"full")}
    var pages:String {start==end ? "\(start)":"\(start)–\(end)"}
    var label:String {mode=="full" ? "全文 · \(total) 页":(mode=="main" ? "正文 · ":mode=="body" ? "附录前 · ":"")+"第 \(pages) 页"}
    var summary:String {mode=="full" ? label:label+(shared==true ? " · 末页部分":" · 共 \(end-start+1) 页")}
    var restriction:String {mode=="main" ? "本版只包含正文":"本版只包含第 "+pages+" 页"}
    var flags:[String] {
        if mode=="full" {return []}
        if mode=="main" {return ["--main-text","--expected-end",String(end)]}
        if mode=="body" {return ["--before-appendix","--expected-end",String(end)]}
        return ["--pages","\(start)-\(end)"]
    }
    func contains(_ page:Int)->Bool {start<=page && page<=end}
}

struct Edition:Decodable,Identifiable {
    var pageRange:ReadingSpan?
    let id,parent,agent,scope,model:String
    let effort:String?
    let created:Double
    let units:[UnitNote]
    var pendingReasons:[String:String]?
    var usage,usageDetail:String?
    let pendingIds:[String]?
    let pendingInsights:[String]?
    let insightIds:[String:String]?
    let translations:[String:String]?
    var label:String {[agent,modelSummary(model,effort)].filter{!$0.isEmpty}.joined(separator:" · ")}
}
struct History:Decodable {
    let active:String
    let versions:[Edition]
}
private let displayDate:DateFormatter = {
    let f=DateFormatter()
    f.dateFormat="yyyy-MM-dd HH:mm:ss"
    return f
}()
func stamp(_ t:Double)->String {
    displayDate.string(from:Date(timeIntervalSince1970:t))
}
extension Book {
    var historyURL:URL {dir.appendingPathComponent("history.json")}
    func editionExists(_ key:String)->Bool {
        guard let h:History=decode(historyURL) else{return false}
        return h.versions.contains{$0.id==key}
    }
    var chatURL:URL {dir.appendingPathComponent("conversations",isDirectory:true)}
    var conversations:[Conversation] {
        let urls=(try? FileManager.default.contentsOfDirectory(at:chatURL,includingPropertiesForKeys:nil)) ?? []
        return urls.filter{$0.pathExtension=="json"}.compactMap{decode($0) as Conversation?}.sorted{$0.updated>$1.updated}
    }
}

struct Reply:Decodable {
    var imported:Scan?
    var organization:OrganizationPlan?
    var organized:OrganizationResult?
    var usageDetail:String?
    var cancelled:Bool?
    var channel,delta,usage,usageEvent:String?
    var mainText:BodyCut?
    var defaults:[String:String]?
    var prompts:[String:String]?
    var fixed:[String:String]?
    var scripts:[String:String]?
    var items:[Visual]?
    var paths:[String]?
    var models:[String]?
    var levels:[String:[String]]?
    var agyNames:[String:String]?
    var agyChoices:[String:[String:String]]?
    var effort:String?
    var elapsed:Double?
    var agent:String?
    var progress:String?
    var meter:ReadingMeter?
    var message:String?
    var model:String?
    var answer:String?
    var resumed:Bool?
    var version:String?
}
final class Job {
    private(set) static var inFlight=0
    private let proc=Process()
    private let launch=DispatchQueue(label:"app.paperalong.launch",qos:.userInitiated)
    private var stopped=false
    // Serialize cancellation with Process.run without ever waiting for process startup on the UI thread.
    private var launched=false
    private var cancelled=false
    func cancel(){
        launch.async { [self] in
            cancelled=true
            if proc.isRunning {proc.terminate()}
        }
    }
    func stop(){
        stopped=true
        cancel()
    }
    func run(_ args:[String],_ body:Data?=nil,progress:@escaping(String)->Void={_ in},meter:@escaping(ReadingMeter)->Void={_ in},checkpoint:@escaping(String)->Void={_ in},stream:@escaping(String,String)->Void={_,_ in},usage:@escaping(String)->Void={_ in},details:@escaping(String)->Void={_ in},finish:@escaping(Reply?,String?)->Void) {
        Job.inFlight+=1
        let out=Pipe(),input=Pipe()
        proc.executableURL=resources.appendingPathComponent("bandu")
        proc.arguments=args;proc.standardOutput=out;proc.standardError=out
        proc.standardInput=input;proc.currentDirectoryURL=home
        launch.async { [self] in
            do {try proc.run();launched=true}catch{
                DispatchQueue.main.async {Job.inFlight-=1;if !self.stopped{finish(nil,error.localizedDescription)}}
                return
            }
            if cancelled && proc.isRunning {proc.terminate()}
        }
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            guard launch.sync(execute:{launched}) else{return}
            if let body {try? input.fileHandleForWriting.write(contentsOf:body)}
            try? input.fileHandleForWriting.close()
            var data=Data(),answer:Reply?,lastError:String?
            var parts=[String:String](),dirty=Set<String>(),lastFlush=0.0
            func flush(_ force:Bool=false){
                let now=ProcessInfo.processInfo.systemUptime
                let size=parts["answer"]?.utf8.count ?? 0
                let interval=size>12000 ? 0.16:size>3000 ? 0.09:0.05
                guard !dirty.isEmpty,force || now-lastFlush>=interval else{return}
                lastFlush=now
                for key in ["commentary","answer"] where dirty.contains(key) {
                    let value=parts[key] ?? ""
                    DispatchQueue.main.async {if !self.stopped{stream(key,value)}}
                }
                dirty.removeAll()
            }
            func parse(_ line:Data){
                if let r=try? JSONDecoder().decode(Reply.self,from:line){
                    if let channel=r.channel,let delta=r.delta,["commentary","answer"].contains(channel){
                        parts[channel,default:""]+=delta
                        dirty.insert(channel);flush()
                    }
                    else if let value=r.usageEvent {
                        DispatchQueue.main.async {if !self.stopped{usage(value);if let detail=r.usageDetail {details(detail)}}}
                    }
                    else if let info=r.meter {DispatchQueue.main.async{if !self.stopped{meter(info)}}}
                    else if let p=r.progress {
                        DispatchQueue.main.async{
                            guard !self.stopped else{return}
                            if let version=r.version {checkpoint(version)}
                            progress(p)
                        }
                    }
                    else {answer=r}
                } else if !line.isEmpty {lastError=String(decoding:line.prefix(1200),as:UTF8.self)}
            }
            while true {
                let chunk=out.fileHandleForReading.availableData
                if chunk.isEmpty{break}
                // Only scan new bytes. A large final JSON line can span hundreds of reads.
                var start=chunk.startIndex
                for i in chunk.indices where chunk[i]==10 {
                    data.append(chunk[start..<i])
                    parse(data)
                    data.removeAll(keepingCapacity:true)
                    start=i+1
                }
                data.append(chunk[start...])
            }
            if !data.isEmpty{parse(data)}
            flush(true)
            proc.waitUntilExit()
            let final=answer
            let failure=proc.terminationStatus==0 && final != nil ? nil : (lastError.map{String($0.prefix(300))} ?? "Agent 未返回结果，请重试。")
            DispatchQueue.main.async {
                Job.inFlight-=1
                guard !self.stopped else{return}
                if let value=final?.usage {usage(value)}
                finish(final,failure)
            }
        }
    }
}

// Keep the inputs stable even if another paper becomes current during range detection.
final class PaperReading:Identifiable {
    let book:Book
    var id:String {book.id}
    let sourceID:String
    let run:ReadingRun
    let replacingGuideFor:String?
    var job:Job?
    var running:Bool {run.ended==nil}
    var report=false
    var problem:String?
    var stopped=false
    init(book:Book,sourceID:String,run:ReadingRun,fresh:Bool=false) {
        self.book=book;self.sourceID=sourceID;self.run=run
        replacingGuideFor=fresh ? sourceID:nil
    }
}

extension Store {
    var edition:Edition? {editions.first{$0.id==active}}
    func switchTo(_ id:String){
        guard let b=book,id != active,!isGenerating else{return}
        run(["switch",b.id,id],status:"正在切换版本…"){_ in
            if self.book?.id==b.id {
                self.loadNotes(b)
                self.focusRangeIfNeeded()
                self.pdf.highlight(self.selection)
            }
        }
    }
    var activeSpan:ReadingSpan {edition?.pageRange ?? .all(book?.pages ?? 1)}
    var readingPlan:ReadingPlan {ReadingPlan(self)}
    var generateTitle:String {
        if let task=currentReading,!task.running,(task.run.versionID ?? task.sourceID)==active,!active.isEmpty {
            if task.stopped {return "已停止"}
            if task.problem != nil {return "未读完"}
        }
        return readingPlan.toolbar
    }
    var showsReadingStart:Bool {book != nil && !insightOpen && totalUnits==0}
    var canStartReading:Bool {book != nil && active.isEmpty && !index.blocks.isEmpty && !isGenerating}
    func beginReading(){
        guard let b=book,canStartReading,busy.isEmpty else{return}
        guard ReadingAgent.shared.ready else{readingSettingsFor=b.id;return}
        generate(range:nil)
    }
    // Fills only the missing faithful translations of the current edition. Notes stay as they are.
    func translateMissing(){
        guard untranslated>0 else{return}
        generate(translationsOnly:true,range:activeSpan)
    }
    // A nil range means the one-click default. Resolve it per paper without blocking navigation.
    func generate(fresh:Bool=false,translationsOnly:Bool=false,overrides:[String:String]=[:],range:ReadingSpan?){
        guard let b=book,!isGenerating,!index.blocks.isEmpty,busy.isEmpty else{return}
        let reader=ReadingAgent.shared
        guard reader.ready else{error="请先选择可用的阅读 Agent。";return}
        let run=ReadingRun(reader.caption+(reader.hasModel ? " · "+effortName(reader.effort):""),b.title)
        let task=PaperReading(book:b,sourceID:active,run:run,fresh:fresh)
        let showOverview = !translationsOnly && (active.isEmpty || fresh || insight(for:"guide")==nil)
        var args=["generate",b.id,"--version",active]+reader.flags
        if translationsOnly {args.append("--translations-only")}
        else if prefs.object(forKey:"reader.translate") as? Bool == false {args.append("--no-translation")}
        for crop in visualList where crop.kind=="crop" {args+=["--include-crop",crop.id]}
        if prefs.bool(forKey:"reader.recover"){args.append("--recover")}
        if fresh {args+=["--new"]}
        var input:Data?
        if !overrides.isEmpty {
            do {input=try JSONEncoder().encode(overrides)}
            catch {self.error="无法读取本次提示词";return}
            args+=["--prompt-overrides"]
        }
        readingSettingsFor=nil
        readings[b.id]=task
        if let range {
            launchReading(task,range,args,input,showOverview)
            return
        }
        let lookup=Job()
        task.job=lookup;run.event("正在识别正文范围")
        lookup.run(["prompt-settings","--paper",b.id]){[weak self,weak task] reply,failure in
            guard let self,let task,self.readings[b.id]===task,task.running else{return}
            if let failure {self.finishReading(task,nil,failure);return}
            guard let cut=reply?.mainText else{
                if self.book?.id==b.id && !self.library {
                    self.readings[b.id]=nil
                    self.readingSettingsFor=b.id
                } else {
                    self.finishReading(task,nil,"未识别到正文终点，请在伴读设置中选择全文或自定义页码。")
                }
                return
            }
            let span=ReadingSpan(start:1,end:cut.end,total:b.pages,mode:"main",stop:cut.stop,shared:cut.shared)
            self.launchReading(task,span,args,input,showOverview)
        }
    }
    private func launchReading(_ task:PaperReading,_ span:ReadingSpan,_ args:[String],_ input:Data?,_ showOverview:Bool){
        guard span.total==task.book.pages,span.start>=1,span.start<=span.end,span.end<=task.book.pages else{
            finishReading(task,nil,"请重新选择伴读范围。");return
        }
        let job=Job()
        task.job=job;task.run.span=span;task.run.event("正在连接阅读助手…")
        if book?.id==task.id && showOverview {
            insightVersion["guide"]=nil
            showGuide()
        }
        job.run(args+span.flags,input,progress:{[weak self,weak task] str in
            guard let self,let task,self.readings[task.id]===task,task.running else{return}
            task.run.event(str)
        },meter:{[weak self,weak task] info in
            guard let self,let task,self.readings[task.id]===task,task.running else{return}
            task.run.meter=info
        },checkpoint:{[weak self,weak task] version in
            // The active version may belong to a different paper when this job ends.
            guard let self,let task,self.readings[task.id]===task,task.running else{return}
            task.run.versionID=version
            if self.book?.id==task.id {self.scheduleRefresh()}
        },usage:{[weak task] value in
            if task?.run.usage != value {task?.run.usage=value}
        },details:{[weak task] detail in
            task?.run.usageDetail=detail
        }){[weak self,weak task] result,err in
            guard let self,let task,self.readings[task.id]===task,task.running else{return}
            self.finishReading(task,result,err)
        }
    }
    private func finishReading(_ task:PaperReading,_ result:Reply?,_ failure:String?,stopped:Bool=false){
        let current=book?.id==task.id
        if current {refresh()}
        let run=task.run
        task.job=nil
        if let details=result?.usageDetail {run.usageDetail=details}
        if stopped || failure != nil {
            run.usage=run.usage?.replacingOccurrences(of:"共消耗",with:"已统计") ?? "用量未返回"
        }
        if let version=result?.version {run.versionID=version}
        if current && run.versionID==nil && active != task.sourceID {run.versionID=active}
        let message=stopped ? "已停止伴读，已保存的内容会保留":result?.message ?? "已保存伴读版本"
        task.problem=failure;task.stopped=stopped
        run.finish(failure==nil ? message:"本次未完成")
        task.report = !current || library
        readings[task.id]=task
        if task.report {
            // Background work must not interrupt the current PDF with an alert or change its selection.
            if failure==nil {
                DispatchQueue.main.asyncAfter(deadline:.now()+6){[weak self,weak task] in
                    guard let self,let task,self.readings[task.id]===task,task.report else{return}
                    task.report=false
                    self.objectWillChange.send()
                }
            }
            return
        }
        if let failure {
            let partial=active != task.sourceID && edition?.scope.hasSuffix("部分完成")==true
            error=failure+(partial ? "\n已有内容已保存，可在伴读设置中补读。":"")
        } else {toast(message+(run.usage.map{" · "+$0} ?? ""))}
    }
    func cancelGeneration(_ id:String){
        guard let task=readings[id],task.running else{return}
        task.job?.stop()
        finishReading(task,nil,nil,stopped:true)
    }
    func askCurrent(){
        if shownVisual != nil || guideOpen {askInsight()}
        else if !historyOpen,let block=selection {ask(block)}
        else {askPaper()}
    }
    func askInsight(){
        guard let book else{return}
        let record=shownInsight, visual=shownVisual
        let anchor=visual.map{"@visual:"+$0.id} ?? "@guide"
        func same(_ t:Conversation)->Bool {
            t.anchor==anchor && t.version==active && t.insightID==record?.id
        }
        if let chat=chats.values.first(where:{$0.book.id==book.id && same($0.thread)}) {chat.show();return}
        if let old=discussions.current(book).first(where:same){openChat(book,old);return}
        let label=record.map{$0.author+" · "+stamp($0.created)} ?? "原文"
        let detail=record?.sections.map{$0.text}.joined(separator:"\n\n") ?? visual.flatMap(earlierAlgorithmText) ?? ""
        let thread=Conversation(version:active,versionLabel:label,anchor:anchor,ids:[],page:visual?.page ?? 0,
            claim:visual?.label ?? "全局导读",detail:detail,original:visual?.caption ?? "",insightID:record?.id)
        openChat(book,thread)
    }
    func askPaper(){
        guard let book else{return}
        if let live=chats.values.first(where:{$0.book.id==book.id && $0.thread.whole && $0.thread.version==active}) {
            live.show();return
        }
        if let old=discussions.current(book).first(where:{$0.whole && $0.version==active}) {
            openChat(book,old);return
        }
        let thread=Conversation(version:active,versionLabel:edition?.label ?? "全文",anchor:"@paper",ids:[],page:0,claim:book.title,detail:"",original:"")
        openChat(book,thread)
    }
    func ask(_ b:Block,new:Bool=false){
        guard let book else{return}
        let note=notes[b.id]
        let ids=note?.ids ?? [b.id]
        let orig=members(b.id).map{$0.text}.joined(separator:"\n\n")
        if !new {
            if let chat=chats.values.first(where:{$0.book.id==book.id && $0.thread.version==active && $0.thread.ids==ids}) {chat.show();return}
            if let old=discussions.current(book).first(where:{$0.version==active && $0.ids==ids}){openChat(book,old);return}
        }
        let chat=Conversation(version:active,versionLabel:edition.map{$0.agent+" · "+stamp($0.created)} ?? "原文",anchor:b.id,ids:ids,page:b.page,claim:note?.claim ?? "",detail:note?.detail ?? "",original:orig)
        openChat(book,chat)
    }
    func openChat(_ book:Book,_ thread:Conversation,at turnID:String?=nil){
        let chat=chats[thread.id] ?? Chat(store:self,book:book,thread:thread)
        if let turnID {chat.jumpID=turnID;chat.jumpToken += 1}
        chats[thread.id]=chat;chat.show()
    }
    func terminateJobs(){
        cancelOpen()
        detection?.stop();ReadingAgent.shared.test?.stop()
        for task in readings.values where task.running {task.job?.stop()}
        readings.removeAll()
        libraryJob?.stop()
        for chat in chats.values {chat.stop()}
    }
}

struct Turn:Codable,Identifiable {
    var id=UUID().uuidString
    var created=Date().timeIntervalSince1970
    var q:String
    var a=""
    var model=""
    var effort:String?
    var agent="Codex CLI"
    var image=false
    var savedVersion:String?
    // Missing fields in a 1.0 conversation mean a previously seen reply.
    var unread:Bool?
    var incomplete:Bool?
    var commentary:String?
    var usage:String?
    var complete:Bool {!a.isEmpty && incomplete != true}
}
struct Conversation:Codable,Identifiable {
    var id=UUID().uuidString
    var updated=Date().timeIntervalSince1970
    var version,versionLabel,anchor:String
    var ids:[String]
    var page:Int
    var claim,detail,original:String
    var turns=[Turn]()
    var insightID:String?=nil
    var hasUnread:Bool {turns.contains{$0.unread==true}}
    var whole:Bool {anchor=="@paper"}
    var guide:Bool {anchor=="@guide"}
    var visualID:String? {anchor.hasPrefix("@visual:") ? String(anchor.dropFirst(8)):nil}
    var paragraph:Bool {!whole && !guide && visualID==nil}
    var location:String {
        if whole {return "全文"}
        if guide {return "全局导读"}
        return (visualID==nil ? "":claim+" · ")+"第 \(page) 页"
    }
    var suggestions:[String] {
        if guide {return ["导读里的核心判断，原文是怎么论证的？","哪部分证据最关键？","哪些地方值得回看原文？"]}
        if visualID != nil {
            if claim.hasPrefix("公式"){return ["每个符号是什么意思？","这一步是怎么推出来的？","这条公式在方法里起什么作用？"]}
            return ["作者想用它说明什么？","带我一步步读懂这里的对照","从这里能得出哪些结论？"]
        }
        return whole ? ["这篇论文最想解决什么问题？","哪组实验最能支撑作者的主张？","哪些结论还缺少证据？"]:["用一个例子讲清楚这里的推理","这个结论有哪些前提？","原文哪句话支持这个判断？"]
    }
    var title:String {turns.first?.q ?? "新追问"}
}
// Only the waiting row observes the stream. Persist one snapshot on completion
// or interruption, never an accumulating series of partial replies.
final class LiveReply:ObservableObject {
    @Published var progress=""
    @Published var commentary=""
    @Published var answer=""
    var usage:String?
}

final class ChatDraft:ObservableObject {
    @Published var text=""
}
final class Chat:NSObject,ObservableObject,NSWindowDelegate {
    weak var store:Store?
    let book:Book
    let history:ConversationIndex
    @Published var thread:Conversation
    var jumpID:String?
    @Published var jumpToken=0
    let composer=ChatDraft()
    var draft:String {get{composer.text} set{composer.text=newValue}}
    @Published var job:Job?
    private(set) var live=LiveReply()
    @Published private(set) var isKey=false
    @Published var error=""
    @Published var attach=false
    @Published var saving=false
    @Published var status=""
    var window:NSWindow?
    init(store:Store,book:Book,thread:Conversation){self.store=store;self.book=book;self.thread=thread
        attach=thread.visualID != nil
        history=store.book?.id==book.id ? store.discussions : (store.chats.values.first{$0.book.id==book.id}?.history ?? ConversationIndex())
        history.refresh(book)}
    func show(){
        if window==nil {
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:555,height:645),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            w.title=thread.whole ? "全局追问":"追问 · "+thread.location
            w.titlebarAppearsTransparent=true;w.isReleasedWhenClosed=false;w.delegate=self
            w.contentView=NSHostingView(rootView:ChatView(chat:self))
            w.minSize=NSSize(width:435,height:445);w.center()
            if let frame=store?.pdf.window?.frame {
                w.setFrameTopLeftPoint(NSPoint(x:frame.maxX-w.frame.width-26,y:frame.maxY-78))
            }
            window=w
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowDidBecomeKey(_ notification:Notification){isKey=true}
    func windowDidResignKey(_ notification:Notification){isKey=false}
    func windowWillClose(_ notification:Notification){
        stop()
        store?.chats.removeValue(forKey:thread.id)
        window?.contentView=nil;window=nil
    }
    func markRead(_ visible:Set<String>){
        guard isKey,window?.isKeyWindow==true,!visible.isEmpty else{return}
        let seen=thread.turns.indices.filter{thread.turns[$0].unread==true && visible.contains(thread.turns[$0].id)}
        guard !seen.isEmpty else{return}
        var updated=thread
        for i in seen {updated.turns[i].unread=nil}
        thread=updated
        persist(touch:false)
    }
    func persist(touch:Bool=true){
        do{
            let fm=FileManager.default
            try fm.createDirectory(at:book.chatURL,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let url=book.chatURL.appendingPathComponent(thread.id+".json")
            if touch {thread.updated=Date().timeIntervalSince1970}
            try JSONEncoder().encode(thread).write(to:url,options:.atomic)
            history.saved(thread,in:book)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        }catch{self.error="未能保存追问记录。"+error.localizedDescription}
    }
    func startNew(){
        guard let store else{return}
        let t=Conversation(version:thread.version,versionLabel:thread.versionLabel,anchor:thread.anchor,ids:thread.ids,page:thread.page,claim:thread.claim,detail:thread.detail,original:thread.original,insightID:thread.insightID)
        store.openChat(book,t)
        window?.close()
    }
    var canSend:Bool {job==nil && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    func stop(){
        guard let job else{return}
        job.stop()
        finish(nil,error:nil,stopped:true)
    }
    private func finish(_ result:Reply?,error message:String?,stopped:Bool=false) {
        guard job != nil,let n=thread.turns.indices.last else{return}
        var turn=thread.turns[n]
        if let a=result?.answer,!a.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,message==nil {
            turn.a=a
            turn.unread=true
            if let source=result?.agent {turn.agent=source}
            turn.model=result?.model ?? ""
            turn.effort=result?.effort
            status=result?.resumed==true ? "已沿用本篇论文的会话":""
        } else {
            turn.a=live.answer
            turn.incomplete=true
            status=""
            error=stopped ? "":message ?? "没有收到回复"
        }
        turn.commentary=live.commentary.isEmpty ? nil:live.commentary
        turn.usage=live.usage ?? "用量未返回"
        thread.turns[n]=turn
        job=nil
        persist()
    }
    func send(retry:Bool=false){
        guard job==nil else{return}
        let q=retry ? (thread.turns.last?.q ?? ""):draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !q.isEmpty else{return}
        if q.count>15000 {error="问题太长，请精简至 15000 字以内。";return}
        error="";status=""
        let reader=ReadingAgent.shared
        guard reader.ready else{error="请先选择可用的阅读 Agent。";return}
        if retry {thread.turns.removeLast()} else {draft=""}
        thread.turns.append(Turn(q:q,effort:reader.hasModel ? reader.effort:nil,agent:reader.label,image:attach && reader.isCodex))
        persist()
        var obj:[String:Any]=["question":q,"progress":true,"dialog":thread.id,"anchor":thread.anchor,"version":thread.version,"savedThread":["ids":thread.ids,"claim":thread.claim,"detail":thread.detail],"images":attach && reader.isCodex,
                              "turns":thread.turns.dropLast().filter{$0.complete}.suffix(15).map{["q":$0.q,"a":$0.a]}]
        if let id=thread.insightID {obj["insightID"]=id}
        let request=Job()
        let response=LiveReply()
        live=response
        job=request
        request.run(["ask",book.id]+reader.flags,try? JSONSerialization.data(withJSONObject:obj),
                    progress:{msg in response.progress=msg},
                    stream:{kind,text in
                        if kind=="commentary" {response.commentary=text}
                        if kind=="answer" {response.answer=text}
                    },usage:{text in response.usage=text}){[weak self,weak request] result,err in
            guard let self,let request,self.job===request else{return}
            self.finish(result,error:err)
        }
    }
    func save(_ turn:Turn){
        guard thread.paragraph, !saving, turn.complete,let idx=thread.turns.firstIndex(where:{$0.id==turn.id}) else{return}
        let text=thread.claim.isEmpty ? String(turn.q.prefix(80)):thread.claim
        let claim=String(text.replacingOccurrences(of:"\n",with:" ").prefix(100))
        let detail=[thread.detail,turn.q,turn.a].filter{!$0.isEmpty}.joined(separator:"\n\n")
        let row:[String:Any]=["ids":[thread.anchor],"claim":claim,"detail":detail]
        let payload:[String:Any]=["paper":book.id,"units":[row]]
        saving=true;error="";status=""
        let writer=Job()
        let source=book.editionExists(thread.version) ? thread.version:""
        writer.run(["write",book.id,"-","--replace","--version",source,"--agent",turn.agent,"--scope","第 \(thread.page) 页 · 追问补充","--model",turn.model,"--effort",turn.effort ?? ""],try? JSONSerialization.data(withJSONObject:payload)){[weak self] result,err in
            guard let self else{return}
            self.saving=false
            if let err{self.error=err;return}
            guard self.thread.turns.indices.contains(idx),self.thread.turns[idx].id==turn.id else{return}
            self.thread.turns[idx].savedVersion=result?.version
            self.persist();self.store?.refresh();self.status="已保存，可在「版本与进度」中切换"
        }
    }
}
