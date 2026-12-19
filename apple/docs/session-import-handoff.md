# 交接：把 Claude Code / Codex 会话导入 D1V（每个会话只导最近 20 条对话）

## 目标
在 D1V macOS 应用里，把本机 Claude Code 和 Codex 的会话导入为 D1V 本地会话。每个来源会话只取**最近 20 条可识别的对话**（用户提问和助手的文字回复，不含工具调用、思考、系统注入内容）。导入后的会话出现在侧栏对应项目下，能查看，也能直接接着聊。

入口已经做好（提交 `2e594c3`）：侧栏 Sessions 标题右侧的导入图标，以及 New Session 页右上角的 “Import Sessions”。两者都打开 `apple/D1V/Features/Workbench/SessionImport.swift` 里的 `SessionImportSheet`，现在只显示两个来源找到的会话数，并提示“后续版本提供”。你要做的是让它真正能导入。

## 为什么只导 20 条更容易
- **不用映射工具。** Claude Code 的工具（Bash、MCP、Agent…）和 Codex 的 `exec`（一段 JS 再调工具）跟 D1V 的工具名对不上。只导文字，就没有工具调用和结果要配对，续聊时也不会因为历史里有 D1V 没有的工具而出错。
- **不用读完整个文件。** Claude Code 单个会话中位 15 MB、最大 300 MB；Codex 有 2.7 GB，其中约 1.1 GB 是界面用的重复记录。从文件末尾倒着读行，凑够 20 条就停。
- **不用处理思考签名和压缩。** 思考内容不导入，也不用把对方的压缩摘要转成 D1V 的。

## D1V 这边已有的
- 存储：`~/Library/Application Support/ai.d1v/local/d1vd.sqlite`，`sessions` 表加 `events` 表（`d1v-cli/d1v-store/src/lib.rs`）。
- 事件类型在 `d1v-cli/d1v-proto/src/event.rs`。要用到 `Message { source: MessageSource::User, text }`、`TurnStarted { turn_id }`、`AssistantText { turn_id, text }`、`TurnFinished { turn_id, outcome, usage }`。
- 模型的上下文由事件重建（`d1v-agent/src/history.rs` 的 `History::build`）。`d1v-agent/src/fork.rs` 的 `seed` 会丢掉没有 `TurnFinished` 的回合，所以**每一问一答都必须是一个完整回合**：Message → TurnStarted → AssistantText → TurnFinished(completed)。
- 照搬的模板：`d1v-daemon/src/rpc.rs` 的 `seeded_session`（分叉用）。它先 `store.create_session(NewSession{…})`，再 `store.append_event_batch(&id, events)`，失败就把半成品归档。导入走同一条路。

## 要做的

### 1. daemon（Rust，`d1v-cli`）
- 新模块 `d1v-agent/src/import/`，里面放 `mod.rs`、`claude_code.rs`、`codex.rs`。
  - `scan(source) -> Vec<ImportCandidate>`：每个候选有 `source_id`、`title`、`cwd`、`updated_at`、`message_count_estimate`。
  - `read_last(path, n=20) -> ImportedConversation`：返回 `cwd`、`title`、有序的 `[(role, text, at)]`。
- 新 RPC：`sessions.import_scan {source}` 和 `sessions.import {source, source_ids: [..]}`，常量加在 `d1v-proto/src/method.rs`，参数和结果类型放在 `d1v-proto`。
  - `sessions.import` 对每个会话：读最近 20 条 → 按“用户一条 + 助手若干条”组成回合 → 生成事件 → `create_session` + `append_event_batch`。
  - 回合 id 用 `turn_` 加新的 ULID。`TurnFinished` 的 usage 填 0。
  - 第一条事件前面加一条 `Message { source: System }` 说明来源，例如 “Imported from Claude Code: last 20 messages of <title>, <date>.”。
- 防重复：store 加 migration 6，`ALTER TABLE sessions ADD COLUMN imported_from TEXT`，并建唯一索引，存 `claude-code:<sessionId>` 或 `codex:<id>`。已导入过的，scan 时标出来，import 时跳过。
- 新会话的字段：`cwd` 用来源记录的工作目录，目录不存在就退回用户主目录；`title` 用来源标题，没有就取第一条提问的前 40 个字，`title_source = User`；模型、服务商和权限预设按该目录新建会话的默认值，和 `sessions.create` 一致。
- CLI 加 `d1v sessions import --from claude-code|codex [--all|<id>…] [--dry-run]`，方便不开 App 测。

### 2. 两种来源怎么解析（倒序读行，认不出的行跳过，不要因为一行坏掉整个失败）
**Claude Code**：`~/.claude/projects/<目录名>/<sessionId>.jsonl`。
- 跳过 `subagents/` 子目录。
- 只看 `type` 是 `user` 或 `assistant`、并且 `isSidechain != true` 的行。
- 用户提问：`message.content` 是字符串；或者是数组，但只取其中 `type:"text"` 的部分。去掉以 `<system-reminder>`、`<command-name>`、`<local-command-` 开头的块，剩下的为空就跳过。`content` 里有 `tool_result` 的行是工具结果，跳过。
- 助手回复：`message.content` 里 `type:"text"` 的部分拼起来；只有 `thinking` 或 `tool_use` 的行跳过。同一回合里连续的助手文字合并成一条。
- `cwd`、`gitBranch`、`timestamp` 在每行上都有。标题：同目录或文件里如果有 `type:"summary"` 的行，用它的 `summary`；没有就用第一条提问。
- 这台 Mac 上的记录里有很多内部类型（`attachment`、`api-request*`、`data-flow-records`），一律忽略。

**Codex**：`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`。
- 第一行 `type:"session_meta"`，取 `payload.cwd` 和 `payload.id`。**不要**带走 `creator_user_id` 和 `creator_account_id`。
- 只看 `type:"response_item"` 并且 `payload.type:"message"` 的行：
  - `role:"user"`：取 `content[].type == "input_text"` 的文字，跳过以 `<environment_context>`、`<user_instructions>`、`<permissions` 开头的注入内容。
  - `role:"assistant"`：取 `output_text`。
  - `role:"developer"`：跳过。
- `event_msg:*`、`world_state`、`turn_context`、`token_*` 都跳过，它们占了大部分体积。

### 3. App（Swift，`d1vai_app/apple`）
- `LocalAgentClient` / `LocalAgentStore` 加 `importScan(source:)` 和 `importSessions(source:ids:)`。
- `SessionImportSheet` 改成：两个来源各一个分组，列出候选（标题、项目、最近更新时间、是否已导入），可以全选或单选，然后点 “Import”。导入时显示进度，完成后刷新侧栏并选中第一个导入的会话。
- 只有直接分发版能读 `~/.claude` 和 `~/.codex`。App Store 版是沙盒，读不到这两个目录，入口要隐藏，或者提示到直接分发版里用。
- 新增的界面文字要在 `Localizable.xcstrings` 里加简体中文。

## 测试
- Rust 单元测试：每种来源做一个小样本 jsonl 放在测试夹具里，覆盖正常对话、混杂内部行、坏行、只有工具的回合、system-reminder 注入、超过 20 条只取最后 20 条。断言生成的事件序列，以及 `fork::seed` 之后回合数正确，证明续聊时历史完整。
- 集成测试：仿照 `d1v-daemon/tests/sessions_options.rs`，用临时目录当 HOME，调 `sessions.import`，再 `events.list` 核对；导入同一个会话两次，第二次应该跳过。
- 性能：对本机最大的 Claude Code 文件（约 300 MB）跑 `--dry-run`，读到 20 条应在 1 秒内完成，不能整文件读进内存。
- App：调试版里打开导入窗口，导入 2–3 个会话，确认侧栏位置、标题、内容正确，并能发一条新消息继续。测试一分钟内完成，不走麦克风，不打扰用户正在用的应用。

## 完成标准
- 两个来源都能列出并导入，每个会话 ≤ 20 条文字消息，重复导入会跳过。
- 导入的会话能直接续聊，模型能看到这 20 条历史。
- 单元测试、集成测试、`xcodebuild test` 全部通过。按 `d1vai_app/AGENTS.md`，一批做完后用 `scripts/build_dmg_apple_silicon.sh --install --app-only` 公证并安装到本机，在已安装的 App 里确认。
- 提交信息用英文，推送到当前分支。
