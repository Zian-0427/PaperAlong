import SwiftUI

// Only the margin animates. In particular, selectable text and the web view
// that typesets mathematics keep their frames and their selection.
private struct PassageMargin:View {
    let number:Int?
    let current,hover:Bool
    let locate:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        VStack(spacing:7) {
            Button(action:locate) {
                ZStack {
                    Circle().fill(accent.opacity(hover ? 0.11:0.045))
                    Circle().fill(Brand.theme.button).opacity(current ? 1:0)
                        .shadow(color:accent.opacity(0.18),radius:3,y:1)
                    if let number {
                        Text(String(format:"%02d",number))
                            .font(.system(size:12.5,weight:.semibold,design:.rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).padding(2)
                    } else {
                        Image(systemName:"text.alignleft").font(.system(size:12))
                    }
                }.frame(width:27,height:27)
                    .foregroundStyle(current ? paint(Brand.theme.buttonLabel):hover ? accent:muted)
                    .scaleEffect(!reduced && (current || hover) ? 1.045:0.95)
                    .respond(to:current,with:Motion.settle)
            }.buttonStyle(TouchStyle()).help("在左侧定位原文")
                .accessibilityLabel(number.map{"定位第 \($0) 段原文"} ?? "定位原文")
            Capsule().fill(ink.opacity(0.08)).frame(width:1)
                .overlay {
                    Capsule().fill(LinearGradient(colors:[accent,markerColor.opacity(0.32)],
                                                  startPoint:.top,endPoint:.bottom))
                        .frame(width:2)
                        .scaleEffect(y:current ? 1:hover ? 0.42:0.01,anchor:.top)
                        .opacity(current ? 0.82:hover ? 0.47:0)
                        .respond(to:current,with:.smooth(duration:0.27))
                }
        }.respond(to:hover,with:Motion.slide)
    }
}

private struct CopyPassage:View {
    let text:String
    @State private var copied=false
    var body:some View {
        Button {copy(text);copied=true} label:{
            Image(systemName:copied ? "checkmark":"doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size:12.5,weight:.medium)).foregroundStyle(copied ? accent:muted)
                .frame(width:25,height:27).contentShape(Rectangle())
        }.buttonStyle(TouchStyle()).respond(to:copied)
            .accessibilityLabel(copied ? "已复制":"复制伴读").help(copied ? "已复制":"复制伴读")
            .task(id:copied){
                guard copied else{return}
                do {try await Task.sleep(for:.seconds(1.3));copied=false} catch {}
            }
    }
}

private struct NoteRow:View {
    @ObservedObject var s:Store
    let block:Block
    @State private var hover=false
    @State private var overLink=false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var overTitle=false
    private var current:Bool {block.id==s.focusID}
    private func locate(_ source:Block) {s.select(source,reveal:true,scrollNotes:false)}

    @ViewBuilder private var source:some View {
        let list=s.members(block.id)
        let end=list.last?.fragments.last?.page ?? block.page
        let range=block.page==end ? "第 \(block.page) 页":"第 \(block.page)–\(end) 页"
        if list.count>1 {
            Menu {
                Button("定位到本条开头"){locate(block)}
                Divider()
                ForEach(list){b in
                    Button("第 \(b.page) 页  ·  "+String(b.text.prefix(40))+"…"){locate(b)}
                }
            }label:{Label(range,systemImage:"doc.plaintext").monospacedDigit()}.foregroundStyle(current ? accent:muted).menuStyle(.borderlessButton).fixedSize()
              .help("查看 \(list.count) 处原文")
        } else {
            Button {locate(block)} label:{
                HStack(spacing:5){
                    Image(systemName:overLink || overTitle ? "arrow.left":"doc.plaintext")
                        .font(.system(size:11)).frame(width:12)
                        .offset(x:(overLink || overTitle) && !reduced ? -2:0)
                    Text(range).monospacedDigit()
                }.foregroundStyle(overLink || overTitle || current ? accent:muted)
                    .frame(height:26).contentShape(Rectangle())
            }.buttonStyle(TouchStyle()).fixedSize().onHover{overLink=$0}
                .respond(to:overLink).respond(to:overTitle).help("定位到左侧原文")
                .accessibilityLabel("定位到原文"+range)
        }
    }
    private var heading:some View {
        HStack(spacing:8) {
            if let chapter=s.chapterStart(block.id) {
                Text(chapter).fontWeight(.semibold).foregroundStyle(night)
                    .lineLimit(1).truncationMode(.tail).layoutPriority(-1).help(chapter)
                Circle().fill(muted.opacity(0.58)).frame(width:2.6,height:2.6)
            }
            source
            Spacer(minLength:0)
            HStack(spacing:6) {
                if let text=s.passageMode == .translation ? s.translations[block.id]:s.notes[block.id]?.text {
                    CopyPassage(text:text)
                        .opacity(hover ? 1:0).allowsHitTesting(hover).accessibilityHidden(!hover)
                        .respond(to:hover)
                }
                AskButton(label:"追问这段"){s.ask(block)}
            }.opacity(current || hover ? 1:0).offset(x:current || hover || reduced ? 0:5)
                .allowsHitTesting(current || hover).respond(to:current || hover,with:Motion.slide)
        }.font(.system(size:12.5,weight:.medium)).foregroundStyle(muted).frame(height:27)
    }
    private var hasContent:Bool {s.notes[block.id] != nil || s.translations[block.id] != nil}
    @ViewBuilder private var translation:some View {
        VStack(alignment:.leading,spacing:7) {
            Text("忠实译文").font(.caption.weight(.semibold)).foregroundStyle(accent)
            if let text=s.translations[block.id] {
                FormulaText(content:text,size:s.textSize,inline:true).foregroundStyle(night)
                    .onTapGesture{locate(block)}
            } else {
                Text(s.isGenerating ? "译文稍后生成":"这段暂无译文，可点击上方「补全译文」。")
                    .font(.system(size:s.textSize-1)).foregroundStyle(muted)
            }
        }
    }
    @ViewBuilder private var explanation:some View {
        switch s.passageMode {
        case .reader:reading
        case .translation:if hasContent {translation} else {reading}
        case .both:
            reading
            if hasContent {
                Divider().opacity(0.45)
                translation
            }
        }
    }
    @ViewBuilder private var reading:some View {
            if let note=s.notes[block.id] {
                let typeset=FormulaText.needsTypesetting(note.claim)
                if typeset {
                    FormulaText(content:s.compact ? note.claim:note.text,size:s.textSize,inline:true)
                        .onTapGesture{locate(block)}
                } else {
                Button { locate(block) } label: {
                    Text(note.claim).font(.system(size:s.textSize,weight:.semibold)).lineSpacing(s.textSize*0.29)
                    .foregroundStyle(overTitle ? accent:current ? night:ink).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    .multilineTextAlignment(.leading)
                }.buttonStyle(TouchStyle(scale:0.992)).onHover{overTitle=$0}.respond(to:overTitle)
                    .help("点击结论，定位到左侧原文")
                }
                if !typeset && !s.compact && !note.detail.isEmpty {
                    FormulaText(content:note.detail,size:s.textSize-1,inline:true).foregroundStyle(ink.opacity(0.88))
                }
            } else if !s.inReadingScope(block.page,block.id) {
                Text("\(s.activeSpan.restriction)。你仍可追问这段。").font(.callout).foregroundStyle(muted)
            } else if s.isGenerating && (s.notes.isEmpty || s.edition?.pendingIds?.contains(block.id)==true) {
                HStack(spacing:9) {
                    ProgressView().controlSize(.small)
                    Text(s.notes.isEmpty ? "正在通读论文，对齐后会逐段显示":"这一段正在等待对齐").font(.system(size:14)).foregroundStyle(muted)
                }.padding(.vertical,6)
            } else if s.edition?.pendingIds != nil && s.edition?.pendingIds?.contains(block.id) != true {
                Text("这处原文未单独生成伴读，可点击正文段落或直接追问。").font(.callout).foregroundStyle(muted)
            } else {
                Text(s.readingPlan.optionalNote != nil ? "这段文末声明可选读":"这段还没有伴读内容").font(.system(size:16,weight:.medium)).foregroundStyle(ink)
                if let reason=s.edition?.pendingReasons?[block.id] {Text(reason).font(.callout).foregroundStyle(muted)}
                Text("可在右上角查看补读范围。").font(.callout).foregroundStyle(muted)
            }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:s.compact ? 5:9) {
            heading
            explanation
        }.frame(maxWidth:.infinity,alignment:.leading)
        .padding(.leading,41)
        .overlay(alignment:.leading){
            PassageMargin(number:s.number(of:block.id),current:current,hover:hover){locate(block)}
        }
        .padding(.vertical,s.compact ? 10:15).padding(.leading,11).padding(.trailing,17)
        .background {
            let shape=RoundedRectangle(cornerRadius:16,style:.continuous)
            shape.fill(card)
                .overlay(shape.fill(LinearGradient(colors:[selectedTint.opacity(0.84),selectedTint.opacity(0.24),.clear],
                                                   startPoint:.topLeading,endPoint:.bottomTrailing)))
                .overlay(shape.strokeBorder(accent.opacity(current ? 0.12:0.045)))
                .shadow(color:night.opacity(current ? 0.045:0),radius:5,y:2)
                .opacity(current ? 1:hover ? 0.56:0)
                .respond(to:current,with:Motion.slide).respond(to:hover)
        }.contentShape(Rectangle())
        .onHover{inside in
            hover=inside
            s.pdf.preview(block,inside:inside)
        }.onDisappear{s.pdf.preview(block,inside:false)}
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(current ? .isSelected:[])
        .contextMenu{
            Button("定位原文"){locate(block)}
            Button("追问这段"){s.ask(block)}
            if let note=s.notes[block.id] {Button("复制伴读"){copy(note.text);s.toast("已复制伴读")}}
            Button("复制原文 ID"){copy(block.id);s.toast("已复制原文 ID")}
        }
    }
}

private struct PassagePosition:View {
    @ObservedObject var s:Store
    let returnToSelection:()->Void
    @State private var hover=false
    var body:some View {
        let number=s.number(of:s.focusID)
        let fraction=CGFloat(number ?? 0)/CGFloat(max(1,s.totalUnits))
        HStack(spacing:10) {
            Button(action:returnToSelection){
                HStack(spacing:6) {
                    Image(systemName:hover ? "scope":"text.alignleft")
                        .foregroundStyle(accent).frame(width:16)
                    if let n=number {
                        Text("\(n)").foregroundStyle(accent).fontWeight(.semibold).countChanges(n)
                        Text("/  \(s.totalUnits) 段").foregroundStyle(muted).countChanges(s.totalUnits)
                    } else {
                        Text("已伴读 \(s.totalUnits) 段").foregroundStyle(muted).countChanges(s.totalUnits)
                    }
                    if let name=s.sectionTitles[s.focusID] {
                        Text("·").foregroundStyle(muted)
                        Text(name).foregroundStyle(hover ? accent:ink).lineLimit(1).layoutPriority(-1)
                    }
                }.frame(height:29).contentShape(Rectangle())
            }.buttonStyle(TouchStyle(scale:0.98)).onHover{hover=$0}.respond(to:hover)
                .disabled(s.focusID.isEmpty).help("回到选中段落").accessibilityHint("回到选中段落")
            Spacer(minLength:0)
            ButtonCluster {
                Tool(symbol:"chevron.up",hint:"上一段  ⌘["){s.move(-1)}
                    .disabled(s.visible.first?.id==s.focusID)
                Tool(symbol:"chevron.down",hint:"下一段  ⌘]"){s.move(1)}
                    .disabled(s.visible.last?.id==s.focusID)
            }
        }.font(.system(size:12.5,weight:.medium)).padding(.horizontal,17)
            .frame(height:43).background(card)
            .overlay(alignment:.top) {
                Rectangle().fill(ink.opacity(0.07)).frame(height:2)
                    .overlay(alignment:.leading) {
                        Capsule().fill(Brand.theme.button).scaleEffect(x:fraction,anchor:.leading)
                            .respond(to:fraction,with:.smooth(duration:0.26))
                    }.accessibilityHidden(true)
            }
    }
}

struct Passages:View {
    @State private var targets=ReadingTargets()
    @ObservedObject var s:Store
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        ScrollViewReader { scroll in
            GeometryReader { panel in
                ScrollView {
                    LazyVStack(spacing:s.compact ? 2:6){
                        ForEach(s.visible){ t in
                            NoteRow(s:s,block:t).padding(.top,5).id(t.id)
                                .onAppear{targets.nearby.insert(t.id)}
                                .onDisappear{targets.nearby.remove(t.id)}
                        }
                        Color.clear.frame(height:max(0,panel.size.height-110))
                    }.frame(maxWidth:760).frame(maxWidth:.infinity)
                        .padding(.horizontal,panel.size.width<470 ? 9:15).padding(.vertical,6)
                }.safeAreaInset(edge:.top,spacing:0) {
                    HStack(spacing:10) {
                        Picker("分段显示",selection:$s.passageMode) {
                            ForEach(PassageDisplayMode.allCases){Text($0.title).tag($0)}
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(maxWidth:340)
                        if s.untranslated>0 {
                            Button("补全译文"){s.translateMissing()}.buttonStyle(.bordered).controlSize(.small)
                                .disabled(s.isGenerating || !s.busy.isEmpty)
                                .help("只为尚无译文的 \(s.untranslated) 段生成忠实译文，不改动已有伴读")
                        }
                        Spacer(minLength:0)
                    }.padding(.horizontal,15).padding(.vertical,8).frame(maxWidth:.infinity)
                        .background(.regularMaterial).overlay(alignment:.bottom){Divider()}
                }.onChange(of:s.jumpCount,initial:true){old,new in
                    let key=s.focusID
                    guard !key.isEmpty else{return}
                    DispatchQueue.main.async{
                        if s.jumpCount==new && s.focusID==key {targets.reveal(key,in:scroll,animated:old != new && !reduced)}
                    }
                }
            }
            PassagePosition(s:s){targets.reveal(s.focusID,in:scroll,animated:!reduced)}
        }
    }
}
