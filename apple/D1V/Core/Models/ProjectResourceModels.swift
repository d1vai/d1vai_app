import Foundation

// MARK: - Environment variables

/// Which set of variables an env-var request addresses (`environment` query parameter).
public enum EnvScope: String, CaseIterable, Identifiable, Sendable {
    case dev, prod
    public var id: String { rawValue }
}

/// One entry of `GET /api/projects/{projectId}/env-vars`.
public struct ProjectEnvVar: Decodable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var key: String
    /// `***` unless values were requested (development only).
    public var value: String
    public var valuePreview: String?
    public var summary: String?
    public var isSensitive: Bool
    public var environment: String
    /// `platform` (managed by D1V) or `user`.
    public var source: String
    public var isLocked: Bool
    public var updatedAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, key, value, environment, source
        case valuePreview = "value_preview"
        case summary = "description"
        case isSensitive = "is_sensitive"
        case isEncrypted = "is_encrypted"
        case isLocked = "is_locked"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        key = c.lenientString(.key) ?? ""
        value = c.lenientString(.value) ?? ""
        valuePreview = c.lenientString(.valuePreview)
        summary = c.lenientString(.summary)
        isSensitive = c.lenientBool(.isSensitive) ?? c.lenientBool(.isEncrypted) ?? false
        environment = c.lenientString(.environment) ?? "dev"
        source = c.lenientString(.source) ?? "user"
        isLocked = c.lenientBool(.isLocked) ?? false
        updatedAt = c.lenientString(.updatedAt)
    }

    public var scope: EnvScope { EnvScope(rawValue: environment) ?? (environment.hasPrefix("prod") ? .prod : .dev) }
    public var isPlatformManaged: Bool { source == "platform" }
    public var canEdit: Bool { !isLocked }

    /// True when the server did not send the real value.
    public var isMasked: Bool { value.isEmpty || value == "***" }

    /// The masked preview (`sk-***abc`) when there is one, otherwise the value as sent.
    public var maskedText: String {
        let preview = (valuePreview ?? "").trimmingCharacters(in: .whitespaces)
        if isMasked { return preview.isEmpty ? "••••••••" : preview }
        return value
    }
}

public struct EnvVarInput: Encodable, Sendable {
    public var key: String
    public var value: String
    public var description: String?
    public var isSensitive: Bool

    private enum CodingKeys: String, CodingKey {
        case key, value, description
        case isSensitive = "is_sensitive"
    }
}

public struct EnvVarPatch: Encodable, Sendable {
    public var value: String?
    public var description: String?
    public var isSensitive: Bool?

    private enum CodingKeys: String, CodingKey {
        case value, description
        case isSensitive = "is_sensitive"
    }
}

public struct EnvExport: Decodable, Sendable {
    public var content: String
    public var filename: String

    private enum CodingKeys: String, CodingKey { case content, filename }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = c.lenientString(.content) ?? ""
        filename = c.lenientString(.filename) ?? ".env"
    }
}

public struct EnvImportRequest: Encodable, Sendable {
    public var envContent: String
    public var overwrite: Bool

    private enum CodingKeys: String, CodingKey {
        case envContent = "env_content"
        case overwrite
    }
}

public struct EnvImportResult: Decodable, Equatable, Sendable {
    public var created: Int
    public var updated: Int
    public var skipped: Int
    public var total: Int

    private enum CodingKeys: String, CodingKey { case created, updated, skipped, total }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        created = c.lenientInt(.created) ?? 0
        updated = c.lenientInt(.updated) ?? 0
        skipped = c.lenientInt(.skipped) ?? 0
        total = c.lenientInt(.total) ?? 0
    }
}

public struct EnvSyncResult: Decodable, Equatable, Sendable {
    public var devCount: Int
    public var prodCount: Int
    public var devUpToDate: Bool
    public var prodUpToDate: Bool

    private enum CodingKeys: String, CodingKey {
        case devCount = "dev_local_env_count"
        case prodCount = "prod_local_env_count"
        case devUpToDate = "dev_up_to_date"
        case prodUpToDate = "prod_up_to_date"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devCount = c.lenientInt(.devCount) ?? 0
        prodCount = c.lenientInt(.prodCount) ?? 0
        devUpToDate = c.lenientBool(.devUpToDate) ?? false
        prodUpToDate = c.lenientBool(.prodUpToDate) ?? false
    }
}

/// Reads `.env` text the way the server's batch import does, so the sheet can preview the result.
public enum DotEnv {
    public struct Entry: Equatable, Sendable {
        public var key: String
        public var value: String
    }

    /// Letters, digits, `_` and `-`; must not start with a digit.
    public static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        return key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Skips blank lines and comments, accepts an `export ` prefix, and strips matching quotes.
    /// A later assignment of the same key wins.
    public static func parse(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        var index: [String: Int] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).uppercased()
            guard isValidKey(key) else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
                value = String(value.dropFirst().dropLast())
            } else if let comment = value.range(of: " #") {
                value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            if let existing = index[key] {
                entries[existing].value = value
            } else {
                index[key] = entries.count
                entries.append(Entry(key: key, value: value))
            }
        }
        return entries
    }
}

// MARK: - Database

public struct DatabaseColumn: Decodable, Hashable, Identifiable, Sendable {
    public var name: String
    public var dataType: String
    public var isNullable: Bool
    public var defaultValue: String?
    public var isPrimaryKey: Bool

    public var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name
        case dataType = "data_type"
        case isNullable = "is_nullable"
        case defaultValue = "default"
        case isPrimaryKey = "is_primary_key"
    }

    public init(name: String, dataType: String = "text", isNullable: Bool = true, defaultValue: String? = nil, isPrimaryKey: Bool = false) {
        self.name = name
        self.dataType = dataType
        self.isNullable = isNullable
        self.defaultValue = defaultValue
        self.isPrimaryKey = isPrimaryKey
    }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.init(name: name)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.lenientString(.name) ?? "",
            dataType: c.lenientString(.dataType) ?? "text",
            isNullable: c.lenientBool(.isNullable) ?? true,
            defaultValue: c.lenientString(.defaultValue),
            isPrimaryKey: c.lenientBool(.isPrimaryKey) ?? false
        )
    }

    public enum Kind: Sendable { case integer, decimal, boolean, json, text }

    public var kind: Kind {
        let type = dataType.lowercased()
        if type.contains("int") || type.contains("serial") { return .integer }
        if ["numeric", "decimal", "real", "double precision", "money"].contains(where: type.contains) { return .decimal }
        if type.hasPrefix("bool") { return .boolean }
        if type.contains("json") || type.hasSuffix("[]") || type == "array" { return .json }
        return .text
    }

    /// True when the database fills the value in (serial, `now()`, `gen_random_uuid()` …).
    public var hasDefault: Bool { !(defaultValue ?? "").isEmpty }
}

public struct DatabaseTable: Decodable, Hashable, Identifiable, Sendable {
    public var schema: String
    public var name: String
    public var kind: String
    public var columns: [DatabaseColumn]
    public var primaryKey: [String]
    public var rowCount: Int?

    public var id: String { "\(schema).\(name)" }
    public var isView: Bool { kind.lowercased().contains("view") }

    private enum CodingKeys: String, CodingKey {
        case schema, name, kind, columns
        case schemaName = "schema_name"
        case tableName = "table_name"
        case primaryKey = "primary_key"
        case rowCount = "row_count"
    }

    public init(schema: String = "public", name: String, columns: [DatabaseColumn], primaryKey: [String] = [], rowCount: Int? = nil) {
        self.schema = schema
        self.name = name
        self.kind = "BASE TABLE"
        self.columns = columns
        self.primaryKey = primaryKey
        self.rowCount = rowCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = c.lenientString(.schema) ?? c.lenientString(.schemaName) ?? "public"
        name = c.lenientString(.name) ?? c.lenientString(.tableName) ?? ""
        kind = c.lenientString(.kind) ?? "BASE TABLE"
        columns = (try? c.decodeIfPresent([DatabaseColumn].self, forKey: .columns)) ?? []
        let declared = (try? c.decodeIfPresent([String].self, forKey: .primaryKey)) ?? []
        primaryKey = declared.isEmpty ? columns.filter(\.isPrimaryKey).map(\.name) : declared
        rowCount = c.lenientInt(.rowCount)
    }
}

public struct DatabaseSchema: Decodable, Sendable {
    public var tables: [DatabaseTable]

    private enum CodingKeys: String, CodingKey { case tables }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tables = ((try? c.decodeIfPresent([DatabaseTable].self, forKey: .tables)) ?? []).filter { !$0.name.isEmpty }
    }
}

public struct DatabaseBranch: Decodable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var parentId: String?
    public var isPrimary: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, primary
        case parentId = "parent_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenientString(.name) ?? ""
        parentId = c.lenientString(.parentId)
        isPrimary = c.lenientBool(.primary) ?? false
    }
}

/// A table row with a stable identity for lists and tables.
public struct DatabaseRow: Identifiable, Hashable, Sendable {
    public var id: Int
    public var values: [String: JSONValue]

    public init(id: Int, values: [String: JSONValue]) {
        self.id = id
        self.values = values
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public struct RowMutationBody: Encodable, Sendable {
    public var `where`: [String: JSONValue]?
    public var values: [String: JSONValue]?
    public var environment: String
}

/// Converts between table cells and the text shown or typed in the app.
public enum DatabaseValue {
    /// Text for a cell. `nil` stands for SQL NULL.
    public static func text(_ value: JSONValue?) -> String? {
        switch value {
        case .none, .some(.null): return nil
        case .some(.string(let text)): return text
        case .some(.bool(let flag)): return flag ? "true" : "false"
        case .some(.number): return value?.stringValue
        case .some(let other):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(other)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// Parses typed text for a column. Returns `nil` when the text does not fit the column's type.
    public static func json(from text: String, column: DatabaseColumn) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch column.kind {
        case .integer:
            return Int64(trimmed).map { .number(Double($0)) }
        case .decimal:
            return Double(trimmed).map { .number($0) }
        case .boolean:
            switch trimmed.lowercased() {
            case "true", "t", "1", "yes": return .bool(true)
            case "false", "f", "0", "no": return .bool(false)
            default: return nil
            }
        case .json:
            return try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
        case .text:
            return .string(text)
        }
    }

    /// Equality conditions that pick out one row: the primary key when the table has one,
    /// otherwise every scalar column.
    public static func whereClause(for row: DatabaseRow, in table: DatabaseTable) -> [String: JSONValue] {
        let keyed = table.primaryKey.filter { key in
            if let value = row.values[key], value != .null { return true }
            return false
        }
        if !table.primaryKey.isEmpty, keyed.count == table.primaryKey.count {
            return Dictionary(uniqueKeysWithValues: keyed.map { ($0, row.values[$0] ?? .null) })
        }
        return row.values.filter { _, value in
            switch value {
            case .string, .number, .bool: return true
            default: return false
            }
        }
    }
}

/// One project's entry in `GET /api/projects/db/neon-usage`.
public struct DatabaseUsage: Decodable, Sendable {
    public struct Item: Decodable, Sendable {
        public var projectId: String
        public var status: String
        public var totals: [String: Double]

        private enum CodingKeys: String, CodingKey {
            case projectId = "project_id"
            case status, totals
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            projectId = c.lenientString(.projectId) ?? ""
            status = c.lenientString(.status) ?? ""
            let raw = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .totals)) ?? [:]
            totals = raw.compactMapValues { value in
                if case .number(let number) = value { return number }
                return value.stringValue.flatMap(Double.init)
            }
        }
    }

    public var projects: [Item]

    private enum CodingKeys: String, CodingKey { case projects }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = (try? c.decodeIfPresent([Item].self, forKey: .projects)) ?? []
    }
}

/// Usage figures for one project this month.
public struct DatabaseUsageSummary: Equatable, Sendable {
    public var computeSeconds: Double
    public var transferBytes: Double

    public init(totals: [String: Double]) {
        computeSeconds = totals["compute_unit_seconds"] ?? 0
        transferBytes = (totals["public_network_transfer_bytes"] ?? 0) + (totals["private_network_transfer_bytes"] ?? 0)
    }
}

// MARK: - Managed storage

public struct StorageStatus: Decodable, Sendable {
    public var enabled: Bool
    public var provisioned: Bool
    public var writable: Bool
    public var issues: [String]
    public var storedBytes: Double?
    public var downloadBytes: Double?
    public var writeOps: Int?
    public var readOps: Int?

    private enum CodingKeys: String, CodingKey { case enabled, provisioned, writable, issues, usage }
    private enum UsageKeys: String, CodingKey { case storedBytes, downloadBytes, writeOps, readOps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenientBool(.enabled) ?? false
        provisioned = c.lenientBool(.provisioned) ?? false
        writable = c.lenientBool(.writable) ?? false
        issues = (try? c.decodeIfPresent([String].self, forKey: .issues)) ?? []
        if let usage = try? c.nestedContainer(keyedBy: UsageKeys.self, forKey: .usage) {
            storedBytes = usage.lenientDouble(.storedBytes) ?? usage.lenientInt(.storedBytes).map(Double.init)
            downloadBytes = usage.lenientDouble(.downloadBytes) ?? usage.lenientInt(.downloadBytes).map(Double.init)
            writeOps = usage.lenientInt(.writeOps)
            readOps = usage.lenientInt(.readOps)
        }
    }

    public var isReady: Bool { enabled && provisioned }
}

public struct ManagedStorageFile: Decodable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var size: Int?
    public var mimeType: String
    public var visibility: String?
    public var createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, size, mimeType, visibility, createdAt, originalName
        case mimeTypeSnake = "mime_type"
        case originalNameSnake = "original_name"
        case createdAtSnake = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenientString(.originalName) ?? c.lenientString(.originalNameSnake) ?? c.lenientString(.name) ?? id
        size = c.lenientInt(.size)
        mimeType = c.lenientString(.mimeType) ?? c.lenientString(.mimeTypeSnake) ?? ""
        visibility = c.lenientString(.visibility)
        createdAt = c.lenientString(.createdAt) ?? c.lenientString(.createdAtSnake)
    }

    public var isImage: Bool { mimeType.lowercased().hasPrefix("image/") }

    public var systemImage: String {
        let type = mimeType.lowercased()
        if type.hasPrefix("image/") { return "photo" }
        if type.hasPrefix("video/") { return "film" }
        if type.hasPrefix("audio/") { return "waveform" }
        if type.contains("pdf") { return "doc.richtext" }
        if type.contains("zip") || type.contains("tar") || type.contains("compressed") { return "doc.zipper" }
        if type.hasPrefix("text/") || type.contains("json") { return "doc.text" }
        return "doc"
    }
}

public struct ManagedStorageFileList: Decodable, Sendable {
    public var files: [ManagedStorageFile]

    private enum CodingKeys: String, CodingKey { case files }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = ((try? c.decodeIfPresent([ManagedStorageFile].self, forKey: .files)) ?? []).filter { !$0.id.isEmpty }
    }
}

/// Response of the `activate-…` and `ensure` integration calls.
public struct IntegrationActivation: Decodable, Sendable {
    public var project: Project?

    private enum CodingKeys: String, CodingKey { case project }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        project = try? c.decodeIfPresent(Project.self, forKey: .project)
    }
}

/// Response of `POST /api/analytics/{projectId}/init`.
public struct AnalyticsActivation: Decodable, Sendable {
    public var analyticsId: String?

    private enum CodingKeys: String, CodingKey {
        case analyticsId = "analytics_id"
        case websiteId = "umami_website_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        analyticsId = c.lenientString(.analyticsId) ?? c.lenientString(.websiteId)
    }
}
