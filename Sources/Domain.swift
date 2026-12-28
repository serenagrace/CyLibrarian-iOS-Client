import Foundation

enum JSON: Codable, Hashable, Sendable {
    case object([String: JSON]), array([JSON]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Double.self) { self = .number(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([JSON].self) { self = .array(result) }
        else { self = try .object(value.decode([String: JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case let .bool(item): try value.encode(item)
        case let .number(item): try value.encode(item)
        case let .string(item): try value.encode(item)
        case let .array(items): try value.encode(items)
        case let .object(items): try value.encode(items)
        }
    }

    subscript(_ key: String) -> JSON {
        if case let .object(values) = self { return values[key] ?? .null }
        return .null
    }

    var string: String { if case let .string(value) = self { return value }; return "" }
    var bool: Bool { if case let .bool(value) = self { return value }; return false }
    var int: Int { if case let .number(value) = self { return Int(value) }; return 0 }
    var array: [JSON] { if case let .array(values) = self { return values }; return [] }
    var object: [String: JSON] { if case let .object(values) = self { return values }; return [:] }
    var strings: [String] { array.map(\.string).filter { !$0.isEmpty } }
    var pretty: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }
}

extension JSON {
    static func strings(_ values: [String]) -> JSON { .array(values.map(JSON.string)) }
    static func integer(_ value: Int) -> JSON { .number(Double(value)) }
}

struct LibraryItem: Identifiable, Hashable, Sendable {
    let value: JSON
    var id: String { value["id"].string }
    var name: String { value["name"].string }
    var title: String {
        let title = value["text_title"].string
        return title.isEmpty ? name : title
    }
    var date: String { value["date"].string }
    var isText: Bool { value["kind"].string == "text" }
    var isSeries: Bool { value["is_series"].bool }
    var isVideo: Bool {
        ["mp4", "m4v", "mov", "webm", "mkv", "avi", "mpg", "mpeg", "3gp", "mts", "m2ts", "wmv"]
            .contains(URL(fileURLWithPath: name).pathExtension.lowercased())
    }
}

struct BrowseFilter: Hashable, Sendable {
    var kind = "media"
    var query = ""
    var collection: String?
    var collectionRole: String?
    var contributors: [String] = []
    var tag = ""
    var includeTags: [String] = []
    var excludeTags: [String] = []
    var dateFrom = ""
    var dateTo = ""
    var trash = false
    var deletionSuggested = false

    func arguments(offset: Int, nsfw: Bool, timeline: Bool = false) -> [String: JSON] {
        var values: [String: JSON] = [
            "item_kind": .string(kind), "query": .string(query), "offset": .integer(offset),
            "include_nsfw": .bool(nsfw), "nsfw_only": .bool(nsfw),
        ]
        if !trash {
            values["chronological"] = .bool(kind == "media")
            values["timeline"] = .bool(timeline && kind == "media" && query.isEmpty)
            values["contributors"] = .strings(contributors)
            values["tag"] = .string(tag)
            values["include_tags"] = .strings(includeTags)
            values["exclude_tags"] = .strings(excludeTags)
            values["deletion_suggested"] = .bool(deletionSuggested)
            if let collection { values["collection_id"] = .string(collection) }
            if !dateFrom.isEmpty { values["date_from"] = .string(dateFrom) }
            if !dateTo.isEmpty { values["date_to"] = .string(dateTo) }
        }
        return values
    }
}

enum Selection {
    static func anchor(items: [String], visible: Set<String>, removing: Set<String>) -> String? {
        if let survivor = items.first(where: { visible.contains($0) && !removing.contains($0) }) {
            return survivor
        }
        let start = items.firstIndex(where: { visible.contains($0) }) ?? 0
        return items[..<start].last(where: { !removing.contains($0) })
            ?? items.dropFirst(start).first(where: { !removing.contains($0) })
    }

    static func range(items: [String], selection: Set<String>, from: Int, to: Int) -> Set<String> {
        guard items.indices.contains(from), items.indices.contains(to) else { return selection }
        let range = items[min(from, to)...max(from, to)]
        let add = range.filter { selection.contains($0) }.count * 2 <= range.count
        return add ? selection.union(range) : selection.subtracting(range)
    }
}

enum CanalaveError: LocalizedError {
    case address, configuration, session, response, http(Int), oversized, unavailable, rejected, conflict, editSize
    var errorDescription: String? {
        switch self {
        case .address: "Use an HTTPS origin without a path, credentials, query, or fragment."
        case .configuration: "Save the portal address and contributor in Settings first."
        case .session: "Sign-in failed. Check the portal password or password-free login setting."
        case .response: "Canalave returned an invalid response."
        case let .http(code): "Canalave returned HTTP \(code)."
        case .oversized: "The file exceeds the server's 2 GiB upload limit."
        case .unavailable: "Unable to connect to Canalave. Check the network, VPN, and trusted certificate."
        case .rejected: "The item is no longer available or the action could not be applied."
        case .conflict: "This text changed elsewhere. Copy your edits, cancel, and refresh before saving."
        case .editSize: "A single text edit is limited to 256 KiB. Save a smaller change."
        }
    }
}

struct TextEdit {
    let start: Int
    let deleted: Int
    let replacement: String

    init(before: String, after: String) {
        let old = Array(before.unicodeScalars), new = Array(after.unicodeScalars)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        start = prefix
        deleted = old.count - prefix - suffix
        replacement = String(String.UnicodeScalarView(new[prefix..<(new.count - suffix)]))
    }
}

enum PortalAddress {
    static func validate(_ text: String) throws -> URL {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              let url = parts.url,
              !(text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        else { throw CanalaveError.address }
        var normalized = parts
        normalized.scheme = "https"
        normalized.host = host.lowercased()
        normalized.path = ""
        guard let origin = normalized.url, url.port == nil || (1...65535).contains(url.port!) else {
            throw CanalaveError.address
        }
        return origin
    }
}

