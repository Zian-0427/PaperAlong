import SwiftUI
import PDFKit

// Two-way scroll following between the PDF (left) and the passage cards
// (right). Whichever side received the latest user input (wheel, trackpad,
// scroller drag, paging keys) is the leader; the other side only follows and
// can never lead back, so there is no feedback loop. Hovering and clicking are
// unaffected: hover never scrolls, and a click jump is a one-shot, not a follow.
enum ScrollSide {case pdf,notes}

struct RowFrames:PreferenceKey {
    static var defaultValue=[String:CGRect]()
    static func reduce(value:inout [String:CGRect],nextValue:()->[String:CGRect]){
        value.merge(nextValue()){$1}
    }
}

final class ScrollLink {
    static let idle:TimeInterval=0.45      // leader stays leader this long after its last input
    static let interval:TimeInterval=1.0/60
    unowned let store:Store
    weak var notes:NSScrollView?
    private var frames=[String:(top:CGFloat,height:CGFloat)]()  // content coordinates, realized rows only
    private var inset:CGFloat=0                                  // height of the bar above the cards
    private var reveal:((String)->Void)?
    var leader:ScrollSide?
    var lastInput=Date.distantPast
    var quietUntil=Date.distantPast
    var dragging=false
    private var queued=false
    private var lastRun=Date.distantPast
    private var monitor:Any?
    private var observed:NSClipView?
    private var anchors:(key:String,list:[Anchor])=("",[])
    struct Anchor {let row:String;let index:Int;let count:Int;let page:Int;let top:CGFloat;let bottom:CGFloat}

    init(_ store:Store){
        self.store=store
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.leftMouseDown,.leftMouseDragged,.leftMouseUp,.keyDown]){[weak self] ev in
            self?.input(ev);return ev
        }
    }
    deinit {if let monitor {NSEvent.removeMonitor(monitor)}}

    // MARK: wiring
    func attach(_ scroll:NSScrollView,reveal:@escaping (String)->Void){
        notes=scroll;self.reveal=reveal
        let clip=scroll.contentView
        guard observed !== clip else{return}
        if let observed {NotificationCenter.default.removeObserver(self,name:NSView.boundsDidChangeNotification,object:observed)}
        observed=clip;clip.postsBoundsChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(notesMoved),name:NSView.boundsDidChangeNotification,object:clip)
    }
    func detach(_ scroll:NSScrollView){
        guard notes===scroll else{return}
        if let observed {NotificationCenter.default.removeObserver(self,name:NSView.boundsDidChangeNotification,object:observed)}
        observed=nil;notes=nil;reveal=nil;frames=[:];leader=nil
    }
    func measure(_ rows:[String:CGRect],inset:CGFloat){
        self.inset=inset
        guard let clip=notes?.contentView else{return}
        let offset=clip.bounds.origin.y
        frames=rows.mapValues{(top:$0.minY+offset,height:$0.height)}
    }
    // A click jump or any other programmatic scroll must not start a follow.
    func settle(){leader=nil;quietUntil=Date().addingTimeInterval(0.6)}

    private var enabled:Bool {
        store.scrollLink && !store.cropping && store.tour==nil && !store.insightOpen && !store.library && !store.showsReadingStart
            && notes?.window != nil && store.pdf.window != nil
    }
    func pdfScroll()->NSScrollView? {store.pdf.documentView?.enclosingScrollView}

    // MARK: who is leading
    private func input(_ ev:NSEvent){
        guard let window=notes?.window,ev.window===window else{return}
        var side:ScrollSide?
        let loc=ev.locationInWindow
        switch ev.type {
        case .scrollWheel:
            if let n=notes,n.convert(n.bounds,to:nil).contains(loc) {side = .notes}
            else if store.pdf.convert(store.pdf.bounds,to:nil).contains(loc) {side = .pdf}
        case .leftMouseDown:
            if let hit=window.contentView?.hitTest(loc),hit is NSScroller {
                let owner=(hit as? NSScroller).flatMap{s in s.superview as? NSScrollView}
                if owner===notes {side = .notes} else if owner===pdfScroll() {side = .pdf}
                dragging=side != nil
            }
        case .leftMouseDragged:
            if dragging {side=leader}
        case .leftMouseUp:
            dragging=false
            if leader != nil {lastInput=Date()}
        case .keyDown:
            if let view=window.firstResponder as? NSView,view===store.pdf || view.isDescendant(of:store.pdf) {
                if [116,121,115,119,125,126,49].contains(ev.keyCode) {side = .pdf}
            }
        default:break
        }
        guard let side else{return}
        leader=side;lastInput=Date();quietUntil = .distantPast
    }
    private func leads(_ side:ScrollSide)->Bool {
        leader==side && (dragging || Date().timeIntervalSince(lastInput)<Self.idle) && Date()>=quietUntil
    }

    // MARK: following
    @objc private func notesMoved(){if leads(.notes) {schedule()}}
    func pdfMoved(){if leads(.pdf) {schedule()}}
    private func schedule(){
        guard !queued else{return}
        queued=true
        let wait=max(0,Self.interval-Date().timeIntervalSince(lastRun))
        DispatchQueue.main.asyncAfter(deadline:.now()+wait){[weak self] in
            guard let self else{return}
            self.queued=false;self.lastRun=Date()
            self.follow()
        }
    }
    private func follow(){
        guard enabled,let side=leader,leads(side) else{return}
        if side == .notes {followPDF()} else {followNotes()}
    }

    // Card list in reading order, with the PDF span of every source fragment.
    private func table()->[Anchor] {
        let key="\(store.book?.id ?? "")|\(store.visible.count)|\(store.visible.first?.id ?? "")|\(store.visible.last?.id ?? "")|\(store.notes.count)"
        if anchors.key==key {return anchors.list}
        var list=[Anchor]()
        if let doc=store.pdf.document {
            for row in store.visible {
                let parts=store.members(row.id).flatMap{$0.fragments}
                for (i,part) in parts.enumerated() {
                    guard let page=doc.page(at:part.page-1) else{continue}
                    let r=part.bounds(page)
                    if r.isNull || r.isEmpty {continue}
                    list.append(Anchor(row:row.id,index:i,count:parts.count,page:part.page,top:r.maxY,bottom:r.minY))
                }
            }
        }
        anchors=(key,list);return list
    }

    // The card whose source sits under the top line of the PDF, and how far through it.
    func pdfRow()->(String,CGFloat)? {
        let pdf=store.pdf
        guard let doc=pdf.document,let (page,y)=pdfLine() else{return nil}
        let number=doc.index(for:page)+1
        // First card, in reading order, whose source is not wholly above the line.
        let list=table()
        guard !list.isEmpty else{return nil}
        let hit=list.first{$0.page>number || ($0.page==number && $0.bottom<=y)} ?? list.last!
        var f:CGFloat=0
        if hit.page==number,hit.top>hit.bottom {f=min(1,max(0,(hit.top-y)/(hit.top-hit.bottom)))}
        else if hit.page<number {f=1}
        return (hit.row,(CGFloat(hit.index)+f)/CGFloat(hit.count))
    }
    private func followNotes(){
        guard let (row,share)=pdfRow() else{return}
        place(row:row,share:share)
    }
    private func place(row:String,share:CGFloat){
        guard let scroll=notes else{return}
        guard let frame=frames[row] else {
            reveal?(row)
            // Let the lazy stack realize the row, then refine on the next tick.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.05){[weak self] in self?.schedule()}
            return
        }
        let clip=scroll.contentView
        let line=frame.top+share*frame.height
        let want=line-inset-6
        let content=scroll.documentView?.bounds.height ?? 0
        let low = -scroll.contentInsets.top
        let high=max(low,content-clip.bounds.height+scroll.contentInsets.bottom)
        let target=min(high,max(low,want))
        guard abs(target-clip.bounds.origin.y)>0.5 else{return}
        clip.scroll(to:NSPoint(x:clip.bounds.origin.x,y:target))
        scroll.reflectScrolledClipView(clip)
    }

    // The page and page-space y under a line just inside the top of the PDF view.
    private func pdfLine()->(PDFPage,CGFloat)? {
        let pdf=store.pdf
        let y=pdf.isFlipped ? pdf.bounds.minY+8:pdf.bounds.maxY-8
        let point=NSPoint(x:pdf.bounds.midX,y:y)
        guard let page=pdf.page(for:point,nearest:true) else{return nil}
        return (page,pdf.convert(point,to:page).y)
    }

    // The card under the top line of the list, and how far through it the line is.
    func notesRow()->(String,CGFloat)? {
        guard let scroll=notes else{return nil}
        let line=scroll.contentView.bounds.origin.y+inset+6
        let known=store.visible.compactMap{r in frames[r.id].map{(r.id,$0)}}
        if let first=known.first,line<first.1.top {return (first.0,0)}
        for (id,f) in known where line>=f.top && line<f.top+f.height+4 {
            return (id,min(1,max(0,(line-f.top)/max(1,f.height))))
        }
        if let last=known.last,line>=last.1.top+last.1.height {return (last.0,1)}
        return nil
    }
    private func followPDF(){
        guard let doc=store.pdf.document,let (row,share)=notesRow() else{return}
        let list=table().filter{$0.row==row}
        guard !list.isEmpty else{return}
        let at=min(list.count-1,Int(share*CGFloat(list.count)))
        let part=list[at]
        let local=min(1,max(0,share*CGFloat(list.count)-CGFloat(at)))
        let y=part.top-local*(part.top-part.bottom)
        guard let page=doc.page(at:part.page-1) else{return}
        scrollPDF(page,y)
    }
    private func scrollPDF(_ page:PDFPage,_ y:CGFloat){
        let pdf=store.pdf
        guard let (now,nowY)=pdfLine() else{return}
        if now===page && abs(nowY-y)<0.6 {return}
        let edge=NSPoint(x:pdf.bounds.minX,y:pdf.isFlipped ? pdf.bounds.minY+8:pdf.bounds.maxY-8)
        let x=pdf.convert(edge,to:page).x
        pdf.go(to:PDFDestination(page:page,at:NSPoint(x:x,y:y+8/pdf.scaleFactor)))
    }
}

// Finds the card list's scroll view once SwiftUI has built it.
struct ScrollProbe:NSViewRepresentable {
    let link:ScrollLink
    let reveal:(String)->Void
    final class Probe:NSView {
        var onScroll:((NSScrollView)->Void)?
        var onGone:(()->Void)?
        weak var found:NSScrollView?
        override func viewDidMoveToWindow(){
            super.viewDidMoveToWindow()
            DispatchQueue.main.async{[weak self] in
                guard let self,let s=self.enclosingScrollView else{return}
                self.found=s;self.onScroll?(s)
            }
        }
    }
    func makeNSView(context:Context)->Probe {
        let v=Probe()
        v.onScroll={[link,reveal] s in link.attach(s,reveal:reveal)}
        v.onGone={[weak link,weak v] in if let s=v?.found {link?.detach(s)}}
        return v
    }
    func updateNSView(_ view:Probe,context:Context){
        if let s=view.found ?? view.enclosingScrollView {link.attach(s,reveal:reveal)}
    }
    static func dismantleNSView(_ view:Probe,coordinator:()){view.onGone?()}
}
