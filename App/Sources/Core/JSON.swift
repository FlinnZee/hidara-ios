import Foundation

/// A loosely typed JSON value, for walking YouTube Music's deeply nested answers without a schema.
/// Every step is optional: a missing key gives nil, never a crash, because the shapes change without notice.
typealias JSONObject = [String: Any]

struct JSON {
    let raw: Any?

    init(_ raw: Any?) { self.raw = raw }

    static func parse(_ data: Data) -> JSON {
        JSON(try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    /// Follow keys (String) and indexes (Int); nil as soon as one is missing.
    func at(_ path: Any...) -> JSON { at(path: path) }

    func at(path: [Any]) -> JSON {
        var node: Any? = raw
        for step in path {
            if let key = step as? String, let dict = node as? [String: Any] {
                node = dict[key]
            } else if let index = step as? Int, let list = node as? [Any] {
                node = (index >= 0 && index < list.count) ? list[index] : nil
            } else {
                return JSON(nil)
            }
            if node == nil || node is NSNull { return JSON(nil) }
        }
        return JSON(node)
    }

    subscript(_ key: String) -> JSON { at(key) }

    var exists: Bool { raw != nil && !(raw is NSNull) }
    var obj: [String: Any]? { raw as? [String: Any] }
    var arr: [JSON] { (raw as? [Any])?.map { JSON($0) } ?? [] }
    var isArray: Bool { raw is [Any] }
    var last: JSON { arr.last ?? JSON(nil) }
    var first: JSON { arr.first ?? JSON(nil) }

    var str: String? {
        switch raw {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    var int: Int? {
        switch raw {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    var int64: Int64? {
        switch raw {
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s)
        default: return nil
        }
    }

    var double: Double? {
        switch raw {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    var bool: Bool? {
        switch raw {
        case let n as NSNumber: return n.boolValue
        case let s as String: return s == "true" || s == "1"
        default: return nil
        }
    }

    /// Text from either `{runs: [{text}]}` or `{simpleText}`.
    var text: String? {
        let runs = at("runs")
        if runs.isArray {
            let joined = runs.arr.map { $0.at("text").str ?? "" }.joined()
            return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
        }
        return at("simpleText").str
    }

    /// The first value anywhere below this node stored under `key`, depth first.
    func find(_ key: String) -> JSON {
        JSON(JSON.find(key, in: raw))
    }

    private static func find(_ key: String, in node: Any?) -> Any? {
        if let dict = node as? [String: Any] {
            if let hit = dict[key] { return hit }
            for value in dict.values {
                if let hit = find(key, in: value) { return hit }
            }
        } else if let list = node as? [Any] {
            for value in list {
                if let hit = find(key, in: value) { return hit }
            }
        }
        return nil
    }

    /// Every value stored under `key` anywhere below this node.
    func findAll(_ key: String) -> [JSON] {
        var out: [JSON] = []
        JSON.findAll(key, in: raw, into: &out)
        return out
    }

    private static func findAll(_ key: String, in node: Any?, into out: inout [JSON]) {
        if let dict = node as? [String: Any] {
            for (k, value) in dict {
                if k == key { out.append(JSON(value)) } else { findAll(key, in: value, into: &out) }
            }
        } else if let list = node as? [Any] {
            for value in list { findAll(key, in: value, into: &out) }
        }
    }

    /// Wraps a value under one key, e.g. to hand a bare renderer to a parser that expects its wrapper.
    static func wrap(_ key: String, _ value: JSON) -> JSON { JSON([key: value.raw as Any]) }
}
