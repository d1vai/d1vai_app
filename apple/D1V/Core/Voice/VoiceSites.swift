#if os(macOS)
import Foundation

/// Web sites voice control opens and searches by name, so "打开百度" and "在 B 站搜索猫" need no model.
public enum VoiceSites {
    struct Site {
        let names: [String]
        let home: String
        /// Search address with `%@` for the query; nil when the site has no simple one.
        let search: String?
    }

    static let defaultSearch = "google"

    static let all: [Site] = [
        Site(names: ["google", "谷歌", "谷歌搜索"], home: "https://www.google.com", search: "https://www.google.com/search?q=%@"),
        Site(names: ["baidu", "百度"], home: "https://www.baidu.com", search: "https://www.baidu.com/s?wd=%@"),
        Site(names: ["bing", "必应"], home: "https://www.bing.com", search: "https://www.bing.com/search?q=%@"),
        Site(names: ["github", "git hub"], home: "https://github.com", search: "https://github.com/search?q=%@"),
        Site(names: ["youtube", "油管", "you tube"], home: "https://www.youtube.com", search: "https://www.youtube.com/results?search_query=%@"),
        Site(names: ["bilibili", "b站", "哔哩哔哩", "哔哩", "b 站"], home: "https://www.bilibili.com", search: "https://search.bilibili.com/all?keyword=%@"),
        Site(names: ["知乎", "zhihu"], home: "https://www.zhihu.com", search: "https://www.zhihu.com/search?q=%@"),
        Site(names: ["微博", "weibo"], home: "https://weibo.com", search: "https://s.weibo.com/weibo?q=%@"),
        Site(names: ["淘宝", "taobao"], home: "https://www.taobao.com", search: "https://s.taobao.com/search?q=%@"),
        Site(names: ["京东", "jd"], home: "https://www.jd.com", search: "https://search.jd.com/Search?keyword=%@"),
        Site(names: ["小红书", "xiaohongshu"], home: "https://www.xiaohongshu.com", search: "https://www.xiaohongshu.com/search_result?keyword=%@"),
        Site(names: ["豆瓣", "douban"], home: "https://www.douban.com", search: "https://www.douban.com/search?q=%@"),
        Site(names: ["维基百科", "wikipedia", "维基", "wiki"], home: "https://www.wikipedia.org", search: "https://zh.wikipedia.org/w/index.php?search=%@"),
        Site(names: ["twitter", "推特", "x"], home: "https://x.com", search: "https://x.com/search?q=%@"),
        Site(names: ["reddit"], home: "https://www.reddit.com", search: "https://www.reddit.com/search/?q=%@"),
        Site(names: ["amazon", "亚马逊"], home: "https://www.amazon.com", search: "https://www.amazon.com/s?k=%@"),
        Site(names: ["stack overflow", "stackoverflow"], home: "https://stackoverflow.com", search: "https://stackoverflow.com/search?q=%@"),
        Site(names: ["hacker news", "hackernews"], home: "https://news.ycombinator.com", search: "https://hn.algolia.com/?q=%@"),
        Site(names: ["npm"], home: "https://www.npmjs.com", search: "https://www.npmjs.com/search?q=%@"),
        Site(names: ["地图", "maps", "apple maps", "苹果地图"], home: "maps://", search: "maps://?q=%@"),
        Site(names: ["谷歌地图", "google maps"], home: "https://maps.google.com", search: "https://www.google.com/maps/search/%@"),
        Site(names: ["gmail", "谷歌邮箱"], home: "https://mail.google.com", search: "https://mail.google.com/mail/u/0/#search/%@"),
        Site(names: ["chatgpt"], home: "https://chatgpt.com", search: nil),
        Site(names: ["claude"], home: "https://claude.ai", search: nil),
        Site(names: ["d1v", "d1v官网", "d1v.ai"], home: "https://d1v.ai", search: nil),
        Site(names: ["抖音", "douyin"], home: "https://www.douyin.com", search: "https://www.douyin.com/search/%@"),
        Site(names: ["网易云音乐", "网易云"], home: "https://music.163.com", search: "https://music.163.com/#/search/m/?s=%@"),
        Site(names: ["v2ex"], home: "https://www.v2ex.com", search: nil),
        Site(names: ["linkedin", "领英"], home: "https://www.linkedin.com", search: "https://www.linkedin.com/search/results/all/?keywords=%@"),
        Site(names: ["notion"], home: "https://www.notion.so", search: nil),
        Site(names: ["figma"], home: "https://www.figma.com", search: nil),
        Site(names: ["vercel"], home: "https://vercel.com", search: nil),
        Site(names: ["cloudflare"], home: "https://dash.cloudflare.com", search: nil),
    ]

    private static let byName: [String: Site] = {
        var table: [String: Site] = [:]
        for site in all {
            for name in site.names { table[normal(name)] = site }
        }
        return table
    }()

    static func normal(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) })
    }

    static func known(_ name: String) -> Bool { byName[normal(name)] != nil }

    /// The home page of a site said by name.
    public static func site(_ name: String) -> URL? {
        byName[normal(name)].flatMap { URL(string: $0.home) }
    }

    /// The search page of `site` for `query`.
    public static func search(_ query: String, on site: String) -> URL? {
        guard let template = byName[normal(site)]?.search else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%@", with: encoded))
    }

    private static let topLevelDomains: Set<String> = ["com", "cn", "net", "org", "io", "ai", "dev", "app", "co", "me", "tv", "edu", "gov", "info",
                                                       "xyz", "top", "jp", "uk", "de", "fr", "hk", "tw", "us", "so", "sh", "cc", "tech", "cloud"]

    /// A spoken or dictated address: "github.com", "d1v 点 ai", "https://example.com/x".
    public static func address(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespaces)
        value = value.replacingOccurrences(of: " 点 ", with: ".").replacingOccurrences(of: "点", with: ".").replacingOccurrences(of: " dot ", with: ".")
        value = value.replacingOccurrences(of: " ", with: "")
        guard !value.isEmpty, value.unicodeScalars.allSatisfy({ $0.isASCII }), !value.hasPrefix("-") else { return nil }
        let lowered = value.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            guard let url = URL(string: value), url.host?.contains(".") == true else { return nil }
            return url
        }
        let host = lowered.split(separator: "/", maxSplits: 1).first.map(String.init) ?? lowered
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
              let last = labels.last, topLevelDomains.contains(String(last)) else { return nil }
        return URL(string: "https://" + value)
    }
}
#endif
