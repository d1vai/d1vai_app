import Foundation

/// Builds a `multipart/form-data` body.
public struct MultipartForm: Sendable {
    public struct File: Sendable {
        public let field: String
        public let filename: String
        public let contentType: String
        public let data: Data

        public init(field: String = "file", filename: String, contentType: String, data: Data) {
            self.field = field
            self.filename = filename
            self.contentType = contentType
            self.data = data
        }
    }

    public let boundary: String
    public var fields: [String: String]
    public var files: [File]

    public init(fields: [String: String] = [:], files: [File] = [], boundary: String = "d1v-\(UUID().uuidString)") {
        self.fields = fields
        self.files = files
        self.boundary = boundary
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public func encoded() -> Data {
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }

        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(Self.escape(name))\"\r\n\r\n")
            append("\(value)\r\n")
        }
        for file in files {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(Self.escape(file.field))\"; filename=\"\(Self.escape(file.filename))\"\r\n")
            append("Content-Type: \(file.contentType)\r\n\r\n")
            body.append(file.data)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        return body
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }
}
