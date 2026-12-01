import Foundation

// Spans refer to UTF-8 bytes in the original setting. Unedited members and scalars
// are copied verbatim, including numeric spelling and JSON escape sequences.
struct JSONDocument {
    struct Value {
        let span: Range<Int>
        let kind: Kind

        var object: [Member]? { if case .object(let members) = kind { return members }; return nil }
        var array: [Value]? { if case .array(let elements) = kind { return elements }; return nil }
        var string: String? { if case .string(let value) = kind { return value }; return nil }

        subscript(key: String) -> Value? { object?.first { $0.key == key }?.value }
    }

    enum Kind {
        case object([Member]), array([Value]), string(String), scalar
    }

    struct Member {
        let key: String
        let value: Value
        let span: Range<Int>
    }

    struct Edit {
        let span: Range<Int>
        let replacement: String
    }

    private let bytes: [UInt8]
    let root: Value

    init(_ source: String) throws {
        bytes = Array(source.utf8)
        var parser = Parser(bytes: bytes)
        root = try parser.value()
        parser.skipWhitespace()
        guard parser.index == bytes.count else { throw Self.invalid }
    }

    func text(_ span: Range<Int>) -> String { String(decoding: bytes[span], as: UTF8.self) }

    func applying(_ edits: [Edit]) throws -> String {
        let sorted = edits.sorted { $0.span.lowerBound < $1.span.lowerBound }
        var cursor = 0
        var output: [UInt8] = []
        for edit in sorted {
            guard cursor <= edit.span.lowerBound, edit.span.upperBound <= bytes.count else {
                throw RepairError("JSON 改动范围发生冲突。")
            }
            output += bytes[cursor..<edit.span.lowerBound]
            output += edit.replacement.utf8
            cursor = edit.span.upperBound
        }
        output += bytes[cursor...]
        return String(decoding: output, as: UTF8.self)
    }

    static func removals(_ indices: Set<Int>, from spans: [Range<Int>]) -> [Edit] {
        var edits: [Edit] = []
        var index = 0
        while index < spans.count {
            guard indices.contains(index) else { index += 1; continue }
            let start = index
            repeat { index += 1 } while indices.contains(index)
            let span: Range<Int>
            if index < spans.count {
                span = spans[start].lowerBound..<spans[index].lowerBound
            } else if start > 0 {
                span = spans[start - 1].upperBound..<spans[index - 1].upperBound
            } else {
                span = spans[start].lowerBound..<spans[index - 1].upperBound
            }
            edits.append(Edit(span: span, replacement: ""))
        }
        return edits
    }

    static func inserting(_ payload: [String], before index: Int, in spans: [Range<Int>], container: Value) -> Edit {
        let text = payload.joined(separator: ",")
        if index < spans.count {
            let offset = spans[index].lowerBound
            return Edit(span: offset..<offset, replacement: text + ",")
        }
        let offset = spans.last?.upperBound ?? (container.span.lowerBound + 1)
        return Edit(span: offset..<offset, replacement: (spans.isEmpty ? "" : ",") + text)
    }

    private static var invalid: RepairError { RepairError("JSON 无效、键重复或嵌套过深。") }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        var next: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipWhitespace() {
            while let next, [0x20, 0x09, 0x0a, 0x0d].contains(next) { index += 1 }
        }

        mutating func consume(_ byte: UInt8) -> Bool {
            guard next == byte else { return false }
            index += 1
            return true
        }

        mutating func require(_ byte: UInt8) throws {
            guard consume(byte) else { throw invalid }
        }

        mutating func value(depth: Int = 0) throws -> Value {
            guard depth < 128 else { throw invalid }
            skipWhitespace()
            let start = index
            let kind: Kind
            switch next {
            case 0x7b: kind = .object(try object(depth: depth + 1))
            case 0x5b: kind = .array(try array(depth: depth + 1))
            case 0x22: kind = .string(try string())
            case 0x74: try literal("true"); kind = .scalar
            case 0x66: try literal("false"); kind = .scalar
            case 0x6e: try literal("null"); kind = .scalar
            default: try number(); kind = .scalar
            }
            return Value(span: start..<index, kind: kind)
        }

        mutating func object(depth: Int) throws -> [Member] {
            try require(0x7b)
            skipWhitespace()
            if consume(0x7d) { return [] }
            var members: [Member] = []
            var keys: Set<String> = []
            repeat {
                skipWhitespace()
                let start = index
                let key = try string()
                guard keys.insert(key).inserted else { throw invalid }
                skipWhitespace()
                try require(0x3a)
                let child = try value(depth: depth)
                members.append(Member(key: key, value: child, span: start..<index))
                skipWhitespace()
            } while consume(0x2c)
            try require(0x7d)
            return members
        }

        mutating func array(depth: Int) throws -> [Value] {
            try require(0x5b)
            skipWhitespace()
            if consume(0x5d) { return [] }
            var elements: [Value] = []
            repeat {
                elements.append(try value(depth: depth))
                skipWhitespace()
            } while consume(0x2c)
            try require(0x5d)
            return elements
        }

        mutating func string() throws -> String {
            let start = index
            try require(0x22)
            while let next {
                index += 1
                switch next {
                case 0x22:
                    guard let decoded = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) else {
                        throw invalid
                    }
                    return decoded
                case 0x5c:
                    guard index < bytes.count else { throw invalid }
                    index += 1
                case 0..<0x20: throw invalid
                default: break
                }
            }
            throw invalid
        }

        mutating func literal(_ text: String) throws {
            for byte in text.utf8 { try require(byte) }
        }

        mutating func digits() -> Bool {
            let start = index
            while let next, (0x30...0x39).contains(next) { index += 1 }
            return index > start
        }

        mutating func number() throws {
            _ = consume(0x2d)
            if !consume(0x30) { guard digits() else { throw invalid } }
            if consume(0x2e) { guard digits() else { throw invalid } }
            if consume(0x65) || consume(0x45) {
                if !consume(0x2b) { _ = consume(0x2d) }
                guard digits() else { throw invalid }
            }
        }
    }
}
