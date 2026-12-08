import Foundation

/// Use as the result type when the response payload is irrelevant.
public struct EmptyResponse: Decodable, Sendable {
    public init() {}
    public init(from decoder: Decoder) throws {}
}

/// Decoding of the backend's `{code, msg, data}` envelope.
///
/// Two response styles exist:
/// 1. `{code, msg, data}` — success only when `code == 0`; business errors usually arrive with HTTP 200.
/// 2. Raw JSON without an envelope — treated as the payload itself.
public enum Envelope {
    private struct Probe: Decodable {
        let code: Int?
        let msg: String?
        let message: String?
        let hasEnvelope: Bool

        private enum CodingKeys: String, CodingKey { case code, msg, message }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hasEnvelope = c.contains(.code) && c.contains(.msg)
            if let int = try? c.decodeIfPresent(Int.self, forKey: .code) {
                code = int
            } else if let text = try? c.decodeIfPresent(String.self, forKey: .code) {
                code = Int(text)
            } else {
                code = nil
            }
            msg = try? c.decodeIfPresent(String.self, forKey: .msg)
            message = try? c.decodeIfPresent(String.self, forKey: .message)
        }
    }

    private struct Body<T: Decodable>: Decodable {
        let data: T?
        private enum CodingKeys: String, CodingKey { case data }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            data = try c.decodeIfPresent(T.self, forKey: .data)
        }
    }

    /// FastAPI-style error bodies: `{"detail": "..."}` or `{"detail": {"code": 1, "msg": "..."}}`.
    private struct Detail: Decodable {
        let code: Int?
        let message: String?

        private enum CodingKeys: String, CodingKey { case detail }
        private enum InnerKeys: String, CodingKey { case code, msg, message }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let text = try? c.decode(String.self, forKey: .detail) {
                code = nil
                message = text
            } else if let inner = try? c.nestedContainer(keyedBy: InnerKeys.self, forKey: .detail) {
                code = try? inner.decodeIfPresent(Int.self, forKey: .code)
                message = (try? inner.decodeIfPresent(String.self, forKey: .msg))
                    ?? (try? inner.decodeIfPresent(String.self, forKey: .message))
            } else {
                code = nil
                message = nil
            }
        }
    }

    public static let decoder = JSONDecoder()

    /// Decodes a response body into `T`, unwrapping the envelope and mapping errors.
    public static func decode<T: Decodable>(_ type: T.Type = T.self, from data: Data, status: Int = 200) throws -> T {
        let probe = try? decoder.decode(Probe.self, from: data)
        let ok = (200..<300).contains(status)

        if let probe, probe.hasEnvelope {
            let code = probe.code ?? -1
            if code != 0 {
                throw APIError.fromBusiness(code: code, message: probe.msg ?? "")
            }
            if !ok {
                throw httpError(status: status, message: probe.msg ?? "")
            }
            do {
                let body = try decoder.decode(Body<T>.self, from: data)
                if let value = body.data { return value }
                if let empty = emptyValue(of: T.self) { return empty }
                throw APIError.decoding(message: "Response has no data")
            } catch let error as APIError {
                throw error
            } catch {
                throw APIError.decoding(message: String(describing: error))
            }
        }

        if !ok {
            if let detail = try? decoder.decode(Detail.self, from: data) {
                if let code = detail.code, code != 0 {
                    throw APIError.fromBusiness(code: code, message: detail.message ?? "")
                }
                if let message = detail.message {
                    throw httpError(status: status, message: message)
                }
            }
            let fallback = probe?.message ?? probe?.msg ?? ""
            throw httpError(status: status, message: fallback)
        }

        if data.isEmpty, let empty = emptyValue(of: T.self) { return empty }
        if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T { return empty }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(message: String(describing: error))
        }
    }

    private static func httpError(status: Int, message: String) -> APIError {
        status == 401 ? .unauthorized(message: message.isEmpty ? nil : message) : .http(status: status, message: message)
    }

    private static func emptyValue<T>(of type: T.Type) -> T? {
        if let empty = EmptyResponse() as? T { return empty }
        if let optional = T.self as? ExpressibleByNilLiteral.Type {
            return optional.init(nilLiteral: ()) as? T
        }
        return nil
    }
}

/// Arbitrary JSON, for request bodies or payloads without a dedicated model.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v):
            if v.rounded() == v, abs(v) < 1e15 { try c.encode(Int64(v)) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    public var stringValue: String? {
        switch self {
        case .string(let v): return v
        case .number(let v): return v.rounded() == v ? String(Int64(v)) : String(v)
        case .bool(let v): return String(v)
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .number(let v): return Int(v)
        case .string(let v): return Int(v)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let v) = self { return v }
        return nil
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }
}

/// Lenient decoding helpers: the backend sometimes sends numbers as strings and vice versa.
extension KeyedDecodingContainer {
    public func lenientString(_ key: Key) -> String? {
        if let v = try? decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return String(v) }
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return String(v) }
        return nil
    }

    public func lenientInt(_ key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let v = try? decodeIfPresent(String.self, forKey: key) { return Int(v) }
        return nil
    }

    public func lenientDouble(_ key: Key) -> Double? {
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(String.self, forKey: key) { return Double(v) }
        return nil
    }

    public func lenientBool(_ key: Key) -> Bool? {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        return nil
    }
}
