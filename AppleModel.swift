import Foundation
import FoundationModels
import UIKit

/// Who reads the scene. Privacy never touches the network.
enum Brain: String {
    case privacy, better

    var note: String {
        self == .privacy ? "On your iPhone with Apple Intelligence" : "Sends a small copy of the picture to Groq"
    }

    func advise(jpeg: Data, context: String) async throws -> Advice {
        switch self {
        case .privacy: return try await AppleModel.advise(jpeg: jpeg, context: context)
        case .better: return try await Groq.advise(jpeg: jpeg, context: context)
        }
    }
}

@Generable
struct SceneAnswer {
    @Guide(description: "The kind of scene", .anyOf(["landscape", "portrait", "night", "action", "closeup", "other"]))
    var scene: String
    @Guide(description: "2 to 5 words naming what you see")
    var label: String
    @Guide(description: "Aperture f-number")
    var aperture: Double
    @Guide(description: "Shutter duration as a fraction like 1/250 or seconds like 0.3. For a follow-up, allow intentional motion blur if requested.")
    var shutter: String
    @Guide(description: "ISO")
    var iso: Int
    @Guide(description: "One short plain sentence explaining the choice")
    var why: String
    @Guide(description: "One short practical tip about framing, lens or steadiness")
    var tip: String
}

struct AppleModelError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum AppleModel {
    /// nil when Privacy mode can run on this phone.
    static var problem: String? {
        guard #available(iOS 27.0, *) else { return "Privacy mode needs iOS 27 or later." }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in iPhone Settings to use Privacy mode."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading. Try again soon."
        case .unavailable(.deviceNotEligible): return "This iPhone doesn't support Apple Intelligence."
        case .unavailable: return "Apple Intelligence isn't available right now."
        }
    }

    static func advise(jpeg: Data, context: String) async throws -> Advice {
        if let problem { throw AppleModelError(message: problem) }
        guard #available(iOS 27.0, *), let picture = UIImage(data: jpeg)?.cgImage else {
            throw AppleModelError(message: "Couldn't read that picture.")
        }
        let session = LanguageModelSession(instructions: "You are a photography coach for an iPhone camera.")
        let response = try await session.respond(generating: SceneAnswer.self) {
            "Look at the picture, work out what kind of scene it is, and say how to shoot it. \(context)"
            Attachment(picture)
        }
        let a = response.content
        return Advice(kind: SceneKind(loose: a.scene), label: a.label,
                      aperture: a.aperture > 0 ? a.aperture : nil,
                      shutter: Advice.number(a.shutter),
                      iso: a.iso > 0 ? Double(a.iso) : nil,
                      why: a.why, tip: a.tip)
    }
}
