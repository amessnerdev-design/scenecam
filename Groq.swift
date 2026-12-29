import Foundation
import Security
import UIKit

enum KeyStore {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "scenecam.groq",
        kSecAttrAccount as String: "apikey",
    ]

    static func load() -> String {
        var query = base
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let s = String(data: data, encoding: .utf8) {
            return s
        }
        return UserDefaults.standard.string(forKey: "groqKeyFallback") ?? ""
    }

    static func save(_ key: String) {
        SecItemDelete(base as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "groqKeyFallback")
        guard !key.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        // Some sideload signatures lack keychain access, so keep a local copy in that case.
        if SecItemAdd(item as CFDictionary, nil) != errSecSuccess {
            UserDefaults.standard.set(key, forKey: "groqKeyFallback")
        }
    }
}

struct GroqError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum Groq {
    static let defaultModel = "qwen/qwen3.8-27b"

    static var model: String {
        let m = (UserDefaults.standard.string(forKey: "groqModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return m.isEmpty ? defaultModel : m
    }

    /// Redraws the picture smaller. This also drops all metadata, including location.
    static func jpeg(_ image: UIImage, maxSide: CGFloat = 1024) -> Data? {
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.7) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func advise(jpeg: Data, context: String) async throws -> Advice {
        let prompt = """
        You are a photography coach for an iPhone camera. Look at the picture, work out what kind of scene it is, \
        and say how to shoot it.
        \(context)
        Reply with only a JSON object with these keys:
        "scene": one of "landscape", "portrait", "night", "action", "closeup", "other"
        "label": 2 to 5 words naming what you see
        "aperture": f-number as a number
        "shutter": shutter duration, as a string like "1/250" or "0.3". For explicit follow-ups, target the requested effect, including intentional blur
        "iso": ISO as a number
        "why": one short plain sentence explaining the choice
        "tip": one short practical tip for this shot (framing, lens, steadiness)
        """
        let content: [[String: Any]] = [
            ["type": "text", "text": prompt],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]],
        ]
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": content]],
            "temperature": 0.2,
            "max_completion_tokens": 700,
            "response_format": ["type": "json_object"],
            "reasoning_effort": "none",
            "reasoning_format": "hidden",
        ]
        var (status, data) = try await send("chat/completions", body: body)
        if status == 400 {
            // A different model may not accept the optional settings.
            body["response_format"] = nil
            body["reasoning_effort"] = nil
            body["reasoning_format"] = nil
            (status, data) = try await send("chat/completions", body: body)
        }
        try check(status, data)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let choices = obj?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let text = message?["content"] as? String, let advice = Advice.parse(text) else {
            throw GroqError(message: "Groq's answer didn't make sense. Try again.")
        }
        return advice
    }

    static func test() async -> String {
        do {
            let (status, data) = try await send("models", body: nil)
            try check(status, data)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let ids = (obj?["data"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            return ids.contains(model) ? "Key works." : "Key works, but the model \(model) isn't listed."
        } catch {
            return error.localizedDescription
        }
    }

    private static func send(_ path: String, body: [String: Any]?) async throws -> (Int, Data) {
        let key = KeyStore.load()
        guard !key.isEmpty else { throw GroqError(message: "Add your Groq key in Settings first.") }
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/" + path)!)
        request.timeoutInterval = 30
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private static func check(_ status: Int, _ data: Data) throws {
        if (200..<300).contains(status) { return }
        if status == 401 { throw GroqError(message: "Groq rejected the key. Check it in Settings.") }
        if status == 429 { throw GroqError(message: "Free limit reached. Wait a minute, or until tomorrow.") }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = (obj?["error"] as? [String: Any])?["message"] as? String
        throw GroqError(message: "Groq error \(status): \(detail ?? "no details")")
    }
}
