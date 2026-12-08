import Compression
import XCTest
@testable import D1V

final class CommunityDecodingTests: XCTestCase {
    func testPostDecodingFromServerShape() throws {
        let json = #"{"code":0,"msg":"success","data":[{"id":41,"project_id":"p1","user_id":937,"slug":"demo_post","title":"Demo","summary":"Sum","cover_url":"https://img.example.com/a.png","tags":["a","b"],"status":"published","published_at":"2026-08-05T12:26:54.408338","embed_url":"https://demo.example.com","author":{"slug":"mika","email":"m@example.com","picture":""},"like_count":3,"comment_count":0,"is_liked":true,"created_at":"2026-08-05T12:26:53.707393","updated_at":"2026-08-05T12:26:53.707393"}]}"#
        let post = try XCTUnwrap(Envelope.decode([CommunityPost].self, from: Data(json.utf8)).first)
        XCTAssertEqual(post.id, 41)
        XCTAssertEqual(post.author?.displayName, "mika")
        XCTAssertEqual(post.cover?.host, "img.example.com")
        XCTAssertEqual(post.liveURL?.host, "demo.example.com")
        XCTAssertTrue(post.isLiked)
        XCTAssertTrue(post.isPublished)
        XCTAssertNotNil(post.publishedDate)
        XCTAssertEqual(post.shareURL.absoluteString, "https://www.d1v.ai/c/demo_post")
    }

    func testPostFallsBackToImageURLAndEmailName() throws {
        let json = #"{"id":"7","title":"T","image_url":"https://x.example.com/i.png","author":{"email":"sam@example.com"},"status":"draft"}"#
        let post = try JSONDecoder().decode(CommunityPost.self, from: Data(json.utf8))
        XCTAssertEqual(post.id, 7)
        XCTAssertEqual(post.slug, "7")
        XCTAssertEqual(post.coverURL, "https://x.example.com/i.png")
        XCTAssertEqual(post.author?.displayName, "sam")
        XCTAssertFalse(post.isPublished)
        XCTAssertNil(CommunityLinks.url("javascript:alert(1)"))
    }

    func testComponentAndSkillDecoding() throws {
        let component = try JSONDecoder().decode(CommunityComponent.self, from: Data(#"{"id":"c1","slug":"animated-hero","title":"Animated Hero","description":"D","category":"hero","preview_image_url":"https://i.example.com/p","tags":["hero"],"dependencies":["lucide-react"]}"#.utf8))
        XCTAssertEqual(component.previewURL.absoluteString, "https://www.d1v.ai/compreview/animated-hero")
        XCTAssertEqual(component.dependencies, ["lucide-react"])
        XCTAssertEqual(component.likeCount, 0)

        let skill = try JSONDecoder().decode(CommunitySkill.self, from: Data(#"{"id":410,"slug":"s","name":"Frontend Design","description":"D","publisher":{"login":"yyh211","name":"YYH211","avatar_url":"https://github.com/yyh211.png"},"category":"design","source_tags":["a"],"repo_url":"https://github.com/aiskillstore/marketplace","source_path":"skills/yyh211/frontend-design","version":"0715","risk_level":"content_only"}"#.utf8))
        XCTAssertEqual(skill.publisher?.displayName, "YYH211")
        XCTAssertEqual(skill.sourceURL?.absoluteString, "https://github.com/aiskillstore/marketplace/tree/HEAD/skills/yyh211/frontend-design")
    }

    func testLikeStateAcceptsBothKeys() throws {
        XCTAssertTrue(try JSONDecoder().decode(LikeState.self, from: Data(#"{"liked":true,"like_count":5}"#.utf8)).isLiked)
        let state = try JSONDecoder().decode(LikeState.self, from: Data(#"{"is_liked":false}"#.utf8))
        XCTAssertFalse(state.isLiked)
        XCTAssertNil(state.likeCount)
    }

    func testActivityTotals() throws {
        let activity = try JSONDecoder().decode(PromptActivity.self, from: Data(#"{"start_date":"2026-11-29","end_date":"2026-12-02","days":4,"counts":[{"date":"2026-11-29","count":0},{"date":"2026-11-30","count":"3"},{"date":"2026-12-01","count":2},{"date":"2026-12-02","count":0}]}"#.utf8))
        XCTAssertEqual(activity.total, 5)
        XCTAssertEqual(activity.activeDays, 2)
    }
}

final class LocalFolderTests: XCTestCase {
    func testProjectFileParsing() {
        let toml = """
        # written by d1v
        version = 1
        project_id = "proj_abc123"
        workspace_id = "ws_abc123"
        project_name = "My \\"App\\""   # display name
        git_enabled = true
        default_branch = "main"
        remote_url = "git@github.com:d1vai/app.git"

        [other]
        project_id = "ignored"
        """
        let file = D1VProjectFile.parse(toml)
        XCTAssertEqual(file?.projectId, "proj_abc123")
        XCTAssertEqual(file?.workspaceId, "ws_abc123")
        XCTAssertEqual(file?.projectName, "My \"App\"")
        XCTAssertEqual(file?.defaultBranch, "main")
        XCTAssertEqual(file?.remoteURL, "git@github.com:d1vai/app.git")
        XCTAssertNil(D1VProjectFile.parse("version = 1\nworkspace_id = \"w\""))
        XCTAssertNil(D1VProjectFile.parse(""))
    }

    func testExclusionRules() {
        for directory in [".git", "node_modules", ".venv", "dist", "build", "target", "__pycache__", ".next"] {
            XCTAssertTrue(FolderArchiver.isExcluded(name: directory, isDirectory: true), directory)
        }
        XCTAssertFalse(FolderArchiver.isExcluded(name: "src", isDirectory: true))
        XCTAssertFalse(FolderArchiver.isExcluded(name: "build", isDirectory: false))
        XCTAssertTrue(FolderArchiver.isExcluded(name: ".DS_Store", isDirectory: false))
        XCTAssertTrue(FolderArchiver.isSecretsFile(".env"))
        XCTAssertTrue(FolderArchiver.isSecretsFile(".env.local"))
        XCTAssertTrue(FolderArchiver.isSecretsFile(".ENV.production"))
        XCTAssertFalse(FolderArchiver.isSecretsFile(".env.example"))
        XCTAssertFalse(FolderArchiver.isSecretsFile("env.ts"))
        XCTAssertFalse(FolderArchiver.isSecretsFile(".envrc"))
    }

    func testArchiveSkipsExcludedContent() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("d1v-archive-\(UUID().uuidString)/my-app", isDirectory: true)
        defer { try? fileManager.removeItem(at: root.deletingLastPathComponent()) }
        let files = [
            "package.json": "{}", "src/index.ts": String(repeating: "export const a = 1;\n", count: 40), ".env": "SECRET=1", ".env.example": "SECRET=",
            "node_modules/pkg/index.js": "x", ".git/HEAD": "ref", "build/out.js": "y", "docs/build.md": "kept", ".DS_Store": "z",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        let collected = try FolderArchiver.collect(in: root)
        XCTAssertEqual(collected.files, [".env.example", "docs/build.md", "package.json", "src/index.ts"])
        XCTAssertEqual(collected.skipped, [".env"])

        let archive = try FolderArchiver.archive(folder: root)
        XCTAssertEqual(archive.fileCount, 4)
        let entries = try ZipReader.entries(in: archive.data)
        XCTAssertEqual(entries.keys.sorted(), ["my-app/.env.example", "my-app/docs/build.md", "my-app/package.json", "my-app/src/index.ts"])
        XCTAssertEqual(entries["my-app/src/index.ts"], Data(files["src/index.ts"]!.utf8))
        XCTAssertEqual(entries["my-app/package.json"], Data("{}".utf8))
    }

    func testEmptyFolderFails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("d1v-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try FolderArchiver.archive(folder: root)) {
            XCTAssertEqual($0 as? FolderArchiver.Failure, .empty)
        }
    }

    func testRecentFoldersKeepNewestFirstWithoutDuplicates() throws {
        let suite = "d1v-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("d1v-recent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let folders = try ["a", "b"].map { name -> URL in
            let url = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let store = RecentFolders(defaults: defaults)
        store.remember(folders[0])
        store.remember(folders[1])
        store.remember(folders[0])
        XCTAssertEqual(store.load().map(\.name), ["a", "b"])
        store.clear()
        XCTAssertTrue(store.load().isEmpty)
    }

    #if os(macOS)
    func testWorkspaceStatusParsing() {
        let ok = D1VCLI.parseWorkspaceStatus(.init(exitCode: 0, stdout: #"{"ok":true,"code":"workspace_bound","message":"Bound","data":{"project_id":"p1","git":{"branch":"main","dirty":false}}}"#, stderr: ""))
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.code, "workspace_bound")
        XCTAssertEqual(ok.details.map(\.key), ["git.branch", "git.dirty", "project_id"])
        XCTAssertEqual(ok.details.first { $0.key == "git.dirty" }?.value, "false")

        XCTAssertEqual(D1VCLI.parseWorkspaceStatus(.init(exitCode: 2, stdout: "", stderr: "error: unrecognized subcommand 'workspace'")).code, "workspace_cli_unsupported")
        XCTAssertEqual(D1VCLI.parseWorkspaceStatus(.init(exitCode: 1, stdout: "", stderr: "boom")).message, "boom")
        XCTAssertEqual(D1VCLI.parseWorkspaceStatus(.init(exitCode: 0, stdout: "not json", stderr: "")).code, "workspace_cli_invalid_json")
        XCTAssertTrue(D1VCLI.candidatePaths(home: "/Users/t", environmentPath: "/opt/bin:/usr/local/bin").contains("/opt/bin/d1v"))
        XCTAssertEqual(D1VCLI.candidatePaths(home: "/Users/t", environmentPath: nil).first, "/Users/t/.d1v/bin/d1v")
    }
    #endif
}

/// Minimal ZIP reader for the tests: walks local file headers and inflates each entry.
enum ZipReader {
    static func entries(in archive: Data) throws -> [String: Data] {
        var result: [String: Data] = [:]
        var offset = 0
        func u16(_ at: Int) -> Int { Int(archive[at]) | Int(archive[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        while offset + 30 <= archive.count, u32(offset) == 0x0403_4B50 {
            let method = u16(offset + 8)
            let compressedSize = u32(offset + 18)
            let size = u32(offset + 22)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            let name = String(decoding: archive[nameStart..<nameStart + nameLength], as: UTF8.self)
            let bodyStart = nameStart + nameLength + extraLength
            let body = Data(archive[bodyStart..<bodyStart + compressedSize])
            if method == 0 {
                result[name] = body
            } else {
                var output = Data(count: max(size, 1))
                let written = output.withUnsafeMutableBytes { destination in
                    body.withUnsafeBytes { source in
                        compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size,
                                                  source.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB)
                    }
                }
                XCTAssertEqual(written, size, name)
                result[name] = output.prefix(size)
            }
            offset = bodyStart + compressedSize
        }
        XCTAssertEqual(u32(offset), 0x0201_4B50, "central directory follows the entries")
        return result
    }
}
