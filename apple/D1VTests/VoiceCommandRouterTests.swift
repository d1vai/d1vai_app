#if os(macOS)
import XCTest
@testable import D1V

final class VoiceCommandRouterTests: XCTestCase {
    private static let index = VoiceAppIndex(apps: [
        (VoiceApp(name: "WeChat", bundleId: "com.tencent.xinWeChat", path: "/Applications/WeChat.app"), ["WeChat", "微信"]),
        (VoiceApp(name: "Google Chrome", bundleId: "com.google.Chrome", path: "/Applications/Google Chrome.app"), ["Google Chrome", "Chrome"]),
        (VoiceApp(name: "Safari", bundleId: "com.apple.Safari", path: "/Applications/Safari.app"), ["Safari"]),
        (VoiceApp(name: "Calculator", bundleId: "com.apple.calculator", path: "/System/Applications/Calculator.app"), ["Calculator", "计算器"]),
        (VoiceApp(name: "System Settings", bundleId: "com.apple.systempreferences", path: "/System/Applications/System Settings.app"), ["System Settings", "系统设置"]),
        (VoiceApp(name: "Visual Studio Code", bundleId: "com.microsoft.VSCode", path: "/Applications/Visual Studio Code.app"), ["Visual Studio Code", "Code"]),
        (VoiceApp(name: "Notes", bundleId: "com.apple.Notes", path: "/System/Applications/Notes.app"), ["Notes", "备忘录"]),
        (VoiceApp(name: "Terminal", bundleId: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app"), ["Terminal", "终端"]),
        (VoiceApp(name: "Finder", bundleId: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app"), ["Finder", "访达"]),
        (VoiceApp(name: "网易云音乐", bundleId: "com.netease.163music", path: "/Applications/NeteaseMusic.app"), ["NeteaseMusic", "网易云音乐"]),
        (VoiceApp(name: "微信读书", bundleId: "com.tencent.weread", path: "/Applications/WeRead.app"), ["微信读书"]),
        (VoiceApp(name: "Music", bundleId: "com.apple.Music", path: "/System/Applications/Music.app"), ["Music", "音乐"]),
    ])

    private func context(agentRunning: Bool = false) -> VoiceContext {
        let index = Self.index
        return VoiceContext(frontBundleId: "com.google.Chrome", agentRunning: agentRunning) { index.find($0) }
    }

    private func steps(_ text: String, agentRunning: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> [VoiceStep]? {
        if case .local(let steps) = VoiceCommandRouter.route(text, context: context(agentRunning: agentRunning)) { return steps }
        return nil
    }

    private func key(_ text: String) -> String? {
        guard let steps = steps(text), steps.count == 1, case .key(let chord, _) = steps[0] else { return nil }
        return chord
    }

    private func app(_ text: String) -> String? {
        guard let steps = steps(text), steps.count == 1, case .openApp(let app) = steps[0] else { return nil }
        return app.bundleId
    }

    private func url(_ text: String) -> String? {
        guard let steps = steps(text), steps.count == 1, case .openURL(let url) = steps[0] else { return nil }
        return url.absoluteString
    }

    // MARK: Shortcuts

    func testWindowAndTabCommandsInChineseAndEnglish() {
        let cases: [(String, String)] = [
            ("关闭窗口", "cmd+w"), ("关闭这个窗口。", "cmd+w"), ("请关闭当前标签页", "cmd+w"), ("Close tab", "cmd+w"), ("close the window", "cmd+w"),
            ("新建标签页", "cmd+t"), ("打开新标签页", "cmd+t"), ("New tab.", "cmd+t"), ("open a new tab", "cmd+t"),
            ("新建窗口", "cmd+n"), ("new window", "cmd+n"),
            ("重新打开标签页", "cmd+shift+t"), ("恢复关闭的标签页", "cmd+shift+t"), ("reopen closed tab", "cmd+shift+t"),
            ("下一个标签页", "ctrl+tab"), ("下个标签", "ctrl+tab"), ("next tab", "ctrl+tab"),
            ("上一个标签页", "ctrl+shift+tab"), ("previous tab", "ctrl+shift+tab"),
            ("最小化", "cmd+m"), ("帮我最小化窗口", "cmd+m"), ("minimize", "cmd+m"),
            ("全屏", "ctrl+cmd+f"), ("退出全屏", "ctrl+cmd+f"), ("full screen", "ctrl+cmd+f"), ("Fullscreen", "ctrl+cmd+f"),
            ("隐藏窗口", "cmd+h"), ("hide", "cmd+h"),
            ("切换应用", "cmd+tab"), ("switch app", "cmd+tab"), ("切换窗口", "cmd+`"),
        ]
        for (text, chord) in cases { XCTAssertEqual(key(text), chord, text) }
    }

    func testBrowsingCommands() {
        let cases: [(String, String)] = [
            ("刷新", "cmd+r"), ("刷新一下", "cmd+r"), ("刷新页面", "cmd+r"), ("重新加载", "cmd+r"), ("Reload", "cmd+r"), ("refresh the page", "cmd+r"),
            ("后退", "cmd+["), ("返回", "cmd+["), ("返回上一页", "cmd+["), ("go back", "cmd+["),
            ("前进", "cmd+]"), ("go forward", "cmd+]"),
            ("地址栏", "cmd+l"), ("address bar", "cmd+l"),
            ("查找", "cmd+f"), ("find", "cmd+f"), ("find in page", "cmd+f"),
            ("放大", "cmd+="), ("放大一点", "cmd+="), ("zoom in", "cmd+="),
            ("缩小", "cmd+-"), ("缩小一点", "cmd+-"), ("zoom out", "cmd+-"),
            ("实际大小", "cmd+0"), ("reset zoom", "cmd+0"),
            ("无痕窗口", "cmd+shift+n"), ("添加书签", "cmd+d"),
        ]
        for (text, chord) in cases { XCTAssertEqual(key(text), chord, text) }
    }

    func testEditingCommands() {
        let cases: [(String, String)] = [
            ("全选", "cmd+a"), ("select all", "cmd+a"), ("复制", "cmd+c"), ("copy", "cmd+c"), ("粘贴", "cmd+v"), ("paste", "cmd+v"),
            ("剪切", "cmd+x"), ("撤销", "cmd+z"), ("撤回", "cmd+z"), ("undo", "cmd+z"), ("重做", "cmd+shift+z"), ("redo", "cmd+shift+z"),
            ("保存", "cmd+s"), ("保存一下", "cmd+s"), ("save", "cmd+s"), ("打印", "cmd+p"),
            ("回车", "return"), ("确认", "return"), ("发送", "return"), ("press enter", "return"), ("Enter.", "return"),
            ("退格", "delete"), ("delete", "delete"), ("取消", "escape"), ("escape", "escape"),
            ("空格", "space"), ("下一项", "tab"),
        ]
        for (text, chord) in cases { XCTAssertEqual(key(text), chord, text) }
    }

    func testSystemCommands() {
        let cases: [(String, String)] = [
            ("锁屏", "ctrl+cmd+q"), ("锁定屏幕", "ctrl+cmd+q"), ("lock screen", "ctrl+cmd+q"), ("lock the mac", "ctrl+cmd+q"),
            ("截图", "cmd+shift+3"), ("截个屏", "cmd+shift+3"), ("take a screenshot", "cmd+shift+3"),
            ("区域截图", "cmd+shift+4"), ("录屏", "cmd+shift+5"),
            ("调度中心", "ctrl+up"), ("mission control", "ctrl+up"), ("显示桌面", "fn+f11"), ("show desktop", "fn+f11"),
            ("聚焦搜索", "cmd+space"), ("spotlight", "cmd+space"), ("偏好设置", "cmd+,"),
        ]
        for (text, chord) in cases { XCTAssertEqual(key(text), chord, text) }
    }

    func testEveryChordInTheTableIsAValidKeyChord() throws {
        for (phrase, steps) in VoiceCommandRouter.phrases {
            for step in steps {
                if case .key(let chord, _) = step { XCTAssertNoThrow(try KeyChord(chord), "\(phrase): \(chord)") }
            }
        }
        XCTAssertGreaterThan(VoiceCommandRouter.phrases.count, 300)
    }

    func testPressingNamedKeys() {
        XCTAssertEqual(key("按 command s"), "cmd+s")
        XCTAssertEqual(key("press cmd shift p"), "cmd+shift+p")
        XCTAssertEqual(key("按下 control c"), "ctrl+c")
        XCTAssertEqual(key("press command+k"), "cmd+k")
        XCTAssertEqual(key("按回车"), "return")
        XCTAssertEqual(key("按空格键"), "space")
        XCTAssertEqual(key("按 f5"), "f5")
        XCTAssertEqual(key("hit escape"), "escape")
        XCTAssertEqual(key("按command回车"), "cmd+return")
    }

    // MARK: Scroll, volume, brightness, media

    func testScrolling() {
        XCTAssertEqual(steps("向下滚动"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("往下滚"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("往下翻"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("往下"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("向上滚动一点"), [.scroll(.up, amount: 3)])
        XCTAssertEqual(steps("scroll down"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("Scroll up."), [.scroll(.up, amount: 3)])
        XCTAssertEqual(steps("向下滚动三次"), [.scroll(.down, amount: 9)])
        XCTAssertEqual(steps("向下滚动5下"), [.scroll(.down, amount: 15)])
        XCTAssertEqual(steps("scroll down 4 times"), [.scroll(.down, amount: 12)])
        XCTAssertEqual(steps("scroll down three times"), [.scroll(.down, amount: 9)])
        XCTAssertEqual(steps("向下滚一屏"), [.scroll(.down, amount: 8)])
        XCTAssertEqual(steps("再往下滚多一点"), [.scroll(.down, amount: 8)])
        XCTAssertEqual(steps("向右滚动"), [.scroll(.right, amount: 3)])
        XCTAssertEqual(steps("scroll left"), [.scroll(.left, amount: 3)])
        XCTAssertEqual(key("下一页"), "pagedown")
        XCTAssertEqual(key("page up"), "pageup")
        XCTAssertEqual(key("滚到顶部"), "cmd+up")
        XCTAssertEqual(key("回到最上面"), "cmd+up")
        XCTAssertEqual(key("滚到底部"), "cmd+down")
        XCTAssertEqual(key("scroll to the bottom"), "cmd+down")
        // A request that only mentions scrolling is not the scroll command.
        XCTAssertNil(steps("向下滚动直到看到评论区"))
    }

    func testVolume() {
        XCTAssertEqual(steps("音量调大"), [.volume(.up)])
        XCTAssertEqual(steps("把音量调大一点"), [.volume(.up)])
        XCTAssertEqual(steps("声音大一点"), [.volume(.up)])
        XCTAssertEqual(steps("大声点"), [.volume(.up)])
        XCTAssertEqual(steps("volume up"), [.volume(.up)])
        XCTAssertEqual(steps("louder"), [.volume(.up)])
        XCTAssertEqual(steps("调低音量"), [.volume(.down)])
        XCTAssertEqual(steps("声音小一点"), [.volume(.down)])
        XCTAssertEqual(steps("turn the volume down"), [.volume(.down)])
        XCTAssertEqual(steps("静音"), [.volume(.mute)])
        XCTAssertEqual(steps("mute"), [.volume(.mute)])
        XCTAssertEqual(steps("取消静音"), [.volume(.unmute)])
        XCTAssertEqual(steps("音量调到50"), [.volume(.set(50))])
        XCTAssertEqual(steps("把音量调到五十"), [.volume(.set(50))])
        XCTAssertEqual(steps("音量设为百分之二十五"), [.volume(.set(25))])
        XCTAssertEqual(steps("set volume to 30"), [.volume(.set(30))])
        XCTAssertEqual(steps("volume 80%"), [.volume(.set(80))])
        XCTAssertEqual(steps("音量调到最大"), [.volume(.set(100))])
        XCTAssertEqual(steps("音量调到一百二十"), [.volume(.set(100))])
    }

    func testBrightnessAndMedia() {
        XCTAssertEqual(steps("亮度调高"), [.brightness(.up)])
        XCTAssertEqual(steps("屏幕亮一点"), [.brightness(.up)])
        XCTAssertEqual(steps("brightness up"), [.brightness(.up)])
        XCTAssertEqual(steps("亮度调低"), [.brightness(.down)])
        XCTAssertEqual(steps("把亮度调暗一点"), [.brightness(.down)])
        XCTAssertEqual(steps("dimmer"), [.brightness(.down)])
        XCTAssertEqual(steps("暂停"), [.media(.playPause)])
        XCTAssertEqual(steps("播放音乐"), [.media(.playPause)])
        XCTAssertEqual(steps("play"), [.media(.playPause)])
        XCTAssertEqual(steps("下一首"), [.media(.next)])
        XCTAssertEqual(steps("next song"), [.media(.next)])
        XCTAssertEqual(steps("上一首"), [.media(.previous)])
    }

    func testNumbers() {
        XCTAssertEqual(VoiceCommandRouter.number(in: "调到50"), 50)
        XCTAssertEqual(VoiceCommandRouter.number(in: "五十"), 50)
        XCTAssertEqual(VoiceCommandRouter.number(in: "二十五"), 25)
        XCTAssertEqual(VoiceCommandRouter.number(in: "十"), 10)
        XCTAssertEqual(VoiceCommandRouter.number(in: "十二"), 12)
        XCTAssertEqual(VoiceCommandRouter.number(in: "一百"), 100)
        XCTAssertEqual(VoiceCommandRouter.number(in: "两次"), 2)
        XCTAssertEqual(VoiceCommandRouter.number(in: "fifty percent"), 50)
        XCTAssertNil(VoiceCommandRouter.number(in: "调大"))
    }

    // MARK: Apps and sites

    func testOpeningApps() {
        XCTAssertEqual(app("打开微信"), "com.tencent.xinWeChat")
        XCTAssertEqual(app("打开微信。"), "com.tencent.xinWeChat")
        XCTAssertEqual(app("帮我打开一下微信"), "com.tencent.xinWeChat")
        XCTAssertEqual(app("请打开微信应用"), "com.tencent.xinWeChat")
        XCTAssertEqual(app("启动计算器"), "com.apple.calculator")
        XCTAssertEqual(app("open calculator"), "com.apple.calculator")
        XCTAssertEqual(app("Open Chrome"), "com.google.Chrome")
        XCTAssertEqual(app("open google chrome please"), "com.google.Chrome")
        XCTAssertEqual(app("打开谷歌浏览器"), "com.google.Chrome")
        XCTAssertEqual(app("切换到 Safari"), "com.apple.Safari")
        XCTAssertEqual(app("switch to safari"), "com.apple.Safari")
        XCTAssertEqual(app("打开设置"), "com.apple.systempreferences")
        XCTAssertEqual(app("open system settings"), "com.apple.systempreferences")
        XCTAssertEqual(app("launch vs code"), "com.microsoft.VSCode")
        XCTAssertEqual(app("打开 visual studio"), "com.microsoft.VSCode")
        XCTAssertEqual(app("打开终端"), "com.apple.Terminal")
        XCTAssertEqual(app("打开访达"), "com.apple.finder")
        XCTAssertEqual(app("打开网易云"), "com.netease.163music")
        XCTAssertEqual(app("open the notes app"), "com.apple.Notes")
        // The exact name beats the longer one that starts the same.
        XCTAssertEqual(app("打开微信读书"), "com.tencent.weread")
        // A homophone the recognizer picked.
        XCTAssertEqual(app("打开威信"), "com.tencent.xinWeChat")
        XCTAssertEqual(app("打开计算其"), "com.apple.calculator")
        // Not installed: the agent's.
        XCTAssertNil(steps("打开 Photoshop"))
    }

    func testQuittingApps() {
        XCTAssertEqual(steps("退出微信"), [.quitApp(VoiceApp(name: "WeChat", bundleId: "com.tencent.xinWeChat", path: "/Applications/WeChat.app"))])
        guard case .quitApp(let app)? = steps("quit chrome")?.first else { return XCTFail("quit chrome") }
        XCTAssertEqual(app.bundleId, "com.google.Chrome")
        guard case .quitApp? = steps("关闭计算器")?.first else { return XCTFail("关闭计算器") }
        XCTAssertEqual(key("退出"), "cmd+q")
    }

    func testOpeningSitesAndAddresses() {
        XCTAssertEqual(url("打开百度"), "https://www.baidu.com")
        XCTAssertEqual(url("打开 GitHub"), "https://github.com")
        XCTAssertEqual(url("open youtube"), "https://www.youtube.com")
        XCTAssertEqual(url("打开B站"), "https://www.bilibili.com")
        XCTAssertEqual(url("打开知乎网站"), "https://www.zhihu.com")
        XCTAssertEqual(url("打开 github.com"), "https://github.com")
        XCTAssertEqual(url("open d1v.ai"), "https://d1v.ai")
        XCTAssertEqual(url("打开 d1v 点 ai"), "https://d1v.ai")
        XCTAssertEqual(url("go to news.ycombinator.com"), "https://news.ycombinator.com")
        XCTAssertEqual(url("打开 https://example.com/path?q=1"), "https://example.com/path?q=1")
        XCTAssertNil(VoiceSites.address("readme.md"))
        XCTAssertNil(VoiceSites.address("-rf.com"))
        XCTAssertNil(VoiceSites.address("微信"))
    }

    func testSearching() {
        XCTAssertEqual(url("搜索天气预报"), "https://www.google.com/search?q=%E5%A4%A9%E6%B0%94%E9%A2%84%E6%8A%A5")
        XCTAssertEqual(url("search for swift concurrency"), "https://www.google.com/search?q=swift%20concurrency")
        XCTAssertEqual(url("百度一下北京天气"), "https://www.baidu.com/s?wd=%E5%8C%97%E4%BA%AC%E5%A4%A9%E6%B0%94")
        XCTAssertEqual(url("谷歌搜索 rust async"), "https://www.google.com/search?q=rust%20async")
        XCTAssertEqual(url("google swiftui list"), "https://www.google.com/search?q=swiftui%20list")
        XCTAssertEqual(url("在B站搜索猫"), "https://search.bilibili.com/all?keyword=%E7%8C%AB")
        XCTAssertEqual(url("在 youtube 上搜索 lofi"), "https://www.youtube.com/results?search_query=lofi")
        XCTAssertEqual(url("search github for swift argument parser"), "https://github.com/search?q=swift%20argument%20parser")
        XCTAssertEqual(url("search cats on youtube"), "https://www.youtube.com/results?search_query=cats")
        XCTAssertEqual(url("帮我查一下明天的汇率"), "https://www.google.com/search?q=%E6%98%8E%E5%A4%A9%E7%9A%84%E6%B1%87%E7%8E%87")
        // The query keeps its punctuation and is never split into commands.
        XCTAssertEqual(url("搜索 复制，然后粘贴"), "https://www.google.com/search?q=%E5%A4%8D%E5%88%B6%EF%BC%8C%E7%84%B6%E5%90%8E%E7%B2%98%E8%B4%B4")
        XCTAssertEqual(url("search a&b=c"), "https://www.google.com/search?q=a%26b%3Dc")
    }

    // MARK: Typing and clicking

    func testTypingKeepsTheWordsAsSaid() {
        XCTAssertEqual(steps("输入你好，世界"), [.type("你好，世界")])
        XCTAssertEqual(steps("输入 Hello World"), [.type("Hello World")])
        XCTAssertEqual(steps("type Hello, then goodbye"), [.type("Hello, then goodbye")])
        XCTAssertEqual(steps("打字：明天下午三点开会"), [.type("明天下午三点开会")])
        XCTAssertEqual(steps("请输入 abc@example.com"), [.type("abc@example.com")])
        XCTAssertNil(steps("输入"))
    }

    func testClickingByLabel() {
        XCTAssertEqual(steps("点击登录"), [.click("登录")])
        XCTAssertEqual(steps("点击登录按钮"), [.click("登录")])
        XCTAssertEqual(steps("点一下设置"), [.click("设置")])
        XCTAssertEqual(steps("click Sign In"), [.click("Sign In")])
        XCTAssertEqual(steps("click the Submit button"), [.click("Submit")])
        XCTAssertEqual(steps("选择文件"), [.click("文件")])
        XCTAssertEqual(steps("press Cancel"), [.click("Cancel")])
    }

    // MARK: The three gestures

    func testHoldDictatesAndTapThenHoldCommands() {
        var hold = VoiceHoldRecognizer()
        // A plain hold.
        XCTAssertEqual(hold.hotkey(down: true, at: 10), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 12), .end)
        // Tap, then hold within a second.
        XCTAssertEqual(hold.hotkey(down: true, at: 20), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 20.1), .tap)
        XCTAssertEqual(hold.hotkey(down: true, at: 20.8), .begin(.control))
        XCTAssertEqual(hold.hotkey(down: false, at: 23), .end)
        // The command hold used the tap up: the next hold dictates again.
        XCTAssertEqual(hold.hotkey(down: true, at: 23.5), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 25), .end)
        // A tap, then a hold too late.
        XCTAssertEqual(hold.hotkey(down: true, at: 30), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 30.1), .tap)
        XCTAssertEqual(hold.hotkey(down: true, at: 31.3), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 33), .end)
    }

    func testThreeQuickTapsToggleHandsFree() {
        var hold = VoiceHoldRecognizer()
        func tap(_ time: TimeInterval) -> VoiceHoldRecognizer.Output? {
            _ = hold.hotkey(down: true, at: time)
            return hold.hotkey(down: false, at: time + 0.08)
        }
        XCTAssertEqual(tap(1.0), .tap)
        XCTAssertEqual(tap(1.3), .tap)
        XCTAssertEqual(tap(1.6), .tripleTap)
        // The count starts over: three more turn it off.
        XCTAssertEqual(tap(5.0), .tap)
        XCTAssertEqual(tap(5.25), .tap)
        XCTAssertEqual(tap(5.5), .tripleTap)
        // Slow taps never add up.
        XCTAssertEqual(tap(10), .tap)
        XCTAssertEqual(tap(11), .tap)
        XCTAssertEqual(tap(12), .tap)
        // Two taps and a hold is a command, not a third tap.
        XCTAssertEqual(tap(20), .tap)
        XCTAssertEqual(tap(20.3), .tap)
        XCTAssertEqual(hold.hotkey(down: true, at: 20.6), .begin(.control))
        XCTAssertEqual(hold.hotkey(down: false, at: 22), .end)
        // Another key in between breaks the run.
        XCTAssertEqual(tap(30), .tap)
        XCTAssertNil(hold.otherKey())
        XCTAssertEqual(hold.hotkey(down: true, at: 30.3), .begin(.dictation))
    }

    func testNearlyACommandIsThatCommand() {
        // What recognizers made of commands spoken to this Mac.
        XCTAssertEqual(key("play down"), key("page down"))
        XCTAssertEqual(key("next time"), key("next tab"))
        XCTAssertEqual(key("new tap"), key("new tab"))
        XCTAssertEqual(key("向一个标签页"), key("下一个标签页"))
        XCTAssertEqual(key("胖大"), key("放大"))
        // Not close enough, or a single word: left alone.
        XCTAssertNil(VoiceCommandRouter.near("coffee"))
        XCTAssertNil(VoiceCommandRouter.near("please"))
        XCTAssertNil(VoiceCommandRouter.near("new app"))
        XCTAssertNil(VoiceCommandRouter.near("summarize this page"))
        XCTAssertNil(VoiceCommandRouter.near("帮我整理表格"))
        XCTAssertNil(VoiceCommandRouter.near("next time remind me"))
        // Nothing that sends, deletes or quits is reached by a near miss.
        XCTAssertNil(VoiceCommandRouter.near("发宋"))
        XCTAssertNil(VoiceCommandRouter.near("clothes tab"))
    }

    func testSpokenAnswersAndStopWords() {
        XCTAssertEqual(VoiceCommandRouter.answer("确认"), true)
        XCTAssertEqual(VoiceCommandRouter.answer("Yes."), true)
        XCTAssertEqual(VoiceCommandRouter.answer("取消"), false)
        XCTAssertEqual(VoiceCommandRouter.answer("no"), false)
        XCTAssertNil(VoiceCommandRouter.answer("打开微信"))
        XCTAssertTrue(VoiceCommandRouter.isStopListening("停止语音控制"))
        XCTAssertTrue(VoiceCommandRouter.isStopListening("Stop listening"))
        XCTAssertFalse(VoiceCommandRouter.isStopListening("stop"))
    }

    func testOneStrayWordIsNotATaskForTheAgent() {
        XCTAssertFalse(VoiceCommandRouter.isRequest("Coffee"))
        XCTAssertFalse(VoiceCommandRouter.isRequest("咖啡"))
        XCTAssertFalse(VoiceCommandRouter.isRequest(" 嗯 "))
        XCTAssertTrue(VoiceCommandRouter.isRequest("summarize this page"))
        XCTAssertTrue(VoiceCommandRouter.isRequest("帮我整理表格"))
        XCTAssertTrue(VoiceCommandRouter.isRequest("把这封 email 翻译成中文"))
    }

    func testTraditionalChineseAndTaiwanWords() {
        XCTAssertEqual(app("打開微信"), "com.tencent.xinWeChat")
        XCTAssertEqual(key("關閉視窗"), "cmd+w")
        XCTAssertEqual(key("新增分頁"), nil)
        XCTAssertEqual(key("新建分頁"), "cmd+t")
        XCTAssertEqual(key("重新整理"), "cmd+r")
        XCTAssertEqual(key("儲存"), "cmd+s")
        XCTAssertEqual(steps("向下捲動"), [.scroll(.down, amount: 3)])
        XCTAssertEqual(steps("音量調到五十"), [.volume(.set(50))])
        XCTAssertEqual(steps("靜音"), [.volume(.mute)])
        XCTAssertEqual(steps("點擊登入"), [.click("登入")])
    }

    // MARK: Chains, the agent, stop

    func testChainsRunWhenEveryPartIsACommand() {
        XCTAssertEqual(steps("全选然后复制"), [.key("cmd+a", name: "Select All"), .key("cmd+c", name: "Copy")])
        XCTAssertEqual(steps("select all and then copy"), [.key("cmd+a", name: "Select All"), .key("cmd+c", name: "Copy")])
        XCTAssertEqual(steps("新建标签页，打开 github.com")?.count, 2)
        XCTAssertEqual(steps("打开微信然后全屏")?.count, 2)
        XCTAssertEqual(steps("复制，新建标签页，粘贴，回车")?.count, 4)
        XCTAssertEqual(steps("打开计算器再最小化")?.count, 2)
    }

    func testEverythingElseGoesToTheAgent() {
        let requests = [
            "把这个表格里的数据整理成图表",
            "打开微信然后给张三发消息说我晚点到",
            "帮我看看这个报错是什么原因",
            "summarize this page for me",
            "find the cheapest flight to Tokyo next week and book it",
            "把刚才下载的文件移到桌面的项目文件夹里",
            "打开一个我没装的应用",
            "what's on my screen",
            "关闭所有没用的标签页",
            "回复这封邮件说我同意",
        ]
        for request in requests {
            guard case .agent(let prompt) = VoiceCommandRouter.route(request, context: context()) else { return XCTFail(request) }
            XCTAssertEqual(prompt, VoiceCommandRouter.clean(request))
        }
    }

    func testEmptyAndNoise() {
        XCTAssertEqual(VoiceCommandRouter.route("", context: context()), .empty)
        XCTAssertEqual(VoiceCommandRouter.route("  。 ", context: context()), .empty)
    }

    func testStopOnlyMeansTheAgentWhileItRuns() {
        XCTAssertEqual(steps("停止", agentRunning: true), [.stopAgent])
        XCTAssertEqual(steps("stop", agentRunning: true), [.stopAgent])
        XCTAssertNil(steps("停止"))
        // "取消" stays Escape either way.
        XCTAssertEqual(key("取消"), "escape")
    }

    // MARK: Safety

    func testDestructiveStepsAskFirst() {
        XCTAssertNotNil(VoiceSafety.confirmation(for: .click("删除")))
        XCTAssertNotNil(VoiceSafety.confirmation(for: .click("Send")))
        XCTAssertNotNil(VoiceSafety.confirmation(for: .click("立即支付")))
        XCTAssertNotNil(VoiceSafety.confirmation(for: .click("Empty Trash")))
        XCTAssertNotNil(VoiceSafety.confirmation(for: .quitApp(VoiceApp(name: "WeChat", bundleId: nil, path: "/x"))))
        XCTAssertNotNil(VoiceSafety.confirmation(for: .key("cmd+q", name: "Quit")))
        XCTAssertNil(VoiceSafety.confirmation(for: .click("登录")))
        XCTAssertNil(VoiceSafety.confirmation(for: .key("cmd+w", name: "Close")))
        XCTAssertNil(VoiceSafety.confirmation(for: .openURL(URL(string: "https://example.com")!)))
    }

    // MARK: The hold

    func testAHoldTalksAndATapDoesNot() {
        var hold = VoiceHoldRecognizer()
        XCTAssertEqual(hold.hotkey(down: true, at: 0), .begin(.dictation))
        XCTAssertNil(hold.hotkey(down: true, at: 0.01))
        XCTAssertEqual(hold.hotkey(down: false, at: 1.2), .end)
        XCTAssertEqual(hold.hotkey(down: true, at: 2), .begin(.dictation))
        XCTAssertEqual(hold.hotkey(down: false, at: 2.1), .tap)
        XCTAssertNil(hold.hotkey(down: false, at: 2.2))
    }

    func testAnotherKeyMakesItAShortcut() {
        var hold = VoiceHoldRecognizer()
        XCTAssertNil(hold.otherKey())
        XCTAssertEqual(hold.hotkey(down: true, at: 0), .begin(.dictation))
        XCTAssertEqual(hold.otherKey(), .cancel)
        XCTAssertNil(hold.otherKey())
        XCTAssertNil(hold.hotkey(down: false, at: 3))
        XCTAssertEqual(hold.hotkey(down: true, at: 4), .begin(.dictation))
    }

    func testAStuckKeyEnds() {
        var hold = VoiceHoldRecognizer()
        hold.maximumHold = 10
        XCTAssertEqual(hold.hotkey(down: true, at: 0), .begin(.dictation))
        XCTAssertNil(hold.tick(at: 5))
        XCTAssertEqual(hold.tick(at: 10.5), .end)
        XCTAssertNil(hold.hotkey(down: false, at: 11))
    }

    func testDoubleEscape() {
        var escape = VoiceDoubleEscape()
        XCTAssertFalse(escape.escape(at: 0))
        XCTAssertTrue(escape.escape(at: 0.3))
        XCTAssertFalse(escape.escape(at: 0.4))
        XCTAssertFalse(escape.escape(at: 2))
    }

    // MARK: Speed

    /// Routing must stay far below what a person notices: well under a millisecond a sentence.
    func testRoutingIsFast() {
        let sentences = ["打开微信", "向下滚动三次", "把音量调到五十", "新建标签页，打开 github.com", "搜索天气预报", "点击登录按钮", "打开威信",
                         "close tab", "scroll down 4 times", "open visual studio", "search github for swift argument parser",
                         "把这个表格里的数据整理成图表然后发给我的老板并且抄送给财务", "find the cheapest flight to Tokyo next week and book it"]
        let context = context()
        _ = VoiceCommandRouter.phrases.count
        let rounds = 200
        let start = ContinuousClock.now
        for _ in 0..<rounds {
            for sentence in sentences { _ = VoiceCommandRouter.route(sentence, context: context) }
        }
        let elapsed = ContinuousClock.now - start
        let perSentence = Double(elapsed.components.attoseconds) / 1e12 / Double(rounds * sentences.count) + Double(elapsed.components.seconds) * 1e6 / Double(rounds * sentences.count)
        print("voice routing: \(String(format: "%.1f", perSentence)) µs per sentence")
        XCTAssertLessThan(perSentence, 1_000, "routing takes \(perSentence) µs per sentence")
    }

    func testScanningTheAppFoldersIsFastAndFindsSystemApps() {
        let start = ContinuousClock.now
        let index = VoiceAppIndex.scan()
        let elapsed = ContinuousClock.now - start
        print("voice app index: \(index.count) apps in \(elapsed)")
        XCTAssertGreaterThan(index.count, 20)
        XCTAssertLessThan(elapsed, .seconds(3))
        XCTAssertEqual(index.find("Safari")?.bundleId, "com.apple.Safari")
        XCTAssertEqual(index.find("计算器")?.bundleId, "com.apple.calculator")
        XCTAssertEqual(index.find("系统设置")?.bundleId, "com.apple.systempreferences")
        XCTAssertEqual(index.find("访达")?.bundleId, "com.apple.finder")
        // The best of three: one run also measures the tests running beside it.
        let lookups = (0..<3).map { _ in
            ContinuousClock().measure { for _ in 0..<1_000 { _ = index.find("一个不存在的应用名字") } }
        }
        XCTAssertLessThan(lookups.min()!, .seconds(1))
    }

    func testCommonMishearingsOfOneWordCommandsStillRun() {
        let context = context()
        for (heard, chord) in [("Coffee", "cmd+c"), ("Cocky", "cmd+c"), ("附近", "cmd+c"), ("向爷爷", "pagedown"), ("夏邑", "pagedown")] {
            guard case .local(let steps) = VoiceCommandRouter.route(heard, context: context), case .key(let keys, _)? = steps.first else {
                XCTFail("“\(heard)” is not a command")
                continue
            }
            XCTAssertEqual(keys, chord, heard)
        }
        // Inside a sentence the word means itself.
        if case .local = VoiceCommandRouter.route("order a coffee for me", context: context) { XCTFail("a sentence about coffee ran a command") }
    }

    func testHomophonesOfAChineseCommandRun() {
        guard case .local(let said) = VoiceCommandRouter.route("上一个标签页", context: context()),
              case .local(let heard) = VoiceCommandRouter.route("上一个标签也", context: context()) else {
            return XCTFail("the homophone is not a command")
        }
        XCTAssertEqual(said, heard)
    }

    /// Text to command, in bulk: every sentence a user might say for a command, and what
    /// recognizers have written instead, must reach the same command. No audio, no keys.
    func testManyWaysToSayTheSameCommand() {
        let groups: [[String]] = [
            ["copy", "Copy.", "copy that", "复制", "拷贝", "Coffee", "附近"],
            ["paste", "Paste", "粘贴"],
            ["new tab", "New tab.", "新建标签页", "open a new tab"],
            ["close tab", "关闭标签页", "close this tab"],
            ["next tab", "Next time", "下一个标签页"],
            ["previous tab", "上一个标签页", "上一个标签也"],
            ["page down", "Play down", "下一页", "向爷爷"],
            ["scroll up", "向上滚动", "往上滚"],
            ["scroll down", "向下滚动", "往下滚"],
            ["zoom in", "放大", "胖大"],
            ["zoom out", "缩小"],
            ["undo", "撤销"],
            ["select all", "全选"],
            ["save", "保存"],
            ["refresh", "刷新", "reload"],
            ["volume down", "音量调低", "turn the volume down"],
            ["volume up", "音量调高"],
            ["mute", "静音"],
            ["go back", "返回"],
            ["brightness up", "调亮屏幕", "屏幕亮一点", "漂亮屏幕"],
            ["page up", "上一页", "上衣"],
            ["brightness down", "调暗屏幕"],
            ["bold", "加粗"],
        ]
        var checked = 0
        for group in groups {
            guard case .local(let meant) = VoiceCommandRouter.route(group[0], context: context()) else {
                XCTFail("“\(group[0])” is not a command")
                continue
            }
            for sentence in group.dropFirst() {
                guard case .local(let steps) = VoiceCommandRouter.route(sentence, context: context()) else {
                    XCTFail("“\(sentence)” is not a command (meant “\(group[0])”)")
                    continue
                }
                XCTAssertEqual(steps, meant, "“\(sentence)” should be “\(group[0])”")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 30)
        // And what is not a command goes to an agent, never to a near command.
        for sentence in ["summarize this page for me", "帮我总结一下这个页面", "what is on my calendar tomorrow", "order a coffee for me",
                         "write an email to my boss about the delay"] {
            guard case .agent = VoiceCommandRouter.route(sentence, context: context()) else {
                XCTFail("“\(sentence)” ran a command")
                continue
            }
        }
    }

    func testSpokenDigitsAreAlsoLookedForAsDigits() {
        XCTAssertEqual(VoiceCommandRouter.clickNames(for: "seven"), ["seven", "7"])
        XCTAssertEqual(VoiceCommandRouter.clickNames(for: "aid"), ["aid", "8"])
        XCTAssertEqual(VoiceCommandRouter.clickNames(for: "七"), ["七", "7"])
        XCTAssertEqual(VoiceCommandRouter.clickNames(for: "Sign In"), ["Sign In"])
        XCTAssertEqual(VoiceCommandRouter.clickNames(for: "7"), ["7"])
    }
}
#endif
