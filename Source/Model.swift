import SwiftUI
import PDFKit

let home=ProcessInfo.processInfo.environment["BANDU_HOME"].map{URL(fileURLWithPath:$0,isDirectory:true)} ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PaperAlong")
let resources=Bundle.main.resourceURL!
let prefs=UserDefaults.standard
struct Book: Decodable,Identifiable {
    let id,title,path,group,stamp,author:String
    let originalTitle:String?
    let addedAt:Double?
    var estimatedAddedAt:Double?
    var addedDate:Date? {(addedAt ?? estimatedAddedAt).map{Date(timeIntervalSince1970:$0)}}
    var addedLabel:String {
        guard let addedDate else{return "加入时间未知"}
        return (addedAt==nil ? "约 ":"")+stampForLibrary(addedDate)
    }
    let category:String?
    let paths:[String]
    let pages:Int
    var url:URL { URL(fileURLWithPath:path) }
    var dir:URL {home.appendingPathComponent("books/"+id)}
    var unitURL:URL {dir.appendingPathComponent("units.json")}
    var noteURL:URL {dir.appendingPathComponent("notes.json")}
}
struct Block:Decodable,Identifiable {
    let id,text:String
    let page:Int
    let rect:[Double]
    let lines:[[Double]]?
    var parts:[Block]?
    var fragments:[Block] {[self]+(parts ?? [])}
    func bounds(_ page:PDFPage)->CGRect {bounds(page,rect)}
    func areas(_ page:PDFPage)->[CGRect] {(lines ?? [rect]).map{bounds(page,$0)}}
    func bounds(_ page:PDFPage,_ rect:[Double])->CGRect {
        guard rect.count==4 else{return .null}
        let r=page.bounds(for:.cropBox)
        let a=rect[0], b=rect[1], c=rect[2], d=rect[3]
        let v:[Double]
        switch page.rotation {
        case 90:v=[b,a,d,c]
        case 180:v=[1-c,b,1-a,d]
        case 270:v=[1-d,1-c,1-b,1-a]
        default:v=[a,1-d,c,1-b]
        }
        return CGRect(x:r.minX+v[0]*r.width,y:r.minY+v[1]*r.height,width:(v[2]-v[0])*r.width,height:(v[3]-v[1])*r.height)
    }
}
struct UnitNote: Decodable,Identifiable {
    let ids:[String]
    let claim,detail:String
    var id:String {ids.first ?? ""}
    var text:String {[claim,detail].filter{!$0.isEmpty}.joined(separator:"\n")}
}
enum PassageDisplayMode:String,CaseIterable,Identifiable {
    case reader, both, translation
    var id:String {rawValue}
    var title:String {switch self {case .reader:return "仅伴读";case .both:return "伴读 + 译文";case .translation:return "仅译文"}}
}
struct Chapter: Decodable {let title:String;let level,page:Int}
struct Catalog: Decodable {
    let blocks:[Block];let toc:[Chapter];var layout:Int?
    var legacyBlocks:[Block]?;var legacyVersions:[String]?
    var priorBlocks:[Block]?;var priorVersions:[String]?
    var mergedAnchors:[String:String]?
}
struct Scan:Decodable {
    struct Issue:Decodable {let path,error:String}
    let ids:[String];let files,added,duplicates:Int;let errors:[Issue]
}
func decode<T:Decodable>(_ path:URL)->T? {
    guard let data=try? Data(contentsOf:path) else {return nil}
    return try? JSONDecoder().decode(T.self,from:data)
}
func changed(_ path:URL)->Date? {try? path.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate}
func copy(_ s:String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s,forType:.string)
}

final class Store:ObservableObject {
    private(set) var visualsByPage=[Int:[Visual]]()
    private(set) var algorithmByBlock=[String:Visual]()
    @Published var visuals=[Visual]() {
        didSet {
            visualsByPage=Dictionary(grouping:visuals,by:{$0.page})
            algorithmByBlock.removeAll()
            for v in visuals where v.kind=="algorithm" {
                for key in v.members ?? [] {algorithmByBlock[key]=v}
            }
            rebuildParagraphs()
        }
    }
    @Published var insights=[Insight]()
    @Published var insightVersion=[String:String]()
    @Published var shownVisual:Visual?
    @Published var visualsOpen=false
    @Published var visualJump=0
    @Published var guidePreview:Visual?
    @Published var historyOpen=false
    var discussions=ConversationIndex()
    @Published var guideOpen=false
    @Published var cropping=false {didSet{pdf.resetCrop()}}
    @Published var detection:Job?
    @Published var detectionIssue=""
    var insightDate:Date?
    @Published var editions=[Edition]()
    @Published var active=""
    // The toolbar always follows the open PDF. Each paper owns its own process and progress.
    @Published var readings=[String:PaperReading]()
    @Published var readingSettingsFor:String?
    var currentReading:PaperReading? {book.flatMap{readings[$0.id]}}
    var readingRun:ReadingRun? {currentReading?.run}
    var isGenerating:Bool {currentReading?.running==true}
    var generating:String {readingRun?.stage ?? ""}
    var backgroundReadings:[PaperReading] {
        readings.values.filter{$0.id != book?.id && ($0.running || $0.report)}
            .sorted{$0.run.started > $1.run.started}
    }
    var chats=[String:Chat]()
    var historyDate:Date?
    @Published var books=[Book]()
    @Published var book:Book?
    @Published var page=1
    private var catalog:Catalog?
    @Published var index=Catalog(blocks:[],toc:[])
    @Published var notes=[String:UnitNote]()
    @Published var compact=prefs.bool(forKey:"compact") {
        didSet {prefs.set(compact,forKey:"compact");jumpCount+=1}
    }
    @Published var detailBook:Book?
    @Published var passageMode=PassageDisplayMode(rawValue:prefs.string(forKey:"passageDisplayMode") ?? "") ?? .both {
        didSet {prefs.set(passageMode.rawValue,forKey:"passageDisplayMode")}
    }
    @Published var translations=[String:String]()
    var unitDate:Date?
    var byID=[String:Block]()
    var sectionTitles=[String:String]()
    var byPage=[Int:[Block]]()
    @Published private(set) var hasNotes=Set<String>()
    private var libraryScan=0
    private var lastScan=Date.distantPast
    private func checkLibrary(force:Bool=false){
        guard library,force || Date().timeIntervalSince(lastScan)>10 else{return}
        lastScan=Date()
        libraryScan+=1
        let task=libraryScan,items=books
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let annotated=Set(items.filter{changed($0.historyURL) != nil || changed($0.unitURL) != nil || changed($0.noteURL) != nil}.map(\.id))
            DispatchQueue.main.async {
                guard let self,self.libraryScan==task,self.hasNotes != annotated else{return}
                self.hasNotes=annotated
            }
        }
    }
    private var annotatedRows=[Block]()
    private var positions=[String:Int]()
    var totalUnits:Int {annotatedRows.count}
    // Number generated paragraphs only. A temporary row for an unannotated
    // selection (or a second fragment of a merged note) must not renumber them.
    private var paragraphIndex=[String:Int]()
    func number(of key:String)->Int? {paragraphIndex[notes[key]?.id ?? key]}
    func chapterStart(_ key:String)->String? {
        guard let n=paragraphIndex[key],let chapter=sectionTitles[key] else{return nil}
        return n==1 || sectionTitles[annotatedRows[n-2].id] != chapter ? chapter:nil
    }
    // Paragraphs with a saved note but no faithful translation yet.
    var untranslated:Int {annotatedRows.filter{translations[$0.id]==nil}.count}
    var pendingParagraphs:[String] {(edition?.pendingIds ?? []).filter{algorithmByBlock[$0]==nil}}
    func isParagraph(_ unit:UnitNote)->Bool {
        guard let item=algorithmByBlock[unit.id] else{return true}
        return unit.ids.contains{algorithmByBlock[$0]?.id != item.id}
    }
    private func rebuildParagraphs(){
        let table=notes
        annotatedRows=index.blocks.filter{block in
            guard let unit=table[block.id],unit.id==block.id else{return false}
            return isParagraph(unit)
        }
        paragraphIndex=Dictionary(uniqueKeysWithValues:annotatedRows.enumerated().map{($0.element.id,$0.offset+1)})
        updateSelectionRows()
    }
    private(set) var visible=[Block]()
    private func updateSelectionRows(){
        guard !notes.isEmpty, notes[selected]==nil,algorithmByBlock[selected]==nil,let block=selection,let order=positions[selected] else {
            visible=annotatedRows;return
        }
        let next=annotatedRows.firstIndex{(positions[$0.id] ?? 0)>order} ?? annotatedRows.count
        var rows=annotatedRows
        rows.insert(block,at:next)
        visible=rows
    }
    var focusID:String {notes[selected]?.id ?? selected}
    func members(_ key:String)->[Block] {(notes[key]?.ids ?? [key]).compactMap{byID[$0]}}
    @Published var advanced=false
    @Published var libraryAdvanced=false
    func showAdvanced(){
        if library { libraryAdvanced=true } else { advanced=true }
    }
    @Published var selected="" {didSet {if oldValue != selected {updateSelectionRows()}}}
    @Published var showExcerpt=false
    @Published var library=false {didSet {if library {cancelOpen();checkLibrary(force:true)}}}
    private var openSerial=0
    private var openJob:Job?
    private var openID:String?
    private let indexQueue:OperationQueue = {
        let q=OperationQueue();q.maxConcurrentOperationCount=1;q.qualityOfService = .userInitiated
        return q
    }()
    func cancelOpen(){
        openSerial+=1;openJob?.stop();openJob=nil;openID=nil
        indexQueue.cancelAllOperations()
    }
    private var refreshPending=false
    func scheduleRefresh(){
        guard !refreshPending else{return}
        refreshPending=true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){[weak self] in
            self?.refreshPending=false;self?.refresh()
        }
    }
    @Published var tour:TourStep?
    @Published var folderPath=""
    @Published var proposal:OrganizationPlan?
    var pendingDrops=[([String],DropStaging?)]()
    @Published var libraryJob:Job?
    @Published var libraryCancelling=false
    @Published var busy="" {
        didSet {
            if busy.isEmpty && !pendingDrops.isEmpty {
                DispatchQueue.main.async { [weak self] in self?.importNextDrop() }
            }
        }
    }
    @Published var message=""
    @Published var zoom=1.0
    @Published var jumpCount=0
    @Published var picker=false
    @Published var arxiv=""
    @Published var scanInfo=""
    @Published var error=""
    @Published var textSize=CGFloat(prefs.integer(forKey:"size")==0 ? 17:prefs.integer(forKey:"size"))
    let pdf=ReaderPDF()
    var noteDate:Date?
    var libDate:Date?
    var toastTimer:Timer?
    var libPath:URL { home.appendingPathComponent("library.json") }
    var selection:Block? {byID[selected]}
    func start() {
        do {try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])}
        catch {self.error="无法创建本机论文库。"+error.localizedDescription;return}
        if let saved:LibraryFolder=decode(home.appendingPathComponent("library-root.json")) {folderPath=saved.path}
        ReadingAgent.shared.scan()
        pdf.store=self
        refresh()
        let firstLaunch = !prefs.bool(forKey:"didFinishIntroV2")
        if firstLaunch {tour = .overview}
        if CommandLine.arguments.contains("--library"){library=true}
        else if let b=books.first(where:{$0.id==prefs.string(forKey:"last")}) ?? books.first {openBook(b)} else {library=true}
        Timer.scheduledTimer(withTimeInterval:1.1,repeats:true){[weak self] _ in self?.refresh()}
    }
    private var historyRead:UUID?
    private func refreshNotes(_ b:Book){
        let stamp=changed(b.historyURL)
        guard historyRead==nil,noteDate != changed(b.noteURL) || unitDate != changed(b.unitURL) || historyDate != stamp else{return}
        let request=UUID()
        historyRead=request
        DispatchQueue.global(qos:.userInitiated).async {
            let h:History?=decode(b.historyURL)
            DispatchQueue.main.async {[weak self] in
                guard let self,self.historyRead==request else{return}
                self.historyRead=nil
                guard self.book?.id==b.id else{return}
                guard changed(b.historyURL)==stamp else{self.scheduleRefresh();return}
                self.loadNotes(b,prepared:(stamp,h))
                self.pdf.highlight(self.selection)
            }
        }
    }
    func refresh(){
        if libDate != changed(libPath),var all:[Book]=decode(libPath) {
            // Some libraries lack import dates. Prefer the first local index.
            for i in all.indices where all[i].addedAt==nil {
                let b=all[i]
                let date=(try? b.dir.resourceValues(forKeys:[.creationDateKey]).creationDate)
                    ?? (try? b.url.resourceValues(forKeys:[.creationDateKey]).creationDate)
                all[i].estimatedAddedAt=date?.timeIntervalSince1970
            }
            books=all;libDate=changed(libPath)
            for b in all {
                if let item=readings[b.id],item.run.title != b.title {item.run.title=b.title}
            }
            checkLibrary(force:true)
            if let cur=book,let reload=all.first(where:{$0.id==cur.id}) {book=reload}
        }
        checkLibrary()
        if let b=book {refreshInsights(b);discussions.refresh(b)}
        if let b=book {refreshNotes(b)}
    }
    func loadNotes(_ b:Book,prepared:(Date?,History?)?=nil) {
        historyRead=nil
        let oldVersion=active,oldFocus=focusID
        let stamp=changed(b.noteURL)
        let uStamp=changed(b.unitURL)
        historyDate=prepared == nil ? changed(b.historyURL):prepared?.0
        var table=[String:UnitNote]()
        var units=[UnitNote]()
        var saved=[String:String]()
        let history:History?=prepared == nil ? decode(b.historyURL):prepared?.1
        if let h=history,let v=h.versions.first(where:{$0.id==h.active}){
            editions=h.versions;active=h.active;units=v.units;saved=v.translations ?? [:]
        } else {
            let old:[String:String]=decode(b.noteURL) ?? [:]
            for (key,text) in old where byID[key] != nil {
                table[key]=UnitNote(ids:[key],claim:text,detail:"")
            }
            units=decode(b.unitURL) ?? []
            editions=[];active=units.isEmpty && table.isEmpty ? "" : "base"
        }
        if active != oldVersion {pdf.clearPreview();insightVersion=[:]}
        if let data=catalog {
            let old=data.legacyVersions?.contains(active)==true
            let prior=data.priorVersions?.contains(active)==true
            let layout=old ? 3:prior ? 4:data.layout
            if index.layout != layout {
                if let original=old ? data.legacyBlocks:prior ? data.priorBlocks:nil {
                    index=Catalog(blocks:original,toc:data.toc,layout:layout,mergedAnchors:data.mergedAnchors)
                } else {index=data}
                byID=Dictionary(uniqueKeysWithValues:index.blocks.map{($0.id,$0)})
                byPage=Dictionary(grouping:index.blocks.flatMap{$0.fragments},by:{$0.page})
                sectionTitles=index.sectionLabels()
                if byID[selected]==nil {selected=data.mergedAnchors?[selected] ?? byPage[page]?.first?.id ?? ""}
            }
            if let aliases=data.mergedAnchors {
                for (key,canonical) in aliases where byID[key]==nil {byID[key]=byID[canonical]}
            }
        }
        let known=byID
        for u in units where !u.ids.isEmpty && u.ids.allSatisfy({known[$0] != nil}) {
            for anchor in u.ids {table[anchor]=u}
        }
        if oldVersion.isEmpty && notes.isEmpty && !table.isEmpty && table[selected]==nil,
           edition?.pendingIds?.contains(selected) != true, let first=byPage[page]?.first(where:{table[$0.id] != nil}) {
            selected=first.id
        }
        translations=saved.filter{known[$0.key] != nil}
        notes=table;noteDate=stamp;unitDate=uStamp
        positions=Dictionary(uniqueKeysWithValues:index.blocks.enumerated().map{($0.element.id,$0.offset)})
        rebuildParagraphs()
        if !table.isEmpty && !hasNotes.contains(b.id) {hasNotes.insert(b.id)}
        if active != oldVersion && !pdf.switching && readings[b.id]?.running==true {
            focusRangeIfNeeded()
        }
        // Adding cards must not move a reader who scrolled away from the selected block.
        if active != oldVersion || focusID != oldFocus {jumpCount += 1}
    }
    func inReadingScope(_ page:Int,_ id:String,bottom:Double?=nil)->Bool {
        let span=activeSpan
        guard span.contains(page) else{return false}
        guard span.shared==true, page==span.end,let stop=span.stop,let limit=positions[stop] else{return true}
        if let position=positions[id] {return position<limit}
        if let bottom,let cutoff=byID[stop]?.rect.dropFirst().first {return bottom<=cutoff}
        return true
    }
    func focusRangeIfNeeded(){
        guard let span=edition?.pageRange,span.mode != "full" else{return}
        if insightOpen && !isGenerating {closeInsight()}
        guard !insightOpen,selection.map({!inReadingScope($0.page,$0.id)}) ?? true else{return}
        if let first=annotatedRows.first(where:{span.contains($0.page)}) {
            setPage(first.page)
            select(first,reveal:true)
        } else {go(span.start)}
    }
    func toast(_ text:String) {
        toastTimer?.invalidate();message=text
        toastTimer=Timer.scheduledTimer(withTimeInterval:2.7,repeats:false){[weak self] _ in self?.message=""}
    }
    func run(_ args:[String],status:String,then:@escaping(Data)->Void){
        guard busy.isEmpty else {return}
        busy=status
        DispatchQueue.global(qos:.userInitiated).async {
            let proc=Process(),out=Pipe()
            proc.executableURL=resources.appendingPathComponent("bandu")
            proc.arguments=args;proc.standardOutput=out;proc.standardError=out
            proc.currentDirectoryURL=home
            do {
                try proc.run()
                let data=out.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                DispatchQueue.main.async {
                    self.busy=""
                    if proc.terminationStatus != 0 {self.error=String(decoding:data,as:UTF8.self);return}
                    then(data)
                }
            } catch {DispatchQueue.main.async{self.busy="";self.error=error.localizedDescription}}
        }
    }
    func cancelLibraryJob() {
        guard let libraryJob,!libraryCancelling else{return}
        libraryCancelling=true
        busy="正在取消…"
        libraryJob.cancel()
    }
    func scan(_ paths:[String]=[],staging:DropStaging?=nil) {
        guard busy.isEmpty else{return}
        var directory:ObjCBool=false
        if let path=paths.first {_=FileManager.default.fileExists(atPath:path,isDirectory:&directory)}
        let batch=paths.count>1 || directory.boolValue
        if batch {library=true}
        busy=paths.isEmpty ? "正在同步论文库…":"正在导入论文…"
        var args=paths.isEmpty ? ["sync","--progress"]:["add","--progress"]+paths
        if let staging {
            for path in paths where staging.contains(URL(fileURLWithPath:path)) {args+=["--attachment",path]}
        }
        let job=Job()
        libraryJob=job
        job.run(args,progress:{[weak self] status in
            guard let self,!self.libraryCancelling else{return}
            self.busy=status
        }){[weak self,staging] reply,err in
            defer {withExtendedLifetime(staging){}}
            guard let self else{return}
            let cancelled=self.libraryCancelling || reply?.cancelled==true
            self.libraryJob=nil
            self.libraryCancelling=false
            self.busy=""
            if cancelled {
                self.refresh()
                let count=reply?.imported?.added ?? 0
                self.scanInfo=count==0 ? "已取消导入":"已取消导入，保留已加入的 \(count) 篇论文"
                self.toast(self.scanInfo)
                return
            }
            guard let result=reply?.imported,err==nil else{self.error=err ?? "无法读取导入结果";return}
            self.didImport(result,paths:paths,batch:batch)
        }
    }
    private func didImport(_ result:Scan,paths:[String],batch:Bool){
        refresh()
        self.scanInfo="扫描 \(result.files) 份 · 新增 \(result.added) · 已有 \(result.duplicates)" + (result.errors.isEmpty ? "" : " · \(result.errors.count) 份未能读取")
        if let b=self.books.first(where:{$0.id==result.ids.first}), !paths.isEmpty, !batch {
            if paths.first==self.arxiv.trimmingCharacters(in:.whitespacesAndNewlines) {self.arxiv=""}
            self.openBook(b)
            self.toast(result.added>0 ? "已加入论文库":"论文库中已有这篇论文")
        } else {self.toast(self.scanInfo)}
        if !result.errors.isEmpty {self.error=result.errors.prefix(10).map{URL(fileURLWithPath:$0.path).lastPathComponent+" · "+$0.error}.joined(separator:"\n")}
    }
    func choose(pdfOnly:Bool=false) {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=PaperInput.types;panel.canChooseDirectories = !pdfOnly;panel.allowsMultipleSelection=true;panel.prompt="导入"
        if !pdfOnly {panel.message="选择 PDF、Word 文档或文件夹。Word 将转为 PDF，原件保持不变。"}
        if panel.runModal() == .OK {scan(panel.urls.map{$0.path})}
    }
    func openBook(_ b:Book) {
        guard busy.isEmpty else {return}
        guard openID != b.id else{return}
        cancelOpen()
        library=false;picker=false;readingSettingsFor=nil
        if book?.id==b.id,book?.path==b.path,pdf.document != nil {refresh();return}
        let serial=openSerial
        openID=b.id
        let path=b.dir.appendingPathComponent("index.json")
        let ready={ (data:Catalog,document:PDFDocument?,history:(Date?,History?)) in
            guard serial==self.openSerial else{return}
            self.openID=nil
            guard let doc=document,!doc.isLocked,doc.pageCount>0 else {self.error="无法载入这份 PDF 或段落索引";return}
            self.pdf.switching=true
            if self.book?.id != b.id {
                self.discussions=self.chats.values.first(where:{$0.book.id==b.id})?.history ?? ConversationIndex()
            }
            self.discussions.refresh(b)
            self.book=b;self.catalog=data;self.index=data;self.zoom=1
            self.byID=Dictionary(uniqueKeysWithValues:data.blocks.map{($0.id,$0)})
            self.byPage=Dictionary(grouping:data.blocks.flatMap{$0.fragments},by:{$0.page})
            self.sectionTitles=data.sectionLabels()
            self.loadNotes(b,prepared:history)
            let saved=prefs.integer(forKey:"page."+b.id)
            let n=saved>0 ? min(saved,doc.pageCount):1
            let key=prefs.string(forKey:"select."+b.id)
            let map=self.notes
            let pageBlocks=self.byPage[n] ?? []
            let savedBlock=pageBlocks.first{$0.id==key}
            let firstNote=pageBlocks.first{map[$0.id] != nil}
            let target=(map[key ?? ""] != nil ? savedBlock:nil) ?? firstNote ?? savedBlock ?? pageBlocks.first{$0.text.count>55}
            self.page=n;self.selected=target?.id ?? "";self.showExcerpt=false
            self.jumpCount+=1
            self.pdf.reset(doc)
            self.resetInsights(b)
            if let task=self.readings[b.id] {
                if task.running && (self.notes.isEmpty || task.replacingGuideFor==self.active) {
                    self.showGuide()
                }
                if task.report {
                    task.report=false
                    if let problem=task.problem {self.error=problem}
                }
            }
            prefs.set(b.id,forKey:"last")
            let initialJump=self.jumpCount
            DispatchQueue.main.asyncAfter(deadline:.now()+0.12) {
                guard self.pdf.document===doc else{return}
                self.pdf.switching=false
                guard self.jumpCount==initialJump,self.page==n,self.selected==(target?.id ?? "") else{return}
                self.go(n,selectFirst:false)
                if let t=target, t.id==key {self.pdf.reveal(t)}
                self.pdf.highlight(target)
            }
        }
        // Only the last requested paper may replace the current PDF. Keep file
        // I/O, index migration and decoding of all saved editions off the main queue.
        func lookup(_ prepared:Bool){
            indexQueue.addOperation {
                guard FileManager.default.fileExists(atPath:b.path) else{
                    DispatchQueue.main.async {
                        guard serial==self.openSerial else{return}
                        self.openID=nil;self.error="未找到原文件，请在论文库重新同步。"
                    }
                    return
                }
                if let cached:Catalog=decode(path),cached.layout==5 {
                    let stamp=changed(b.historyURL)
                    let history:History?=decode(b.historyURL)
                    let document=PDFDocument(url:b.url)
                    DispatchQueue.main.async {ready(cached,document,(stamp,history))}
                    return
                }
                DispatchQueue.main.async {
                    guard serial==self.openSerial else{return}
                    guard !prepared else{self.openID=nil;self.error="段落索引未能载入，请重新同步。";return}
                    let job=Job()
                    self.openJob=job
                    self.toast("正在定位原文段落…")
                    job.run(["prepare",b.id]){_,err in
                        guard serial==self.openSerial else{return}
                        self.openJob=nil
                        if let err {self.openID=nil;self.error=err;return}
                        lookup(true)
                    }
                }
            }
        }
        lookup(false)
    }
    func setPage(_ value:Int) {
        guard page != value else{return}
        page=value
        if let b=book {prefs.set(value,forKey:"page."+b.id)}
    }
    func go(_ n:Int,selectFirst:Bool=true) {
        guard let doc=pdf.document,let pg=doc.page(at:max(0,min(doc.pageCount-1,n-1))) else{return}
        let r=pg.bounds(for:.cropBox)
        pdf.go(to:PDFDestination(page:pg,at:CGPoint(x:r.minX,y:r.maxY)))
        setPage(doc.index(for:pg)+1)
        if selectFirst {
            let rows=(byPage[page] ?? []).filter{algorithmByBlock[$0.id]==nil}
            if let t=rows.first(where:{notes[$0.id] != nil}) ?? rows.first(where:{$0.text.count>55}) ?? rows.first {select(t,excerpt:false)}
            else {selected="";pdf.highlight(nil)}
        }
    }
    func select(_ t:Block,reveal:Bool=false,keepPanel:Bool=false,excerpt:Bool=true,scrollNotes:Bool=true) {
        if !keepPanel,excerpt,let item=algorithmByBlock[t.id] {showVisual(item,reveal:reveal);return}
        if !keepPanel && (insightOpen || cropping) {closeInsight()}
        pdf.clearPreview()
        if showExcerpt != excerpt {showExcerpt=excerpt}
        if selected != t.id {
            selected=t.id
            if let b=book {prefs.set(t.id,forKey:"select."+b.id);prefs.set(t.page,forKey:"page."+b.id)}
        }
        if scrollNotes {jumpCount+=1}
        if reveal {pdf.reveal(t)}
        pdf.highlight(t)
        if excerpt {pdf.acknowledge()}
    }
    func move(_ dir:Int) {
        if visualsOpen {moveVisual(dir);return}
        let rows=notes.isEmpty ? index.blocks.filter{algorithmByBlock[$0.id]==nil && ($0.id==selected || $0.text.count>65)}:visible
        guard !rows.isEmpty else{return}
        let pos=rows.firstIndex(where:{$0.id==focusID}) ?? -1
        select(rows[max(0,min(rows.count-1,pos+dir))],reveal:true)
    }
    func magnify(_ delta:Double){
        zoom=delta==0 ? 1:min(3.0,max(0.65,zoom+delta))
        pdf.fit()
    }
    func agent(_ scope:String,script:String){
        let tool="'"+resources.appendingPathComponent("bandu").path.replacingOccurrences(of:"'",with:"'\\''")+"'"
        let header="本机伴读命令为 "+tool+"，下文 bandu 均指该可执行文件。\n"
        if scope=="classify" || scope=="reclassify" {
            let request = scope=="classify" ? "请为本机论文库中尚未分类的论文设置主题。" : "请按研究问题重新整理本机论文库的主题，复用合适的已有类别。仅对需要变更的论文使用 --replace。"
            copy(header+request+"\n\n"+script)
        } else {
            guard let b=book else{return}
            var range="全文"
            if scope=="paragraph",let a=selection {
                range="第 \(a.page) 页的段落 \(a.id)" + (notes[a.id] == nil ? "" : "（只更新这一段）")
            }
            if scope=="page" {range="第 \(page) 页"}
            let mode = scope=="new" ? "请独立撰写全文新版，完整合并一次提交，用 --new，不继承已有伴读。" : "按段分别写，保留已有的单段伴读。"
            let base="以复制任务时的版本为来源，读取和写入都指定 --version \""+active+"\"。"
            copy(header+"请为《"+b.title+"》填写中文伴读。论文 ID 为 "+b.id+"，范围为"+range+"。"+mode+base+"提交时用 --agent 标明你是谁。\n\n"+script)
        }
        toast("已复制给 Agent 的任务")
    }
}

// Follow headings in reading order, including when several chapters start on the same page.
extension Catalog {
    func sectionLabels()->[String:String]{
        let labels=["abstract":"摘要","introduction":"引言","relatedwork":"相关工作","background":"背景",
                    "method":"方法","methods":"方法","methodology":"方法","approach":"方法","experiments":"实验",
                    "results":"结果","discussion":"讨论","limitations":"局限","conclusion":"结论","conclusions":"结论",
                    "references":"参考文献","appendix":"附录","acknowledgments":"致谢","acknowledgements":"致谢"]
        func clean(_ text:String)->String {
            text.lowercased().filter{$0.isLetter}
        }
        let byPage=Dictionary(grouping:toc,by:{ $0.page })
        var result=[String:String]()
        var heading:String?
        for b in blocks {
            if b.text.count<130 {
                let token=clean(b.text)
                if !token.isEmpty,let match=byPage[b.page]?.first(where:{clean($0.title)==token}){
                    heading=labels[token] ?? match.title
                } else if let basic=labels[token],b.text.count<=token.count+10 {
                    heading=basic
                }
            }
            if let heading {result[b.id]=heading}
        }
        return result
    }
}
