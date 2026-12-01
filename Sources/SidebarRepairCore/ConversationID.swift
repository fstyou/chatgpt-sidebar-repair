import Foundation

public enum ConversationID {
    private static let uuid = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    private static let mentions = try? NSRegularExpression(pattern: "(?<![0-9a-fA-F])" + uuid + "(?![0-9a-fA-F])")
    static let legacyPrefix = "chatgpt:conversation:"

    public static func parse(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = normalize(value) { return id }
        guard let url = URLComponents(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), ["chatgpt.com", "chat.openai.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/")
        if parts.count == 2, parts[0] == "c" { return normalize(String(parts[1])) }
        if parts.count == 4, parts[0] == "g", parts[2] == "c" { return normalize(String(parts[3])) }
        return nil
    }

    static func normalize(_ value: String) -> String? {
        guard value.utf8.count == 36, value.range(of: "^" + uuid + "$", options: .regularExpression) != nil else {
            return nil
        }
        return value.lowercased()
    }

    static func reference(_ value: String) -> String? {
        if value.hasPrefix(legacyPrefix) { return normalize(String(value.dropFirst(legacyPrefix.count))) }
        return normalize(value)
    }

    static func mentioned(in value: String) -> Set<String> {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return Set(mentions?.matches(in: value, range: range).compactMap {
            Range($0.range, in: value).map { value[$0].lowercased() }
        } ?? [])
    }
}
