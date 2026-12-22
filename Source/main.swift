import SwiftUI
import AppKit
import PDFKit

class App: NSObject,NSApplicationDelegate,NSWindowDelegate {
    var window:NSWindow!
    let state=Store()
    var pending=[String]()
    var about:NSWindow?
    private let themes=ThemeWindow()
    @MainActor private lazy var updates=UpdateCenter()
    @MainActor @objc func checkUpdates(){updates.show(state)}
    @objc func showAbout(){
        if about==nil {
            let page=NSHostingController(rootView:AboutBandu())
            let w=NSWindow(contentViewController:page)
            w.styleMask=[.titled,.closable];w.isReleasedWhenClosed=false
            w.title="关于伴读";w.titlebarAppearsTransparent=true
            w.setContentSize(page.view.fittingSize);w.center();about=w
        }
        about?.makeKeyAndOrderFront(nil)
    }
    @objc func tutorial(){state.startTour()}
    func applicationDidFinishLaunching(_ note:Notification) {
        NSApp.appearance=NSAppearance(named:.aqua)
        CompanionIcon.updateAppearance(Brand.theme)
        let bar=NSMenu()
        func menu(_ title:String)->NSMenu {
            let item=NSMenuItem();bar.addItem(item)
            let m=NSMenu(title:title);item.submenu=m;return m
        }
        func item(_ m:NSMenu,_ name:String,_ action:Selector,_ key:String,_ target:AnyObject?=nil){
            let b=m.addItem(withTitle:name,action:action,keyEquivalent:key);b.target=target
        }
        let app=menu("伴读")
        item(app,"关于伴读",#selector(showAbout),"",self)
        item(app,"检查更新…",#selector(checkUpdates),"",self)
        app.addItem(.separator())
        themes.addItem(to:app)
        item(app,"高级选项…",#selector(options),",",self)
        app.addItem(.separator())
        item(app,"隐藏伴读",#selector(NSApplication.hide(_:)),"h",NSApp)
        item(app,"退出伴读",#selector(NSApplication.terminate(_:)),"q",NSApp)
        let file=menu("文件")
        item(file,"论文库",#selector(library),"l",self)
        item(file,"导入 PDF、Word 或文件夹…",#selector(choose),"o",self)
        item(file,"同步主文件夹",#selector(scan),"r",self)
        item(file,"在访达中显示原文",#selector(reveal),"",self)
        file.addItem(.separator())
        item(file,"关闭窗口",#selector(NSWindow.performClose(_:)),"w")
        let edit=menu("编辑")
        item(edit,"撤销",Selector(("undo:")),"z")
        item(edit,"剪切",#selector(NSText.cut(_:)),"x")
        item(edit,"复制",#selector(NSText.copy(_:)),"c")
        item(edit,"粘贴",#selector(NSText.paste(_:)),"v")
        item(edit,"全选",#selector(NSText.selectAll(_:)),"a")
        let view=menu("阅读")
        item(view,"放大原文",#selector(plus),"=",self)
        item(view,"缩小原文",#selector(minus),"-",self)
        item(view,"适应栏宽",#selector(reset),"0",self)
        item(view,"滚动联动",#selector(toggleLink),"l",self)
        view.items.last?.keyEquivalentModifierMask=[.command,.option]
        item(view,"追问当前内容",#selector(askCurrent),"j",self)
        item(view,"追问历史",#selector(history),"J",self)
        view.items.last?.keyEquivalentModifierMask=[.command,.shift]
        item(view,"上一条",#selector(prev),"[",self)
        item(view,"下一条",#selector(next),"]",self)
        let win=menu("窗口");NSApp.windowsMenu=win
        item(win,"最小化",#selector(NSWindow.performMiniaturize(_:)),"m")
        item(win,"缩放",#selector(NSWindow.performZoom(_:)),"")
        let help=menu("帮助")
        item(help,"新手教程",#selector(tutorial),"",self)
        NSApp.mainMenu=bar
        let r=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1350,height:890)
        let rect=NSRect(x:0,y:0,width:min(1460,r.width-48),height:min(1040,r.height-64))
        window=NSWindow(contentRect:rect,styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title=Brand.title
        window.titlebarAppearsTransparent=true
        window.backgroundColor = .white
        window.delegate=self;window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:Reader(s:state))
        window.setContentSize(rect.size);window.center()
        window.setFrameAutosaveName("BanduReader")
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        DispatchQueue.main.async{
            self.state.start()
            UpdateCenter.acknowledge(self.state)
            if !self.pending.isEmpty {self.state.acceptDrop(self.pending.map{URL(fileURLWithPath:$0)});self.pending=[]}
        }
    }
    func application(_ application:NSApplication,open urls:[URL]){
        let paths=urls.filter{$0.isFileURL && ["pdf","doc","docx"].contains($0.pathExtension.lowercased())}.map{$0.path}
        if paths.isEmpty{return}
        if window==nil {pending+=paths}else{state.acceptDrop(urls)}
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
    func applicationWillTerminate(_ notification:Notification){FinderIcon.flush();state.terminateJobs()}
    func windowWillClose(_ notification:Notification){
        if (notification.object as? NSWindow)===window {state.terminateJobs();NSApp.terminate(nil)}
    }
    @objc func options(){state.showAdvanced()}
    @objc func history(){
        guard state.book != nil,!state.library else{return}
        state.closeInsight();state.historyOpen=true;window.makeKeyAndOrderFront(nil)
    }
    @objc func askCurrent(){state.askCurrent()}
    @objc func choose(){state.choose()}
    @objc func scan(){state.scan()}
    @objc func library(){state.library=true}
    @objc func reveal(){if let b=state.book{NSWorkspace.shared.activateFileViewerSelecting([b.url])}}
    @objc func toggleLink(){state.scrollLink.toggle()}
    @objc func validateMenuItem(_ item:NSMenuItem)->Bool {
        if item.action==#selector(toggleLink) {item.state=state.scrollLink ? .on:.off;return state.book != nil && !state.library}
        return true
    }
    @objc func plus(){state.magnify(0.15)}
    @objc func minus(){state.magnify(-0.15)}
    @objc func reset(){state.magnify(0)}
    @objc func prev(){state.move(-1)}
    @objc func next(){state.move(1)}
}
if Bundle.main.bundleIdentifier=="app.paperalong.reader.preview11" {
    let previewHome=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PaperAlong-Preview-1.1")
    setenv("BANDU_HOME",previewHome.path,0)
}
if CommandLine.arguments.dropFirst().first=="--commit-update" {ReleasePackage.install(CommandLine.arguments)}
if CommandLine.arguments.dropFirst().first=="--word-pdf" { WordConversion.run() }
if CommandLine.arguments.dropFirst().first=="--version" {
    let info=Bundle.main.infoDictionary ?? [:]
    print(Brand.title,info["CFBundleShortVersionString"] ?? "",info["CFBundleVersion"] ?? "")
    exit(0)
}
let app=NSApplication.shared
app.setActivationPolicy(.regular)
let delegate=App()
app.delegate=delegate
app.run()
