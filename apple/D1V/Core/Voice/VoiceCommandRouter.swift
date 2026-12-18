#if os(macOS)
import Foundation

/// One thing voice control does on the Mac without asking a model.
public enum VoiceStep: Equatable, Sendable {
    public enum Direction: String, Sendable { case up, down, left, right }
    public enum Volume: Equatable, Sendable { case up, down, mute, unmute, set(Int) }
    public enum Media: String, Sendable { case playPause, next, previous }
    public enum Brightness: String, Sendable { case up, down }

    /// Opens or brings forward an app (bundle id when known, else its path).
    case openApp(VoiceApp)
    case quitApp(VoiceApp)
    case openURL(URL)
    /// A key chord in `KeyChord` syntax ("cmd+shift+t") with the name shown in the HUD.
    case key(String, name: String)
    /// `amount` is in notches of about three lines.
    case scroll(Direction, amount: Int)
    case type(String)
    /// Presses the control with this label in the front window (or its menu bar).
    case click(String)
    case volume(Volume)
    case media(Media)
    case brightness(Brightness)
    /// Stops the agent a previous voice command started.
    case stopAgent
}

/// An app voice control can open: what the index knows about it.
public struct VoiceApp: Equatable, Sendable {
    public var name: String
    public var bundleId: String?
    public var path: String

    public init(name: String, bundleId: String?, path: String) {
        self.name = name
        self.bundleId = bundleId
        self.path = path
    }
}

/// What a spoken sentence turns into.
public enum VoiceIntent: Equatable, Sendable {
    /// Recognized exactly: run these now, no model.
    case local([VoiceStep])
    /// Not a known command: hand the sentence to the agent.
    case agent(String)
    /// Nothing was said.
    case empty
}

/// What the router may look at besides the words.
public struct VoiceContext: Sendable {
    /// Bundle id of the app in front, for commands that differ between apps.
    public var frontBundleId: String?
    /// Finds an installed app by its spoken name.
    public var app: @Sendable (String) -> VoiceApp?
    /// Whether a voice agent is running (so "stop" means something).
    public var agentRunning: Bool

    public init(frontBundleId: String? = nil, agentRunning: Bool = false, app: @escaping @Sendable (String) -> VoiceApp? = { _ in nil }) {
        self.frontBundleId = frontBundleId
        self.agentRunning = agentRunning
        self.app = app
    }
}

/// Turns a transcript into steps when it is a command it knows exactly, in Chinese or English,
/// and leaves everything else to the agent. Pure and fast (microseconds): no model, no I/O.
///
/// Order: the whole sentence as one command; else its parts ("打开微信然后全屏") when every
/// part is a command; else the agent. Commands with free text (type, search) take the rest of
/// the sentence, so their text is never split.
public enum VoiceCommandRouter {
    /// Longer sentences are requests, not commands (free-text commands excepted).
    static let maxCommandLength = 60

    public static func route(_ transcript: String, context: VoiceContext = VoiceContext()) -> VoiceIntent {
        let text = clean(transcript)
        guard !text.isEmpty else { return .empty }
        if let steps = freeText(text) { return .local(steps) }
        let parts = split(text)
        if parts.count > 1 {
            var all: [VoiceStep] = []
            for part in parts {
                guard let steps = single(part, context: context) else {
                    all = []
                    break
                }
                all += steps
            }
            if !all.isEmpty { return .local(all) }
        }
        if let steps = single(text, context: context) { return .local(steps) }
        // Traditional characters and Taiwan's words for the same things, once more as Simplified.
        let simplified = Self.simplified(text)
        if simplified != text, case .local(let steps) = route(simplified, context: context) { return .local(steps) }
        // Nearly a command: one word or syllable off, as recognizers mishear short phrases.
        if let steps = near(simplified) { return .local(steps) }
        return .agent(text)
    }

    // MARK: Nearly a command

    private struct NearEntry {
        let chinese: Bool
        let units: [String]
        let steps: [VoiceStep]
    }

    private static func isChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
    }

    /// Words for English, the sound of each character for Chinese.
    private static func units(_ text: String, chinese: Bool) -> [String] {
        if chinese { return text.filter { !$0.isWhitespace }.map { VoiceAppIndex.sound(String($0)) } }
        return text.split(separator: " ").map(String.init)
    }

    /// The commands a near match may land on: nothing that sends, deletes, closes or quits.
    private static let nearEntries: [NearEntry] = built.names.compactMap { name, steps in
        for step in steps {
            if VoiceSafety.confirmation(for: step) != nil { return nil }
            if case .key(let keys, _) = step, keys.contains("return") || keys.contains("delete") || keys == "cmd+q" || keys == "cmd+w" { return nil }
        }
        let chinese = isChinese(name)
        let parts = units(core(name), chinese: chinese)
        return parts.count >= 2 ? NearEntry(chinese: chinese, units: parts, steps: steps) : nil
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[y.count]
    }

    /// The command `text` is one word (English) or one syllable (Chinese) away from, when
    /// exactly one command is that close: "play down" is "page down", "胖大" is "放大".
    /// Single words are left alone; too many words sound alike.
    static func near(_ text: String) -> [VoiceStep]? {
        let said = core(text)
        guard said.count <= 24 else { return nil }
        let chinese = isChinese(said)
        let parts = units(said, chinese: chinese)
        guard parts.count >= 2 else { return nil }
        var best: (score: Int, steps: [VoiceStep])?
        var tied = false
        for entry in nearEntries where entry.chinese == chinese && entry.units.count == parts.count {
            let differing = zip(parts, entry.units).filter { $0 != $1 }
            // The same sounds written with other characters ("标签也" for "标签页"): nothing is nearer.
            if chinese, differing.isEmpty {
                if best == nil || best!.score > -2 {
                    best = (-2, entry.steps)
                    tied = false
                } else if entry.steps != best!.steps {
                    tied = true
                }
                continue
            }
            guard differing.count == 1, let (heard, meant) = differing.first else { continue }
            let off = distance(heard, meant)
            let sameStart = heard.first == meant.first
            let allowed: Bool
            if chinese {
                allowed = parts.count >= 3 ? (off <= 2 || sameStart) : off <= 1
            } else {
                allowed = min(heard.count, meant.count) >= 3 && (off <= 2 || (off <= 3 && sameStart))
            }
            guard allowed else { continue }
            // The same first sound counts for half a letter: "向" is nearer "下" than "上".
            let score = off * 2 - (sameStart ? 1 : 0)
            if best == nil || score < best!.score {
                best = (score, entry.steps)
                tied = false
            } else if score == best!.score, entry.steps != best!.steps {
                tied = true
            }
        }
        return tied ? nil : best?.steps
    }

    // MARK: Answers

    /// A spoken yes or no to "… ? confirm", or nil when it is neither.
    public static func answer(_ text: String) -> Bool? {
        let phrase = key(text)
        if ["确认", "确定", "是", "是的", "好", "好的", "对", "可以", "执行", "yes", "confirm", "ok", "okay", "doit", "sure", "goahead"].contains(phrase) { return true }
        if ["取消", "不", "不要", "不用", "算了", "别", "no", "cancel", "nevermind", "dont", "don’t", "stop"].contains(phrase) { return false }
        return nil
    }

    /// Words that turn hands-free voice control off.
    public static func isStopListening(_ text: String) -> Bool {
        ["停止语音控制", "关闭语音控制", "退出语音控制", "结束语音控制", "停止聆听", "别听了", "不用听了", "stoplistening", "stopvoicecontrol",
         "turnoffvoicecontrol", "voicecontroloff", "exitvoicecontrol"].contains(key(text))
    }

    /// Whether a sentence that is not a command says enough to hand to an agent. One stray
    /// word ("Coffee", "嗯") is a misheard command or a noise, not a task.
    public static func isRequest(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ideographs = trimmed.unicodeScalars.filter { $0.value >= 0x3040 && $0.value <= 0x9FFF }.count
        if ideographs > 0 { return ideographs >= 4 }
        return trimmed.split(whereSeparator: { $0 == " " }).count >= 2
    }

    private static let regionalWords = [("视窗", "窗口"), ("分页", "标签页"), ("萤幕", "屏幕"), ("卷动", "滚动"), ("捲动", "滚动"), ("储存", "保存"),
                                        ("搜寻", "搜索"), ("档案", "文件"), ("重新整理", "刷新"), ("复原", "撤销"), ("荧幕", "屏幕"), ("撷取画面", "截图"),
                                        ("截取画面", "截图"), ("应用程式", "应用"), ("程式", "程序"), ("网路", "网络"), ("列印", "打印"), ("剪下", "剪切"),
                                        ("上一页", "上一页"), ("音量", "音量")]

    /// Simplified Chinese with mainland words, for matching only.
    static func simplified(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) else { return text }
        var value = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        for (regional, mainland) in regionalWords { value = value.replacingOccurrences(of: regional, with: mainland) }
        return value
    }

    // MARK: Cleaning

    private static let trailing = CharacterSet(charactersIn: "。．.！!？?，,、；; ~～…").union(.whitespacesAndNewlines)

    /// Trims, and drops closing punctuation the recognizer adds.
    static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: trailing)
    }

    private static let politePrefixes = ["请你", "请帮我", "请", "麻烦你", "麻烦", "帮我把", "帮我", "帮忙", "给我", "我想要", "我想", "我要", "你",
                                         "please ", "can you ", "could you ", "would you ", "hey ", "ok ", "okay "]
    private static let politeSuffixes = ["一下子", "一下", "好吗", "可以吗", "行吗", "谢谢", "吧", "啊", "呀", "呢", "哦",
                                         " please", " for me", " now", " thanks", " thank you"]

    /// Without polite words around the command; the user's casing is kept.
    static func strip(_ text: String) -> String {
        var value = text.trimmingCharacters(in: trailing)
        var changed = true
        while changed {
            changed = false
            let lowered = value.lowercased()
            for prefix in politePrefixes where lowered.hasPrefix(prefix) && value.count > prefix.count {
                value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                changed = true
                break
            }
            if changed { continue }
            for suffix in politeSuffixes where lowered.hasSuffix(suffix) && value.count > suffix.count {
                value = String(value.dropLast(suffix.count)).trimmingCharacters(in: trailing)
                changed = true
                break
            }
        }
        return value
    }

    /// Lowercased, without polite words around the command.
    static func core(_ text: String) -> String { strip(text).lowercased() }

    /// The key of the phrase table: no spaces, punctuation or filler ("把", "一点").
    static func key(_ text: String) -> String {
        var value = core(text)
        for filler in ["一点点", "一点儿", "一点", "一些", "点儿", "当前的", "当前", "这个", "这一个", "a little ", "a bit ", "the ", "this ", "current "] {
            value = value.replacingOccurrences(of: filler, with: "")
        }
        if value.hasPrefix("把") { value.removeFirst() }
        if value.hasSuffix("页面") && value.count > 2 { value.removeLast(2) }
        return String(value.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) && !CharacterSet.punctuationCharacters.contains($0) })
    }

    // MARK: Splitting

    private static let connectors = ["然后再", "然后", "接着再", "接着", "之后再", "之后", "并且", "再", " and then ", ", then ", " then ", " and ", "，", ",", "；", ";", "。"]

    /// The parts of a sentence that chains commands.
    static func split(_ text: String) -> [String] {
        var parts = [text]
        for connector in connectors {
            parts = parts.flatMap { part -> [String] in
                // Case-insensitive for the English connectors.
                var pieces: [String] = []
                var rest = Substring(part)
                while let range = rest.range(of: connector, options: .caseInsensitive) {
                    pieces.append(String(rest[..<range.lowerBound]))
                    rest = rest[range.upperBound...]
                }
                pieces.append(String(rest))
                return pieces
            }
        }
        return parts.map { clean($0) }.filter { !$0.isEmpty }
    }

    // MARK: One command

    static func single(_ text: String, context: VoiceContext) -> [VoiceStep]? {
        let phrase = key(text)
        guard !phrase.isEmpty else { return nil }
        if let steps = freeText(text) { return steps }
        guard text.count <= maxCommandLength else { return nil }
        if ["停止", "停下", "停下来", "停止执行", "别动了", "停", "stop", "stopit", "cancel", "取消任务"].contains(phrase), context.agentRunning {
            return [.stopAgent]
        }
        if let steps = phrases[phrase] { return steps }
        if let step = scroll(phrase) ?? volume(phrase) ?? brightness(phrase) { return [step] }
        if let steps = open(text, context: context) ?? quit(text, context: context) { return steps }
        if let step = press(text) ?? click(text) { return [step] }
        return nil
    }

    // MARK: Phrase table

    private static func chord(_ keys: String, _ name: String) -> [VoiceStep] { [.key(keys, name: name)] }

    /// Exact commands. Keys are `key(_:)` forms, built once.
    static let phrases: [String: [VoiceStep]] = built.table

    private static let built: (table: [String: [VoiceStep]], names: [(String, [VoiceStep])]) = {
        var table: [String: [VoiceStep]] = [:]
        var all: [(String, [VoiceStep])] = []
        func add(_ steps: [VoiceStep], _ names: String...) {
            for name in names {
                table[key(name)] = steps
                all.append((name, steps))
            }
        }
        // Windows and tabs.
        add(chord("cmd+w", "Close"), "关闭窗口", "关掉窗口", "关窗口", "关闭标签页", "关闭标签", "关掉标签页", "关掉标签", "关闭网页", "关掉这个",
            "close window", "close tab", "close it", "close")
        add(chord("cmd+t", "New Tab"), "新建标签页", "新建标签", "新标签页", "打开新标签页", "打开新标签", "开个新标签页", "new tab", "open new tab", "open a new tab")
        add(chord("cmd+n", "New Window"), "新建窗口", "新窗口", "打开新窗口", "新建", "new window", "open new window", "open a new window")
        add(chord("cmd+shift+t", "Reopen Tab"), "重新打开标签页", "恢复标签页", "恢复关闭的标签页", "重新打开关闭的标签页", "恢复刚才关闭的标签页",
            "reopen tab", "reopen closed tab", "restore tab")
        add(chord("ctrl+tab", "Next Tab"), "下一个标签页", "下个标签页", "下一个标签", "下个标签", "切换到下一个标签页", "切到下一个标签页", "next tab")
        add(chord("ctrl+shift+tab", "Previous Tab"), "上一个标签页", "上个标签页", "上一个标签", "上个标签", "切换到上一个标签页", "切到上一个标签页",
            "previous tab", "prev tab", "last tab")
        add(chord("cmd+m", "Minimize"), "最小化", "最小化窗口", "窗口最小化", "收起窗口", "minimize", "minimize window", "minimise")
        add(chord("ctrl+cmd+f", "Full Screen"), "全屏", "进入全屏", "退出全屏", "切换全屏", "全屏显示", "窗口全屏", "取消全屏",
            "full screen", "fullscreen", "toggle full screen", "enter full screen", "exit full screen")
        add(chord("cmd+h", "Hide"), "隐藏", "隐藏窗口", "隐藏应用", "隐藏app", "hide", "hide window", "hide app")
        add(chord("cmd+q", "Quit"), "退出", "退出应用", "退出程序", "退出app", "关闭应用", "关掉应用", "quit", "quit app", "quit application", "exit")
        add(chord("cmd+tab", "Switch App"), "切换应用", "切换程序", "上一个应用", "切回去", "切换回去", "switch app", "switch application", "previous app", "last app")
        add(chord("cmd+`", "Next Window"), "切换窗口", "下一个窗口", "下个窗口", "next window", "switch window")
        // Browsing.
        add(chord("cmd+r", "Reload"), "刷新", "刷新一下", "重新加载", "重新载入", "重载", "reload", "refresh", "reload page", "refresh page")
        add(chord("cmd+[", "Back"), "后退", "返回", "返回上一页", "回到上一页", "回上一页", "退回去", "上一页面", "back", "go back")
        add(chord("cmd+]", "Forward"), "前进", "前进一页", "下一页面", "forward", "go forward")
        add(chord("cmd+l", "Address Bar"), "地址栏", "聚焦地址栏", "选中地址栏", "网址栏", "address bar", "focus address bar", "url bar", "location bar")
        add(chord("cmd+f", "Find"), "查找", "页内查找", "搜索页面", "查找文字", "在页面中查找", "find", "find in page", "find on page")
        add(chord("cmd+=", "Zoom In"), "放大", "放大字体", "放大显示", "字体放大", "zoom in", "bigger", "make it bigger")
        add(chord("cmd+-", "Zoom Out"), "缩小", "缩小字体", "缩小显示", "字体缩小", "zoom out", "smaller", "make it smaller")
        add(chord("cmd+0", "Actual Size"), "实际大小", "恢复缩放", "原始大小", "重置缩放", "恢复大小", "actual size", "reset zoom")
        add(chord("cmd+d", "Bookmark"), "收藏", "加入书签", "添加书签", "收藏网页", "bookmark", "add bookmark", "bookmark this page")
        add(chord("cmd+shift+n", "Private Window"), "无痕窗口", "打开无痕窗口", "无痕模式", "隐私窗口", "隐身窗口", "incognito", "private window", "new private window", "new incognito window")
        // Editing.
        add(chord("cmd+a", "Select All"), "全选", "选中全部", "全部选中", "选择全部", "select all")
        add(chord("cmd+c", "Copy"), "复制", "拷贝", "复制一下", "copy", "copy that", "copy it")
        // What recognizers write for a lone "copy" or "复制": a one-word command has no sentence
        // around it to lean on. Nobody holds the talk key to say "coffee" to a computer.
        add(chord("cmd+c", "Copy"), "coffee", "cocky", "copie", "kopi", "附近", "服气")
        add(chord("cmd+v", "Paste"), "粘贴", "贴上", "粘贴一下", "paste", "paste it")
        add(chord("cmd+x", "Cut"), "剪切", "剪下", "cut", "cut it")
        add(chord("cmd+z", "Undo"), "撤销", "撤回", "撤消", "取消上一步", "后悔", "undo", "undo that")
        add(chord("cmd+shift+z", "Redo"), "重做", "恢复撤销", "取消撤销", "redo")
        add(chord("cmd+s", "Save"), "保存", "存一下", "保存文件", "保存文档", "存盘", "save", "save file", "save it")
        add(chord("cmd+p", "Print"), "打印", "打印文档", "print")
        add(chord("cmd+o", "Open"), "打开文件", "open file")
        add(chord("return", "Return"), "回车", "确认", "确定", "发送", "提交", "换行", "按回车", "回车键", "enter", "return", "press enter", "press return",
            "confirm", "send", "send it", "submit", "ok")
        add(chord("delete", "Delete"), "退格", "删除", "删掉", "删一个字", "退格键", "删除键", "backspace", "delete")
        add(chord("escape", "Escape"), "取消", "退出键", "esc", "escape", "cancel", "按esc")
        add(chord("tab", "Tab"), "下一项", "下一个输入框", "tab", "tab键", "制表符", "next field")
        add(chord("shift+tab", "Previous Field"), "上一项", "上一个输入框", "previous field")
        add(chord("space", "Space"), "空格", "空格键", "按空格", "space", "spacebar", "press space")
        add(chord("up", "Up"), "上", "向上", "上移", "上键", "up", "arrow up")
        add(chord("down", "Down"), "下", "向下", "下移", "下键", "down", "arrow down")
        add(chord("left", "Left"), "左", "向左", "左移", "左键", "left", "arrow left")
        add(chord("right", "Right"), "右", "向右", "右移", "右键", "right", "arrow right")
        add(chord("cmd+up", "Top"), "滚到顶部", "回到顶部", "到顶部", "滚动到顶部", "顶部", "最上面", "回到最上面", "翻到顶", "到最上面", "滚到最上面",
            "scroll to top", "go to top", "top", "top of page", "scroll to the top")
        add(chord("cmd+down", "Bottom"), "滚到底部", "到底部", "滚动到底部", "底部", "最下面", "到最下面", "翻到底", "滚到最下面", "拉到底", "到底",
            "scroll to bottom", "go to bottom", "bottom", "bottom of page", "scroll to the bottom")
        add(chord("pagedown", "Page Down"), "下一页", "下翻一页", "向下翻页", "翻页", "往下翻页", "page down", "next page")
        add(chord("pagedown", "Page Down"), "向爷爷", "下一夜", "夏邑", "下一业")
        add(chord("pageup", "Page Up"), "上衣", "上一夜", "上一业")
        add(chord("cmd+b", "Bold"), "加粗", "粗体", "bold", "make it bold")
        add(chord("cmd+i", "Italic"), "斜体", "italic", "italics")
        add(chord("cmd+u", "Underline"), "下划线", "underline")
        add(chord("pageup", "Page Up"), "上一页", "上翻一页", "向上翻页", "往上翻页", "page up", "previous page")
        // The Mac.
        add(chord("ctrl+cmd+q", "Lock Screen"), "锁屏", "锁定屏幕", "锁定电脑", "锁电脑", "锁上电脑", "lock screen", "lock", "lock the mac", "lock my mac", "lock computer")
        add(chord("cmd+shift+3", "Screenshot"), "截图", "截屏", "截个图", "截个屏", "全屏截图", "屏幕截图", "screenshot", "take a screenshot", "take screenshot", "capture screen")
        add(chord("cmd+shift+4", "Screenshot Selection"), "区域截图", "截取部分", "选区截图", "截取区域", "部分截图", "screenshot selection", "capture selection", "screenshot area")
        add(chord("cmd+shift+5", "Screenshot Options"), "录屏", "屏幕录制", "录制屏幕", "截图工具", "screen recording", "record screen", "screenshot options")
        add(chord("ctrl+up", "Mission Control"), "调度中心", "任务控制", "显示所有窗口", "所有窗口", "mission control", "show all windows", "all windows")
        add(chord("fn+f11", "Show Desktop"), "显示桌面", "回到桌面", "桌面", "show desktop", "desktop")
        add(chord("cmd+space", "Spotlight"), "聚焦搜索", "聚焦", "打开聚焦", "打开聚焦搜索", "spotlight", "open spotlight", "spotlight search")
        add(chord("ctrl+cmd+space", "Emoji"), "表情", "表情符号", "打开表情", "emoji", "emoji picker", "emojis")
        add(chord("cmd+,", "Settings"), "偏好设置", "应用设置", "打开偏好设置", "app设置", "preferences", "app settings", "open preferences")
        add(chord("cmd+option+escape", "Force Quit"), "强制退出", "force quit")
        // Media and sound.
        add([.media(.playPause)], "播放", "暂停", "播放暂停", "继续播放", "暂停播放", "暂停音乐", "播放音乐", "继续", "停止播放",
            "play", "pause", "play pause", "resume", "play music", "pause music", "stop music")
        add([.media(.next)], "下一首", "下一曲", "下首歌", "下一首歌", "切歌", "换一首", "next song", "next track", "skip", "skip song")
        add([.media(.previous)], "上一首", "上一曲", "上首歌", "上一首歌", "previous song", "previous track", "last song")
        add([.volume(.mute)], "静音", "关闭声音", "关掉声音", "别出声", "mute", "mute sound", "silence")
        add([.volume(.unmute)], "取消静音", "打开声音", "恢复声音", "解除静音", "unmute", "unmute sound")
        return (table, all)
    }()

    // MARK: Numbers

    private static let digits: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    private static let words: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                                               "ten": 10, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
                                               "eighty": 80, "ninety": 90, "hundred": 100, "half": 50, "一半": 50, "最大": 100, "最高": 100, "max": 100,
                                               "maximum": 100, "full": 100]

    /// The first number in the text: "50", "五十", "二十五", "一百", "fifty".
    static func number(in text: String) -> Int? {
        var arabic = ""
        for character in text {
            if character.isASCII, character.isNumber { arabic.append(character) } else if !arabic.isEmpty { break }
        }
        if let value = Int(arabic) { return value }
        // Chinese: [x]百[y]十[z].
        var run = ""
        for character in text {
            if digits[character] != nil || character == "十" || character == "百" { run.append(character) } else if !run.isEmpty { break }
        }
        if !run.isEmpty {
            var total = 0
            var current = 0
            for character in run {
                if let digit = digits[character] {
                    current = digit
                } else if character == "十" {
                    total += (current == 0 ? 1 : current) * 10
                    current = 0
                } else if character == "百" {
                    total += (current == 0 ? 1 : current) * 100
                    current = 0
                }
            }
            return total + current
        }
        for (word, value) in words where text.contains(word) { return value }
        return nil
    }

    // MARK: Scroll, volume, brightness

    static func scroll(_ phrase: String) -> VoiceStep? {
        let isScroll = ["滚", "翻", "滑", "scroll", "拉"].contains { phrase.contains($0) } || ["往下", "往上", "往左", "往右"].contains(phrase)
        guard isScroll, !phrase.contains("页"), !phrase.contains("page") else { return nil }
        let direction: VoiceStep.Direction
        if phrase.contains("下") || phrase.contains("down") {
            direction = .down
        } else if phrase.contains("上") || phrase.contains("up") {
            direction = .up
        } else if phrase.contains("左") || phrase.contains("left") {
            direction = .left
        } else if phrase.contains("右") || phrase.contains("right") {
            direction = .right
        } else {
            return nil
        }
        // What remains must be about scrolling, not a longer request.
        var rest = phrase
        for word in ["向", "往", "滚动", "滚", "翻动", "翻", "滑动", "滑", "拉", "scroll", "down", "up", "left", "right", "下", "上", "左", "右",
                     "次", "行", "屏", "格", "times", "lines", "time", "line", "more", "多", "再", "继续", "by", "大", "点"] {
            rest = rest.replacingOccurrences(of: word, with: "")
        }
        let count = number(in: phrase)
        rest = String(rest.filter { !($0.isASCII && $0.isNumber) && digits[$0] == nil && $0 != "十" })
        for word in words.keys { rest = rest.replacingOccurrences(of: word, with: "") }
        guard rest.isEmpty else { return nil }
        let big = phrase.contains("屏") || phrase.contains("多") || phrase.contains("大")
        let notches = min(max(count ?? 1, 1), 30) * (big ? 8 : 3)
        return .scroll(direction, amount: notches)
    }

    static func volume(_ phrase: String) -> VoiceStep? {
        guard ["音量", "声音", "volume", "sound", "声", "louder", "quieter"].contains(where: { phrase.contains($0) }) else { return nil }
        guard phrase.count <= 20 else { return nil }
        let up = ["大", "高", "增", "加", "响", "up", "louder", "raise", "increase", "higher"].contains { phrase.contains($0) }
        let down = ["小", "低", "减", "降", "轻", "down", "quieter", "lower", "decrease", "softer"].contains { phrase.contains($0) }
        let setting = ["调到", "调成", "调为", "设为", "设置为", "设成", "设置成", "设到", "到", "to", "at", "percent"].contains { phrase.contains($0) }
        if setting || !(up || down), let value = number(in: phrase.replacingOccurrences(of: "百分之", with: "")) {
            return .volume(.set(min(max(value, 0), 100)))
        }
        if up { return .volume(.up) }
        if down { return .volume(.down) }
        return nil
    }

    static func brightness(_ phrase: String) -> VoiceStep? {
        let named = ["亮度", "屏幕亮", "brightness", "screen bright"].contains { phrase.contains($0) }
        if ["亮", "调亮", "屏幕亮", "太暗了", "brighter", "调亮屏幕", "屏幕调亮", "屏幕亮一点", "亮一点", "漂亮屏幕"].contains(phrase) { return .brightness(.up) }
        if ["暗", "调暗", "屏幕暗", "太亮了", "dimmer", "darker", "调暗屏幕", "屏幕调暗", "屏幕暗一点", "暗一点"].contains(phrase) { return .brightness(.down) }
        guard named, phrase.count <= 20 else { return nil }
        if ["高", "亮点", "调亮", "增", "加", "大", "up", "brighter", "raise", "increase", "higher"].contains(where: { phrase.contains($0) }) { return .brightness(.up) }
        if ["低", "暗", "减", "降", "小", "down", "dimmer", "lower", "decrease", "darker"].contains(where: { phrase.contains($0) }) { return .brightness(.down) }
        return nil
    }

    // MARK: Prefix commands

    /// The rest of `text` after the first of `verbs` it starts with (case-insensitive).
    static func rest(of text: String, after verbs: [String]) -> String? {
        let original = strip(text)
        let subject = original.lowercased()
        for verb in verbs where subject.hasPrefix(verb) {
            let rest = original.dropFirst(verb.count).trimmingCharacters(in: CharacterSet(charactersIn: " ：:").union(.whitespaces))
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    private static let typeVerbs = ["输入文字", "输入", "打字", "键入", "打出", "写下", "type in ", "type ", "enter text "]
    // "write" is not here: "write an email to my boss about the delay" asks for the email, not
    // for those words to be typed.
    private static let searchVerbs: [(verbs: [String], site: String)] = [
        (["百度一下", "百度搜索", "百度搜", "用百度搜索", "百度", "baidu "], "baidu"),
        (["谷歌搜索", "谷歌搜", "用谷歌搜索", "谷歌一下", "谷歌", "google搜索", "google for ", "google "], "google"),
        (["搜索一下", "搜索", "搜一下", "搜一搜", "搜", "查一下", "查询", "查查", "查找一下", "上网查", "search for ", "search ", "look up "], ""),
    ]

    /// Commands that take the rest of the sentence as text: typing and searching.
    static func freeText(_ text: String) -> [VoiceStep]? {
        if let typed = rest(of: text, after: typeVerbs) {
            return [.type(typed)]
        }
        // "在 B 站搜索 X", "search youtube for X".
        if let step = siteSearch(text) { return [step] }
        for (verbs, site) in searchVerbs {
            guard let query = rest(of: text, after: verbs), query.count <= 200 else { continue }
            let engine = site.isEmpty ? VoiceSites.defaultSearch : site
            guard let url = VoiceSites.search(query, on: engine) else { continue }
            return [.openURL(url)]
        }
        return nil
    }

    static func siteSearch(_ text: String) -> VoiceStep? {
        let subject = core(text)
        if subject.hasPrefix("在") || subject.hasPrefix("去") || subject.hasPrefix("上") || subject.hasPrefix("用") {
            for marker in ["上搜索", "里搜索", "搜索", "上搜", "里搜", "搜", "上查", "查"] {
                guard let range = subject.range(of: marker), range.lowerBound > subject.startIndex else { continue }
                let site = String(subject[subject.index(after: subject.startIndex)..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let query = String(subject[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ：:一下"))
                guard !site.isEmpty, !query.isEmpty, let url = VoiceSites.search(query, on: site) else { continue }
                return .openURL(url)
            }
        }
        let afterSearch = subject.index(subject.startIndex, offsetBy: min(7, subject.count))
        if subject.hasPrefix("search "), let range = subject.range(of: " for ", range: afterSearch..<subject.endIndex) {
            let site = String(subject[subject.index(subject.startIndex, offsetBy: 7)..<range.lowerBound])
            let query = String(subject[range.upperBound...])
            if !query.isEmpty, let url = VoiceSites.search(query, on: site) { return .openURL(url) }
        }
        for marker in [" on ", " in "] {
            guard subject.hasPrefix("search "), let range = subject.range(of: marker, options: .backwards, range: afterSearch..<subject.endIndex) else { continue }
            let query = String(subject[subject.index(subject.startIndex, offsetBy: 7)..<range.lowerBound]).replacingOccurrences(of: "for ", with: "")
            let site = String(subject[range.upperBound...])
            if !query.isEmpty, VoiceSites.known(site), let url = VoiceSites.search(query, on: site) { return .openURL(url) }
        }
        return nil
    }

    private static let openVerbs = ["打开一下", "打开", "启动", "开启", "运行", "切换到", "切到", "切换至", "切换", "跳到", "跳转到", "进入", "访问", "去",
                                    "open up ", "open ", "launch ", "start ", "switch to ", "go to ", "show ", "bring up ", "visit "]

    static func open(_ text: String, context: VoiceContext) -> [VoiceStep]? {
        guard var target = rest(of: text, after: openVerbs) else { return nil }
        for suffix in ["应用", "程序", "软件", "网站", "网页", "官网", " app", " application", " website", ".app"] where target.lowercased().hasSuffix(suffix) && target.count > suffix.count {
            target = String(target.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        for prefix in ["the ", "my "] where target.lowercased().hasPrefix(prefix) { target = String(target.dropFirst(prefix.count)) }
        if let url = VoiceSites.address(target) { return [.openURL(url)] }
        if let app = context.app(target) { return [.openApp(app)] }
        if let url = VoiceSites.site(target) { return [.openURL(url)] }
        return nil
    }

    private static let quitVerbs = ["退出", "关闭", "关掉", "关了", "结束", "quit ", "close ", "exit ", "kill "]

    static func quit(_ text: String, context: VoiceContext) -> [VoiceStep]? {
        guard var target = rest(of: text, after: quitVerbs) else { return nil }
        for suffix in ["应用", "程序", "软件", " app"] where target.lowercased().hasSuffix(suffix) && target.count > suffix.count {
            target = String(target.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        guard let app = context.app(target) else { return nil }
        return [.quitApp(app)]
    }

    private static let pressVerbs = ["按下", "按一下", "按", "press ", "hit "]
    private static let modifierWords: [String: String] = [
        "command": "cmd", "cmd": "cmd", "⌘": "cmd", "康曼德": "cmd", "control": "ctrl", "ctrl": "ctrl", "控制": "ctrl", "shift": "shift", "上档": "shift",
        "option": "option", "alt": "option", "选项": "option",
    ]
    private static let keyWords: [String: String] = [
        "回车": "return", "回车键": "return", "enter": "return", "return": "return", "空格": "space", "空格键": "space", "space": "space",
        "退格": "delete", "删除": "delete", "删除键": "delete", "backspace": "delete", "delete": "delete", "esc": "escape", "escape": "escape",
        "退出键": "escape", "tab": "tab", "制表": "tab", "上": "up", "下": "down", "左": "left", "右": "right", "up": "up", "down": "down",
        "left": "left", "right": "right", "上键": "up", "下键": "down", "左键": "left", "右键": "right", "加": "=", "减": "-", "plus": "=", "minus": "-",
        "逗号": ",", "句号": ".", "comma": ",", "period": ".",
    ]

    /// "按 command s", "press cmd shift p", "按回车".
    static func press(_ text: String) -> VoiceStep? {
        guard let spec = rest(of: text, after: pressVerbs)?.lowercased() else { return nil }
        var tokens = spec.replacingOccurrences(of: "+", with: " ").replacingOccurrences(of: "加", with: " ").replacingOccurrences(of: "键", with: "")
            .split(separator: " ").map(String.init)
        // Chinese has no spaces: peel known words off the front.
        if tokens.count == 1, var word = tokens.first {
            tokens = []
            let known = (Array(modifierWords.keys) + Array(keyWords.keys)).sorted { $0.count > $1.count }
            while !word.isEmpty {
                guard let match = known.first(where: { word.hasPrefix($0) }) else { break }
                tokens.append(match)
                word = String(word.dropFirst(match.count))
            }
            if !word.isEmpty { tokens.append(word) }
        }
        guard let last = tokens.last, tokens.count <= 4 else { return nil }
        var parts: [String] = []
        for token in tokens.dropLast() {
            guard let modifier = modifierWords[token] else { return nil }
            parts.append(modifier)
        }
        let key: String
        if let named = keyWords[last] {
            key = named
        } else if last.count == 1, last.first?.isASCII == true, last.first?.isLetter == true || last.first?.isNumber == true {
            key = last
        } else if last.hasPrefix("f"), let number = Int(last.dropFirst()), (1...12).contains(number) {
            key = last
        } else {
            return nil
        }
        // A bare letter is not a command ("按 a" is more likely a label); named keys are.
        guard !parts.isEmpty || keyWords[last] != nil || last.hasPrefix("f") && last.count > 1 else { return nil }
        let chord = (parts + [key]).joined(separator: "+")
        return .key(chord, name: chord.uppercased())
    }

    private static let clickVerbs = ["点击一下", "点击", "点一下", "点开", "点", "单击", "按一下", "按下", "按", "选择", "选中", "click on ", "click ", "tap on ", "tap ",
                                     "press ", "select ", "choose "]

    /// What a spoken single digit is written as on a button, with the words recognizers put in
    /// its place: "seven" and "七" are "7", and "aid" or "ate" were "eight".
    private static let spokenDigits: [String: String] = [
        "zero": "0", "oh": "0", "零": "0", "one": "1", "won": "1", "一": "1", "two": "2", "to": "2", "too": "2", "二": "2", "两": "2",
        "three": "3", "tree": "3", "三": "3", "four": "4", "for": "4", "四": "4", "five": "5", "fife": "5", "五": "5",
        "six": "6", "sex": "6", "六": "6", "seven": "7", "七": "7", "eight": "8", "ate": "8", "aid": "8", "八": "8",
        "nine": "9", "nein": "9", "九": "9",
    ]

    /// The names to look for when asked to click `label`, the likeliest first: the label as said,
    /// then the digit it may stand for (a keypad shows "7", nobody says "click 7" as a digit).
    public static func clickNames(for label: String) -> [String] {
        let key = label.lowercased().trimmingCharacters(in: .whitespaces)
        if let digit = spokenDigits[key] { return [label, digit] }
        if let value = number(in: key), String(value) != key, !key.contains(" "), words[key] != nil || key.allSatisfy({ digits[$0] != nil || $0 == "十" || $0 == "百" }) {
            return [label, String(value)]
        }
        return [label]
    }

    static func click(_ text: String) -> VoiceStep? {
        guard var label = rest(of: text, after: clickVerbs) else { return nil }
        for suffix in ["按钮", "按键", "链接", "选项", "菜单", "标签", " button", " link", " menu", " tab"] where label.lowercased().hasSuffix(suffix) && label.count > suffix.count {
            label = String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        for prefix in ["the ", "那个", "这个"] where label.lowercased().hasPrefix(prefix) && label.count > prefix.count {
            label = String(label.dropFirst(prefix.count))
        }
        guard !label.isEmpty, label.count <= 30 else { return nil }
        return .click(label)
    }
}
#endif
