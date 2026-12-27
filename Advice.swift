import Foundation

struct Advice: Equatable {
    var kind: SceneKind
    var label: String
    var aperture: Double?
    var shutter: Double?
    var iso: Double?
    var why: String
    var tip: String

    /// Reads the model's JSON reply. Tolerates extra text and numbers sent as strings like "f/2.8" or "1/250".
    static func parse(_ text: String) -> Advice? {
        var body = text
        if let end = body.range(of: "</think>") { body = String(body[end.upperBound...]) }
        guard let a = body.firstIndex(of: "{"), let b = body.lastIndex(of: "}"), a < b,
              let data = String(body[a...b]).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        guard let scene = obj["scene"] as? String else { return nil }
        return Advice(kind: SceneKind(loose: scene),
                      label: (obj["label"] as? String) ?? "",
                      aperture: number(obj["aperture"]),
                      shutter: number(obj["shutter"]),
                      iso: number(obj["iso"]),
                      why: (obj["why"] as? String) ?? "",
                      tip: (obj["tip"] as? String) ?? "")
    }

    static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d > 0 ? d : nil }
        guard var s = (value as? String)?.lowercased() else { return nil }
        for junk in ["f/", "iso", "sec", "s", " "] { s = s.replacingOccurrences(of: junk, with: "") }
        let parts = s.split(separator: "/")
        if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0, a > 0 { return a / b }
        if let d = Double(s), d > 0 { return d }
        return nil
    }
}
