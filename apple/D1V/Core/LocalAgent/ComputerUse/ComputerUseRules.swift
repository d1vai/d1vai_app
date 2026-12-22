#if os(macOS)
import CoreGraphics
import Foundation

@_exported import MacControl

extension ComputerUseRules {
    // MARK: Descriptors

    public static var registration: LocalProvidersRegisterParams {
        LocalProvidersRegisterParams(provider: provider, tools: descriptors)
    }

    static let appArgument: JSONValue = .object([
        "type": "string",
        "description": "The app: its name as computer_list_apps shows it (\"Notes\") or its bundle id (\"com.apple.Notes\").",
    ])

    static let windowArgument: JSONValue = .object([
        "type": "string",
        "description": "Optional: which window, by title or by index from computer_list_apps (\"0\" is the frontmost of the app). Default: the app's main window.",
    ])

    public static let descriptors: [LocalToolDescriptor] = [
        LocalToolDescriptor(
            name: listApps,
            description: """
            Lists the apps running on the user's Mac with their windows, and whether this session may use them. \
            Use it before the other computer_* tools. Prefer a dedicated tool when there is one: shell commands for files \
            and terminals, chrome_* tools for web pages in Chrome. Computer use is for native apps.
            """,
            parameters: .object(["type": "object", "properties": .object([:])]),
            readOnly: true),
        LocalToolDescriptor(
            name: requestAccess,
            description: """
            Asks the user to let this session use some apps (read their windows and act in them). Needed once per app \
            and session before computer_snapshot, computer_screenshot or computer_act. Say in `reason` what you will do. \
            Terminals, password managers, D1V itself and system security prompts are never available.
            """,
            parameters: .object([
                "type": "object",
                "properties": .object([
                    "apps": .object(["type": "array", "items": .object(["type": "string"]), "description": "App names or bundle ids."]),
                    "reason": .object(["type": "string", "description": "One sentence the user reads: what you will do in these apps."]),
                ]),
                "required": .array(["apps", "reason"]),
            ]),
            readOnly: false),
        LocalToolDescriptor(
            name: snapshot,
            description: """
            Reads an app window's accessibility tree as an outline: one line per element with its role, name and value. \
            Elements you can act on carry a ref like [e12]; pass it to computer_act. Cheaper and more exact than a \
            screenshot, so start here. `query` keeps only elements whose text matches (and the path to them). By default subsequent reads return changes. Set full=true for a complete outline. Refs stay \
            valid until the next snapshot of the same app. The app keeps running in the background; the user's cursor \
            and focus are not touched.
            """,
            parameters: .object([
                "type": "object",
                "properties": .object([
                    "app": appArgument,
                    "window": windowArgument,
                    "full": .object(["type": "boolean"]),
                    "query": .object(["type": "string", "description": "Optional: case-insensitive text to look for."]),
                    "screenshot": .object(["type": "boolean", "description": "Also return a screenshot of the window. Default false."]),
                ]),
                "required": .array(["app"]),
            ]),
            readOnly: true),
        LocalToolDescriptor(
            name: screenshot,
            description: """
            A picture of one app window, even when it is behind other windows. x,y for computer_act refer to this \
            image's pixels (0,0 is the window's top-left). Use it when the outline does not show what you need \
            (canvases, images, custom controls).
            """,
            parameters: .object([
                "type": "object",
                "properties": .object(["app": appArgument, "window": windowArgument]),
                "required": .array(["app"]),
            ]),
            readOnly: true),
        LocalToolDescriptor(
            name: act,
            description: """
            Acts in an app window in the background: one action, or up to 20 in `actions` (run in order, stopping at the \
            first failure). Actions:
            - click / double_click: `ref` from computer_snapshot (preferred), or `x`,`y` in screenshot pixels.
            - type: `text`, into `ref` (at its caret, or at the end of a one-line field) or into the focused element, \
            replacing any selected text. Never into password fields.
            - set_value: replace the value of `ref` (text fields, sliders, checkboxes with "1"/"0"), or choose an item of a \
            pop-up or menu button by its title.
            - copy: returns the selected text of the focused field (the user's clipboard is never used).
            - press: `keys`, a key or chord, e.g. "return", "delete", "cmd+a", "cmd+z", "cmd+s". The app stays in the \
            background, so prefer click on a `ref`, set_value and menu. Editing keys (select all, copy, cut, delete, \
            arrows, return) and menu shortcuts are done through Accessibility; other keys are sent as events and may \
            not apply. There is no paste: use type. Undo (cmd+z) may not apply to text changed this way; fix the text \
            with set_value instead.
            - scroll: `direction` up/down/left/right, `amount` in lines (default 5), at `ref` or `x`,`y` or the window's center.
            - menu: `menu`, a path in the app's menu bar, e.g. ["File", "New Note"].
            - launch: start the app (in the background) if it is not running.
            - wait: `ms`, at most 5000.
            There is no right_click: use menu. Do not click pop-ups: use set_value. If the user is using the app, the action \
            waits a moment, then is refused. The user is asked before sending, deleting or paying. \
            An unconfirmed action pauses a batch. Re-read with computer_snapshot before continuing. Never blindly repeat it.
            """,
            parameters: .object([
                "type": "object",
                "properties": .object([
                    "app": appArgument,
                    "window": windowArgument,
                    "action": .object(["type": "string", "enum": .array(ComputerAction.Kind.allCases.map { .string($0.rawValue) })]),
                    "ref": .object(["type": "string"]),
                    "x": .object(["type": "number"]),
                    "y": .object(["type": "number"]),
                    "text": .object(["type": "string"]),
                    "keys": .object(["type": "string"]),
                    "direction": .object(["type": "string", "enum": .array(["up", "down", "left", "right"])]),
                    "amount": .object(["type": "number"]),
                    "menu": .object(["type": "array", "items": .object(["type": "string"])]),
                    "ms": .object(["type": "number"]),
                    "actions": .object(["type": "array", "items": .object(["type": "object"]), "description": "Several actions, each with the fields above."]),
                ]),
                "required": .array(["app"]),
            ]),
            readOnly: false),
    ]
}

extension ComputerAction {
    /// The actions of one call: `actions`, or the top-level fields as one action.
    public static func parse(_ arguments: JSONValue) throws -> [ComputerAction] {
        if let list = arguments["actions"]?.arrayValue {
            guard !list.isEmpty else { throw ComputerUseError.invalid("`actions` is empty.") }
            guard list.count <= ComputerUseRules.maxActions else {
                throw ComputerUseError.invalid("At most \(ComputerUseRules.maxActions) actions per call.")
            }
            return try list.enumerated().map { index, item in
                do { return try ComputerAction(item) } catch ComputerUseError.invalid(let message) {
                    throw ComputerUseError.invalid("Action \(index + 1): \(message)")
                }
            }
        }
        return [try ComputerAction(arguments)]
    }

    public init(_ json: JSONValue) throws {
        guard let name = json["action"]?.stringValue else {
            throw ComputerUseError.invalid("Give `action` (\(Kind.allCases.map(\.rawValue).joined(separator: ", "))).")
        }
        guard let kind = Kind(rawValue: name) else {
            throw ComputerUseError.invalid("Unknown action \"\(name)\".")
        }
        self.init(kind: kind)
        ref = json["ref"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        if let x = json["x"]?.number, let y = json["y"]?.number {
            point = CGPoint(x: x, y: y)
        }
        text = json["text"]?.stringValue
        keys = nil
        direction = nil
        amount = max(1, min(json["amount"]?.intValue ?? 5, 50))
        menu = json["menu"]?.arrayValue?.compactMap(\.stringValue) ?? []
        milliseconds = max(0, min(json["ms"]?.intValue ?? 500, 5_000))
        switch kind {
        case .click, .doubleClick, .rightClick:
            guard ref != nil || point != nil else { throw ComputerUseError.invalid("\(name) needs `ref` or `x` and `y`.") }
        case .type:
            guard let text, !text.isEmpty else { throw ComputerUseError.invalid("type needs `text`.") }
        case .setValue:
            guard ref != nil, text != nil else { throw ComputerUseError.invalid("set_value needs `ref` and `text`.") }
        case .press:
            guard let raw = json["keys"]?.stringValue else { throw ComputerUseError.invalid("press needs `keys`, like \"cmd+s\".") }
            keys = try KeyChord(raw)
        case .scroll:
            let raw = json["direction"]?.stringValue ?? "down"
            guard let direction = Direction(rawValue: raw) else { throw ComputerUseError.invalid("direction must be up, down, left or right.") }
            self.direction = direction
        case .menu:
            guard !menu.isEmpty else { throw ComputerUseError.invalid("menu needs `menu`, a path like [\"File\", \"Save\"].") }
        case .launch, .wait, .copy:
            break
        }
    }

}

extension JSONValue {
    var number: Double? {
        switch self {
        case .number(let value): return value
        case .string(let text): return Double(text)
        default: return nil
        }
    }
}

#endif
