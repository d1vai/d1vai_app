#if os(macOS)
import Foundation

/// The installed apps by the names people say, so "打开微信" is a dictionary lookup.
///
/// Matching, cheapest first: the exact name (any of the app's names, or a spoken alias), then
/// the same sounds (pinyin without tones, which also forgives a homophone the recognizer picked,
/// "威信" for "微信"), then a prefix, then a part of the name. Built once off the main thread;
/// a lookup is a few dictionary reads, or one pass over a few hundred names.
public struct VoiceAppIndex: Sendable {
    public struct Entry: Sendable {
        public var app: VoiceApp
        /// Normalized names: display name, file name, bundle name.
        public var names: [String]
    }

    private var entries: [Entry] = []
    private var exact: [String: Int] = [:]
    private var sounds: [String: Int] = [:]
    private var byBundleId: [String: Int] = [:]

    public var count: Int { entries.count }
    public var displayNames: [String] { entries.map(\.app.name) }

    public init(apps: [(app: VoiceApp, names: [String])] = []) {
        for (app, names) in apps {
            let normalized = Array(Set(names.map(Self.normal).filter { !$0.isEmpty }))
            guard !normalized.isEmpty else { continue }
            let index = entries.count
            entries.append(Entry(app: app, names: normalized))
            if let bundleId = app.bundleId, byBundleId[bundleId.lowercased()] == nil { byBundleId[bundleId.lowercased()] = index }
            for name in normalized {
                if exact[name] == nil { exact[name] = index }
                let sound = Self.sound(name)
                if !sound.isEmpty, sounds[sound] == nil { sounds[sound] = index }
            }
        }
    }

    /// Lowercased, no spaces or punctuation.
    public static func normal(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Pinyin without tones for Chinese, the same letters for Latin.
    public static func sound(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: { !$0.isASCII }) else { return name }
        let mutable = NSMutableString(string: name)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        return normal(mutable as String)
    }

    /// Names people say for apps whose own name is different (or in another language).
    static let aliases: [String: [String]] = [
        "微信": ["com.tencent.xinWeChat"], "wechat": ["com.tencent.xinWeChat"],
        "企业微信": ["com.tencent.WeWorkMac"], "qq": ["com.tencent.qq"], "腾讯会议": ["com.tencent.meeting"],
        "钉钉": ["com.alibaba.DingTalkMac"], "飞书": ["com.electron.lark", "com.bytedance.macos.feishu"], "lark": ["com.electron.lark"],
        "浏览器": ["com.apple.Safari"], "safari": ["com.apple.Safari"], "safari浏览器": ["com.apple.Safari"],
        "谷歌浏览器": ["com.google.Chrome"], "chrome": ["com.google.Chrome"], "chrome浏览器": ["com.google.Chrome"], "谷歌": ["com.google.Chrome"],
        "火狐": ["org.mozilla.firefox"], "火狐浏览器": ["org.mozilla.firefox"], "edge": ["com.microsoft.edgemac"], "edge浏览器": ["com.microsoft.edgemac"],
        "终端": ["com.apple.Terminal"], "命令行": ["com.apple.Terminal"], "terminal": ["com.apple.Terminal"],
        "访达": ["com.apple.finder"], "finder": ["com.apple.finder"], "文件管理器": ["com.apple.finder"], "文件": ["com.apple.finder"],
        "系统设置": ["com.apple.systempreferences"], "设置": ["com.apple.systempreferences"], "系统偏好设置": ["com.apple.systempreferences"],
        "settings": ["com.apple.systempreferences"], "systemsettings": ["com.apple.systempreferences"], "systempreferences": ["com.apple.systempreferences"],
        "备忘录": ["com.apple.Notes"], "notes": ["com.apple.Notes"], "笔记": ["com.apple.Notes"],
        "日历": ["com.apple.iCal"], "calendar": ["com.apple.iCal"],
        "邮件": ["com.apple.mail"], "邮箱": ["com.apple.mail"], "mail": ["com.apple.mail"],
        "信息": ["com.apple.MobileSMS"], "短信": ["com.apple.MobileSMS"], "messages": ["com.apple.MobileSMS"], "imessage": ["com.apple.MobileSMS"],
        "音乐": ["com.apple.Music"], "music": ["com.apple.Music"], "applemusic": ["com.apple.Music"],
        "照片": ["com.apple.Photos"], "相册": ["com.apple.Photos"], "photos": ["com.apple.Photos"],
        "地图": ["com.apple.Maps"], "maps": ["com.apple.Maps"],
        "计算器": ["com.apple.calculator"], "calculator": ["com.apple.calculator"],
        "提醒事项": ["com.apple.reminders"], "提醒": ["com.apple.reminders"], "reminders": ["com.apple.reminders"],
        "预览": ["com.apple.Preview"], "preview": ["com.apple.Preview"],
        "文本编辑": ["com.apple.TextEdit"], "文本编辑器": ["com.apple.TextEdit"], "textedit": ["com.apple.TextEdit"],
        "活动监视器": ["com.apple.ActivityMonitor"], "任务管理器": ["com.apple.ActivityMonitor"], "activitymonitor": ["com.apple.ActivityMonitor"],
        "应用商店": ["com.apple.AppStore"], "appstore": ["com.apple.AppStore"],
        "天气": ["com.apple.weather"], "时钟": ["com.apple.clock"], "通讯录": ["com.apple.AddressBook"], "联系人": ["com.apple.AddressBook"],
        "快捷指令": ["com.apple.shortcuts"], "播客": ["com.apple.podcasts"], "图书": ["com.apple.iBooksX"], "股市": ["com.apple.stocks"],
        "facetime": ["com.apple.FaceTime"], "视频通话": ["com.apple.FaceTime"], "截图": ["com.apple.Screenshot"],
        "语音备忘录": ["com.apple.VoiceMemos"], "录音": ["com.apple.VoiceMemos"], "无边记": ["com.apple.freeform"], "密码": ["com.apple.Passwords"],
        "vscode": ["com.microsoft.VSCode"], "vs code": ["com.microsoft.VSCode"], "代码编辑器": ["com.microsoft.VSCode"], "code": ["com.microsoft.VSCode"],
        "xcode": ["com.apple.dt.Xcode"], "网易云音乐": ["com.netease.163music"], "网易云": ["com.netease.163music"], "qq音乐": ["com.tencent.QQMusicMac"],
        "word": ["com.microsoft.Word"], "excel": ["com.microsoft.Excel"], "ppt": ["com.microsoft.Powerpoint"], "powerpoint": ["com.microsoft.Powerpoint"],
        "表格": ["com.apple.iWork.Numbers"], "文稿": ["com.apple.iWork.Pages"], "幻灯片": ["com.apple.iWork.Keynote"], "keynote": ["com.apple.iWork.Keynote"],
        "d1v": ["ai.d1v.d1vaiapp"],
    ]

    public func app(bundleId: String) -> VoiceApp? {
        byBundleId[bundleId.lowercased()].map { entries[$0].app }
    }

    /// The app said as `spoken`, or nil when nothing is close enough.
    public func find(_ spoken: String) -> VoiceApp? {
        let name = Self.normal(spoken)
        guard !name.isEmpty else { return nil }
        if let index = exact[name] { return entries[index].app }
        if let ids = Self.aliases[name] ?? Self.aliases[spoken.lowercased()] {
            for id in ids {
                if let app = app(bundleId: id) { return app }
            }
        }
        let sound = Self.sound(name)
        if sound.count >= 4, let index = sounds[sound] { return entries[index].app }
        guard name.count >= 2 else { return nil }
        // A prefix of the name ("visual studio" → Visual Studio Code); the shortest name wins.
        var best: (index: Int, length: Int)?
        for (index, entry) in entries.enumerated() {
            for candidate in entry.names where candidate.hasPrefix(name) && (best == nil || candidate.count < best!.length) {
                best = (index, candidate.count)
            }
        }
        if let best { return entries[best.index].app }
        // Part of the name, for names of three letters or two Chinese characters and up.
        let long = name.unicodeScalars.contains { !$0.isASCII } ? name.count >= 2 : name.count >= 4
        guard long else { return nil }
        for (index, entry) in entries.enumerated() {
            for candidate in entry.names where candidate.contains(name) && (best == nil || candidate.count < best!.length) {
                best = (index, candidate.count)
            }
        }
        return best.map { entries[$0.index].app }
    }

    // MARK: Building from disk

    public static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                                 "/System/Library/CoreServices/Applications", NSHomeDirectory() + "/Applications"]

    /// Reads the app folders (one level, and one level into subfolders).
    public static func scan(folders: [String] = VoiceAppIndex.folders, fileManager: FileManager = .default) -> VoiceAppIndex {
        var apps: [(app: VoiceApp, names: [String])] = []
        var seen = Set<String>()
        func add(_ path: String) {
            guard seen.insert(path).inserted else { return }
            let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            var names = [file]
            let display = (fileManager.displayName(atPath: path) as NSString).deletingPathExtension
            names.append(display)
            let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let value = info?[key] as? String { names.append(value) }
            }
            // The Chinese name too, when the system language is another one.
            for folder in ["zh_CN.lproj", "zh-Hans.lproj", "zh_Hans.lproj"] {
                let strings = path + "/Contents/Resources/\(folder)/InfoPlist.strings"
                if let table = NSDictionary(contentsOfFile: strings) {
                    for key in ["CFBundleDisplayName", "CFBundleName"] {
                        if let value = table[key] as? String { names.append(value) }
                    }
                    break
                }
            }
            apps.append((VoiceApp(name: display.isEmpty ? file : display, bundleId: info?["CFBundleIdentifier"] as? String, path: path), names))
        }
        for folder in folders {
            guard let items = try? fileManager.contentsOfDirectory(atPath: folder) else { continue }
            for item in items.sorted() {
                let path = folder + "/" + item
                if item.hasSuffix(".app") {
                    add(path)
                } else if !item.hasPrefix("."), let inner = try? fileManager.contentsOfDirectory(atPath: path) {
                    for app in inner.sorted() where app.hasSuffix(".app") { add(path + "/" + app) }
                }
            }
        }
        add("/System/Library/CoreServices/Finder.app")
        return VoiceAppIndex(apps: apps)
    }
}
#endif
