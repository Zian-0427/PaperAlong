import SwiftUI
import PDFKit

// Render in the PDF view's coordinate system. The overlay never becomes a PDF annotation.
final class Marker:NSView {
    weak var pdf:ReaderPDF?
    private let flash=CAShapeLayer()
    func stopPulse(){flash.removeAllAnimations();flash.removeFromSuperlayer()}
    func pulse(_ path:CGPath) {
        guard let layer else{return}
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flash.frame=bounds
        flash.path=path
        flash.fillColor=Brand.highlighter
        flash.opacity=0
        layer.addSublayer(flash)
        let fade=CABasicAnimation(keyPath:"opacity")
        fade.fromValue=0.29;fade.toValue=0;fade.duration=0.42
        fade.timingFunction=CAMediaTimingFunction(name:.easeOut)
        flash.add(fade,forKey:"selection")
        CATransaction.commit()
    }
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect) {
        guard let pdf,let s=pdf.store,let doc=pdf.document else{return}
        NSBezierPath(rect:bounds.intersection(dirtyRect)).addClip()
        NSGraphicsContext.current?.shouldAntialias=true
        if s.cropping {
            if let r=pdf.cropRect {
                let box=NSBezierPath(rect:convert(r,from:pdf))
                NSColor(cgColor:Brand.action)!.withAlphaComponent(0.1).setFill()
                box.fill()
                NSColor(cgColor:Brand.action)!.withAlphaComponent(1).setStroke()
                box.lineWidth=2;box.stroke()
            }
            return
        }
        let selectedParts=s.currentVisual==nil && pdf.readingHover==nil ? s.members(s.selected).flatMap{$0.fragments}:[]
        for p in pdf.visiblePages {
            let page=doc.index(for:p)+1
            if let b=pdf.readingHover,s.currentVisual==nil {
                for part in s.members(b.id).flatMap({$0.fragments}) where part.page==page {paint(part,p,pdf,0.20,true)}
                continue
            }
            let blocks=selectedParts.filter{$0.page==page}
            if let v=s.currentVisual,v.page==page {outline(v,p,pdf,true)}
            if let v=pdf.hoverVisual,v.page==page,v.id != s.currentVisual?.id {outline(v,p,pdf,false)}
            if let h=pdf.hover,h.page==page,!blocks.contains(where:{$0.id==h.id}){paint(h,p,pdf,0.055,false)}
            for b in blocks {paint(b,p,pdf,b.id==s.selected ? 0.13:0.07,b.id==s.selected)}
        }
    }
    func outline(_ v:Visual,_ page:PDFPage,_ pdf:ReaderPDF,_ selected:Bool){
        let frame=convert(pdf.convert(v.block.bounds(page),from:page),from:pdf)
        let line=NSBezierPath(roundedRect:frame.insetBy(dx:-1,dy:-1),xRadius:5,yRadius:5)
        NSColor(cgColor:Brand.action)!.withAlphaComponent(selected ? 0.9:0.52).setStroke()
        line.lineWidth=selected ? 2:1.3
        line.stroke()
    }
    func paint(_ b:Block,_ p:PDFPage,_ pdf:ReaderPDF,_ alpha:CGFloat,_ primary:Bool) {
        let pageRect=convert(pdf.convert(p.bounds(for:.cropBox),from:p),from:pdf)
        let lines=b.areas(p).map{convert(pdf.convert($0,from:p),from:pdf).intersection(pageRect)}.filter{!$0.isEmpty}
        let boxes=NSBezierPath()
        for line in lines {boxes.append(NSBezierPath(rect:line.insetBy(dx:-1.3,dy:-0.35).intersection(pageRect)))}
        NSColor(cgColor:Brand.highlighter)!.withAlphaComponent(alpha*1.5).setFill()
        boxes.fill()
        if primary, let first=lines.first {
            let frame=lines.reduce(first){$0.union($1)}
            NSColor(cgColor:Brand.action)!.withAlphaComponent(0.94).setFill()
            NSBezierPath(roundedRect:CGRect(x:max(pageRect.minX,frame.minX-6),y:frame.minY,width:2.6,height:frame.height),xRadius:1.3,yRadius:1.3).fill()
        }
    }
}
final class ReaderPDF:PDFView {
    private var displayedTheme:String?
    func applyTheme(_ palette:Palette) {
        guard displayedTheme != palette.id else{return}
        displayedTheme=palette.id
        backgroundColor=NSColor(cgColor:Brand.swatch(palette.surround))!
        tint.needsDisplay=true
    }
    weak var store:Store?
    var switching=false
    private var down:NSPoint?
    private var cropOrigin:NSPoint?
    var cropRect:CGRect?
    func resetCrop(){down=nil;cropOrigin=nil;cropRect=nil;repaint()}
    private var handler:Any?
    private var lastWidth:CGFloat=0
    private let tint=Marker()
    private weak var clip:NSClipView?
    var hover:Block?
    var hoverVisual:Visual?
    private(set) var readingHover:Block?
    func clearPreview(){
        readingHover=nil;tint.needsDisplay=true
    }
    func preview(_ b:Block,inside:Bool){
        if !inside {
            if readingHover?.id==b.id {clearPreview()}
            return
        }
        guard let s=store,!s.cropping,!s.insightOpen,s.notes[b.id] != nil else{return}
        // A passive hover may mark already-visible lines. It never scrolls
        // PDFKit or persists a new page as the reader's place.
        let visible=s.members(b.id).contains { member in
            member.fragments.contains { part in
                guard let p=document?.page(at:part.page-1) else{return false}
                return bounds.intersects(convert(part.bounds(p),from:p))
            }
        }
        guard visible else {clearPreview();return}
        readingHover=b;tint.needsDisplay=true
    }

    // A single ink pulse, confined to the selected lines. No redraw timer.
    func acknowledge() {
        tint.stopPulse()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !switching,window != nil,let s=store,let doc=document else{return}
        let fragments=s.currentVisual.map{[$0.block]} ?? s.members(s.selected).flatMap{$0.fragments}
        let path=CGMutablePath()
        for page in visiblePages {
            let number=doc.index(for:page)+1
            for fragment in fragments where fragment.page==number {
                for r in fragment.areas(page) {
                    let box=tint.convert(convert(r,from:page),from:self).intersection(tint.bounds)
                    if !box.isEmpty {path.addRect(box)}
                }
            }
        }
        if !path.isEmpty {tint.pulse(path)}
    }
    override init(frame:NSRect) {
        super.init(frame:frame)
        displayBox = .cropBox
        displayMode = .singlePageContinuous;displayDirection = .vertical
        displaysPageBreaks=true;pageBreakMargins=NSEdgeInsets(top:7,left:9,bottom:7,right:9)
        applyTheme(Brand.theme)
        minScaleFactor=0.2; maxScaleFactor=8
        tint.pdf=self
        tint.clipsToBounds=true
        tint.wantsLayer=true
        NotificationCenter.default.addObserver(self,selector:#selector(changedPage),name:.PDFViewPageChanged,object:self)
        NotificationCenter.default.addObserver(self,selector:#selector(repaint),name:.PDFViewScaleChanged,object:self)
        handler=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp,.leftMouseDragged,.mouseMoved,.keyDown]){[weak self] ev in
            guard let self=self,let w=self.window,ev.window===w else{return ev}
            // This window-level monitor runs before SwiftUI hit testing. Demo
            // clicks and Escape belong to the tutorial, even above a PDF.
            guard self.store?.tour == nil else {self.down=nil;return ev}
            if ev.type == .keyDown {
                if self.store?.cropping==true && ev.keyCode==53 {self.store?.cropping=false;return nil}
                return ev
            }
            let loc=self.convert(ev.locationInWindow,from:nil)
            if let store=self.store,store.cropping {
                if ev.type == .leftMouseDown && self.bounds.contains(loc){
                    self.cropOrigin=loc
                    return nil
                }
                if let start=self.cropOrigin {
                    if ev.type == .leftMouseDragged {
                        self.cropRect=CGRect(x:min(start.x,loc.x),y:min(start.y,loc.y),width:abs(start.x-loc.x),height:abs(start.y-loc.y))
                        self.tint.needsDisplay=true
                        return nil
                    }
                    if ev.type == .leftMouseUp {
                        store.inspectSelection(start,loc)
                        return nil
                    }
                }
                return ev
            }
            if ev.type == .mouseMoved {
                let (visual,text)=self.hit(loc)
                if self.hoverVisual?.id != visual?.id || self.hover?.id != text?.id {
                    self.hoverVisual=visual;self.hover=text;self.tint.needsDisplay=true
                }
            } else if ev.type == .leftMouseDown {self.down=self.bounds.contains(loc) ? loc:nil}
            else if ev.type == .leftMouseDragged,let start=self.down {
                if hypot(start.x-loc.x,start.y-loc.y)>=4 {self.down=nil}
            } else if ev.type == .leftMouseUp,let start=self.down {
                self.down=nil
                if ev.clickCount==1 && hypot(start.x-loc.x,start.y-loc.y)<4 {
                    let (visual,text)=self.hit(loc,skipVisual:ev.modifierFlags.contains(.option))
                    if let v=visual{self.store?.showVisual(v,reveal:false)}
                    else if let t=text{self.store?.select(t)}
                }
            }
            return ev
        }
    }
    required init?(coder:NSCoder){fatalError()}
    deinit {if let h=handler{NSEvent.removeMonitor(h)}}
    func reset(_ doc:PDFDocument) {
        hover=nil;hoverVisual=nil
        clearPreview()
        document=doc
        if let old=clip {NotificationCenter.default.removeObserver(self,name:NSView.boundsDidChangeNotification,object:old)}
        clip=documentView?.enclosingScrollView?.contentView
        if let v=clip {
            v.postsBoundsChangedNotifications=true
            NotificationCenter.default.addObserver(self,selector:#selector(scrolled),name:NSView.boundsDidChangeNotification,object:v)
        }
        if tint.superview !== self {addSubview(tint,positioned:.above,relativeTo:nil)}
        tint.frame=bounds
        tint.autoresizingMask=[.width,.height]
        window?.acceptsMouseMovedEvents=true
        fit()
    }
    override func layout(){
        super.layout()
        if bounds.width>100 && abs(lastWidth-bounds.width)>0.5 {
            lastWidth=bounds.width
            DispatchQueue.main.async{ [weak self] in self?.fit() }
        }
        tint.needsDisplay=true
    }
    func fit(){
        guard let p=currentPage ?? document?.page(at:0),bounds.width>100 else{return}
        let r=p.bounds(for:.cropBox)
        let w=p.rotation%180==0 ? r.width:r.height
        let scale=(bounds.width-28)/max(1,w)*(store?.zoom ?? 1)
        if abs(scaleFactor-scale)>0.001 {scaleFactor=scale}
        repaint()
    }
    private var pageUpdatePending=false
    @objc func changedPage(){
        repaint()
        guard !pageUpdatePending,!switching else{return}
        pageUpdatePending=true
        DispatchQueue.main.async { [weak self] in
            self?.pageUpdatePending=false
            guard let s=self,!s.switching,let p=s.currentPage,let doc=s.document else{return}
            let idx=doc.index(for:p)
            if idx>=0 && idx<doc.pageCount{s.store?.setPage(idx+1)}
        }
    }
    @objc func scrolled(){repaint();store?.link.pdfMoved()}
    @objc func repaint(){tint.stopPulse();readingHover=nil;hover=nil;hoverVisual=nil;tint.needsDisplay=true}
    func hit(_ point:NSPoint,skipVisual:Bool=false)->(Visual?,Block?) {
        guard bounds.contains(point),let p=page(for:point,nearest:false),let doc=document,let s=store else{return (nil,nil)}
        let q=convert(point,to:p)
        if p.annotation(at:q)?.type=="Link"{return (nil,nil)}
        let number=doc.index(for:p)+1
        if !skipVisual,let v=s.visualsByPage[number]?.first(where:{$0.block.bounds(p).contains(q)}) {return (v,nil)}
        var winner:Block?
        var best=Double.infinity
        for b in s.byPage[number] ?? [] where b.bounds(p).insetBy(dx:-2,dy:-2).contains(q) {
            for line in b.areas(p) where line.insetBy(dx:-1.4,dy:-1).contains(q) {
                let dist=abs(q.y-line.midY)/max(1,line.height)+(line.contains(q) ? 0.0:1.0)
                if dist<best {best=dist;winner=b}
            }
        }
        return (nil,winner)
    }
    func highlight(_ block:Block?){tint.needsDisplay=true}
    func reveal(_ block:Block) {
        guard let p=document?.page(at:block.page-1) else{return}
        let r=block.bounds(p),b=p.bounds(for:.cropBox)
        let y=min(b.maxY,r.maxY+45/scaleFactor)
        go(to:PDFDestination(page:p,at:NSPoint(x:max(b.minX,r.minX-30),y:y)))
    }
}
struct DocumentPane:NSViewRepresentable {
    let pdf:ReaderPDF
    let palette:Palette
    func makeNSView(context:Context)->ReaderPDF {pdf}
    func updateNSView(_ view:ReaderPDF,context:Context){
        view.applyTheme(palette)
    }
}
