import SwiftUI

struct ReadingMeter:Decodable {
    var pages:Int?, textTotal:Int?, textSaved:Int?, visualTotal:Int?, visualSaved:Int?
    var translationTotal:Int?, translationSaved:Int?, translationBatch:Int?, translationBatches:Int?, translationState:String?
    var guideReady:Bool?, stage:String?, savedPage:Int?, mappingPage:Int?
    var readState:String?, mapState:String?, readTime:Double?, mapTime:Double?
    var readChars:Int?, mapChars:Int?, sample:String?
}
final class ReadingRun:ObservableObject {
    @Published var usage:String?
    @Published var usageDetail:String?
    @Published var meter=ReadingMeter()
    @Published var stage="连接阅读 Agent"
    @Published var ended:Date?
    @Published var ticks=[(Date,String)]()
    var span:ReadingSpan?
    var versionID:String?
    var restored=false
    let started=Date()
    let model:String
    @Published var title:String
    init(_ who:String,_ paper:String){model=who;title=paper}
    // Reconstruct counts from this version only. Never invent a duration after reopening.
    convenience init(_ v:Edition,_ paper:String){
        self.init(v.label,paper)
        restored=true;usage=v.usage;usageDetail=v.usageDetail
        versionID=v.id;span=v.pageRange
        ended=started
        let saved=v.insightIds ?? [:], pending=v.pendingInsights ?? []
        let missing=v.pendingIds?.count ?? 0
        meter.textSaved=v.units.count
        meter.textTotal=v.units.count+missing
        if let done=v.translations?.count,done>0 {
            meter.translationSaved=done;meter.translationTotal=max(done,v.units.count+missing)
        }
        meter.guideReady=saved["guide"] != nil
        let n=saved.keys.filter{$0 != "guide"}.count
        meter.visualSaved=n
        meter.visualTotal=n+pending.filter{$0 != "guide"}.count
        stage=missing+pending.count==0 ? "伴读已完成":"已保存部分伴读，可继续补充"
    }
    func event(_ text:String){
        guard !text.isEmpty,text != stage else{return}
        stage=text;ticks=Array((ticks+[(Date(),text)]).suffix(6))
    }
    func finish(_ text:String){event(text);ended=Date()}
    func time(_ date:Date)->String {
        let seconds=max(0,Int(date.timeIntervalSince(started)))
        return String(format:"%02d:%02d",seconds/60,seconds%60)
    }
    // Only show progress for a phase that has reported both counts.
    var stageProgress:CGFloat? {
        let counts:(Int?,Int?)
        switch meter.stage {
        case "正文","补读": counts=(meter.textSaved,meter.textTotal)
        case "译文": counts=(meter.translationSaved,meter.translationTotal)
        case "图表与公式": counts=(meter.visualSaved,meter.visualTotal)
        default:return nil
        }
        guard let saved=counts.0,let total=counts.1,total>0 else{return nil}
        return min(1,max(0,CGFloat(saved)/CGFloat(total)))
    }
    var summary:String {
        if restored{return "本版完成情况"}
        if ended != nil{return "上次伴读"}
        if stage=="正在识别正文范围" {return "识别正文范围"}
        if meter.mapState=="retry" || meter.readState=="retry" {return "连接重试中"}
        if meter.stage=="拾遗" {return "拾遗 · 核对漏段"}
        if meter.stage=="补读",let n=meter.textTotal,let k=meter.textSaved,k<n{return "补读剩余 \(n-k) 段"}
        if meter.stage=="译文" {return "译文 \(meter.translationSaved ?? 0)/\(meter.translationTotal ?? 0)"}
        if meter.stage=="图表与公式" {return "图表 \(meter.visualSaved ?? 0)/\(meter.visualTotal ?? 0)"}
        if meter.stage=="全局导读" {return (meter.mapTime ?? 0) > (meter.readTime ?? 0) ? "对齐导读":"撰写导读"}
        if meter.stage=="正文",meter.guideReady==true,(meter.textSaved ?? 0)==0 {return "撰写逐段伴读"}
        if let n=meter.textSaved,n>0 {return "已对齐 \(n)/\(meter.textTotal ?? n) 段"}
        if meter.mapState != nil {return "正在对齐首批"}
        if let n=meter.readChars,n>0 {return "已收到 \(n) 字"}
        if meter.readState=="accepted" {return "等待首段"}
        if let span,span.mode != "full" {return "伴读 "+span.pages+" 页"}
        if let pages=meter.pages {return "通读 \(pages) 页"}
        return "正在连接"
    }
}

private struct RunClock<Content:View>:View {
    let ended:Date?
    @ViewBuilder let display:(Date)->Content
    var body:some View {
        if let ended {display(ended)}
        else {TimelineView(.periodic(from:.now,by:1)){display($0.date)}}
    }
}

struct ReadingStatusText:View {
    @ObservedObject var run:ReadingRun
    let problem:String?
    var body:some View {
        Text(run.ended==nil ? run.summary:problem==nil ? "伴读已完成":"伴读未完成")
            .font(.system(size:11)).monospacedDigit().foregroundStyle(Color.secondary)
            .lineLimit(1).fixedSize()
    }
}

struct BackgroundReadings:View {
    @ObservedObject var s:Store
    var body:some View {
        let others=s.backgroundReadings
        if !others.isEmpty {
            Divider()
            ScrollView {
                VStack(spacing:0) {
                    ForEach(others){task in
                        let book=s.books.first{$0.id==task.id} ?? task.book
                        Button{s.openBook(book)}label:{
                            HStack(spacing:7){
                                Image(systemName:task.running ? "book":task.problem==nil ? "checkmark.circle":"exclamationmark.circle")
                                Text("后台").fixedSize()
                                Text(book.title).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength:0)
                                ReadingStatusText(run:task.run,problem:task.problem)
                                Image(systemName:"arrow.up.right").font(.system(size:10))
                            }.font(.system(size:11.5)).foregroundStyle(Color.secondary)
                                .padding(.horizontal,16).frame(height:30).contentShape(Rectangle())
                        }.buttonStyle(TouchStyle(scale:0.99)).disabled(!s.busy.isEmpty)
                          .help(book.title+"\n"+(task.problem ?? "点击切换到这篇论文"))
                    }
                }
            }.scrollBounceBehavior(.basedOnSize).frame(height:CGFloat(min(others.count,3))*30)
                .background(paper)
        }
    }
}

struct RunStatus:View {
    @ObservedObject var run:ReadingRun
    var compact=false
    let stop:()->Void
    @State private var open=false
    var body:some View {
        RunClock(ended:run.ended){now in
            Button{open.toggle()} label:{
                HStack(spacing:7) {
                    LeafCompanions(width:compact ? 40:46)
                    Text(run.summary).font(.system(size:14,weight:.semibold)).lineLimit(1)
                        .contentTransition(.numericText()).respond(to:run.summary,with:Motion.slide)
                    if !compact {Text(run.time(now)).monospacedDigit().opacity(0.8)}
                    Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
                }.padding(.leading,8).padding(.trailing,15).frame(height:40)
                    .overlay(alignment:.bottom){
                        if let progress=run.stageProgress {
                            GeometryReader {space in
                                Capsule().fill(paint(Brand.theme.buttonLabel).opacity(0.22))
                                    .overlay(alignment:.leading) {
                                        Capsule().fill(paint(Brand.theme.buttonLabel).opacity(0.9))
                                            .frame(width:space.size.width*progress)
                                            .respond(to:progress,with:Motion.slide)
                                    }
                            }.frame(height:2).padding(.leading,compact ? 53:60).padding(.trailing,24).padding(.bottom,5)
                        }
                    }
            }.buttonStyle(CompanionButtonStyle()).fixedSize().help("查看伴读进度或停止生成").accessibilityLabel("伴读进度，"+run.summary)
        }.fixedSize().popover(isPresented:$open,arrowEdge:.bottom){
            VStack(spacing:0){
                ScrollView{RunDetail(run:run)}.frame(maxHeight:410)
                Divider()
                HStack{
                    Text("已保存的内容会保留").font(.callout).foregroundStyle(muted)
                    Spacer()
                    Button("停止伴读"){open=false;stop()}
                }.padding(14)
            }.frame(width:354).background(card)
        }
    }
}
struct RunDetail:View {
    @ObservedObject var run:ReadingRun
    func line(_ title:String,_ value:String)->some View {
        HStack{Text(title).foregroundStyle(muted);Spacer();Text(value).monospacedDigit().lineLimit(1)}
    }
    func state(_ role:String?,_ text:Bool)->String {
        switch role {
        case "sending":return "正在发送"
        case "retry":return "连接重试中"
        case "accepted":return text ? "等待正文":"等待映射"
        case "output":return text ? "正在写中文":"正在返回映射"
        case "returned":return "本轮已返回"
        default:return text ? "正在准备原文":"等待中文"
        }
    }
    var body:some View {
        let m=run.meter
        RunClock(ended:run.ended){now in
            let last=max(m.readTime ?? 0,m.mapTime ?? 0,run.ticks.last?.0.timeIntervalSince1970 ?? 0)
            let idle=Int(max(0,now.timeIntervalSince1970-(last==0 ? run.started.timeIntervalSince1970:last)))
            VStack(alignment:.leading,spacing:11){
                HStack{LeafCompanions(width:44);Text("伴读进度").font(.headline);Spacer();if !run.restored {Text(run.time(now)).monospacedDigit()}}
                Text(run.title).lineLimit(1).truncationMode(.middle)
                if let span=run.span {Text(span.summary).foregroundStyle(accent).fontWeight(.medium)}
                Text(run.model).font(.caption).foregroundStyle(muted).lineLimit(1)
                Divider()
                HStack{Text(run.stage).foregroundStyle(accent).lineLimit(2);Spacer()}
                if m.stage=="译文",let n=m.translationTotal,n>0 {
                    ProgressView(value:Double(m.translationSaved ?? 0),total:Double(n)).tint(accent).respond(to:m.translationSaved,with:Motion.slide)
                } else if let n=m.textTotal,n>0 {
                    ProgressView(value:Double(m.textSaved ?? 0),total:Double(n)).tint(accent).respond(to:m.textSaved,with:Motion.slide)
                }
                if (m.textTotal ?? 0)>0 {
                    line("全局导读",m.guideReady==true ? "已对齐":"待完成")
                    line(run.restored ? "本版正文":"本次正文",(m.savedPage.map{"最近对齐第 \($0) 页 · "} ?? "")+"\(m.textSaved ?? 0) / \(m.textTotal ?? 0) 段")
                }
                if let total=m.translationTotal,total>0 {
                    line("忠实译文","\(m.translationSaved ?? 0) / \(total) 段已保存")
                    if let batch=m.translationBatch,let batches=m.translationBatches,run.ended==nil {
                        let phase:[String:String]=["waiting":"等待回复","checking":"核对","saved":"已保存"]
                        line("当前批次","\(batch) / \(batches) · \(phase[m.translationState ?? ""] ?? "准备")")
                    }
                }
                line("图表与公式","\(m.visualSaved ?? 0) / \(m.visualTotal ?? 0) 项")
                if let usage=run.usage {
                    if let detail=run.usageDetail {
                        DisclosureGroup(usage) {
                            Text(detail).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        }.font(.caption).monospacedDigit().foregroundStyle(muted)
                    } else {Text(usage).font(.caption).foregroundStyle(muted)}
                }
                if run.ended==nil {
                    Divider()
                    line("阅读 Agent",state(m.readState,true)+" · \(m.readChars ?? 0) 字")
                    line("对齐 Agent",state(m.mapState,false)+((m.stage=="正文" || m.stage=="补读") && m.mapState != "returned" ? (m.mappingPage.map{" · 第 \($0) 页起"} ?? ""):""))
                    Text(idle<3 ? "刚刚收到进度更新":"已等待 \(idle) 秒，尚无新的输出")
                        .font(.caption).foregroundStyle(idle>=60 ? Color.orange:muted)
                    if idle>=90 { Text("若需停止，已保存的内容会保留。下次点击只补缺失项。").font(.caption).foregroundStyle(muted) }
                }
                if let snippet=m.sample,!snippet.isEmpty {
                    Text("最近返回的中文").font(.caption).foregroundStyle(muted)
                    Text(String(snippet.suffix(76))).font(.callout).lineLimit(4).lineSpacing(3).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(11).background(selectedTint,in:RoundedRectangle(cornerRadius:9))
                }
                if !run.ticks.isEmpty {
                    Divider()
                    ForEach(Array(run.ticks.suffix(3).enumerated()),id:\.offset){_,row in
                        HStack{Text(run.time(row.0)).monospacedDigit();Text(row.1).lineLimit(1)}
                    }.font(.caption).foregroundStyle(muted)
                }
            }.padding(18).frame(width:354).font(.system(size:13)).foregroundStyle(ink)
        }
    }
}
