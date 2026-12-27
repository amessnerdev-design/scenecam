import Foundation

enum SceneKind: String, CaseIterable {
    case landscape, portrait, night, action, closeup, other

    init(loose: String) {
        let s = loose.lowercased().filter { $0.isLetter }
        self = SceneKind(rawValue: s) ?? .other
    }

    var title: String {
        switch self {
        case .closeup: return "Close-up"
        case .other: return "Scene"
        default: return rawValue.capitalized
        }
    }

    /// Fastest and slowest sensible handheld "slowest shutter" for this kind of scene, in seconds.
    var shutterRange: ClosedRange<Double> {
        switch self {
        case .action: return (1.0 / 4000)...(1.0 / 500)
        case .portrait, .closeup: return (1.0 / 1000)...(1.0 / 100)
        case .landscape: return (1.0 / 1000)...(1.0 / 30)
        case .night: return (1.0 / 500)...(1.0 / 8)
        case .other: return (1.0 / 1000)...(1.0 / 50)
        }
    }

    var defaultAperture: Double {
        switch self {
        case .landscape: return 2.8
        case .closeup: return 2.8
        case .action, .night, .portrait: return 1.48
        case .other: return 1.8
        }
    }
}

struct CameraLimits {
    var minAperture: Double
    var maxAperture: Double
    var stops: [Double]
    var minDuration: Double
    var maxDuration: Double
    var minISO: Double
    var maxISO: Double

    var variableAperture: Bool { maxAperture > minAperture + 0.01 }
}

/// What the phone's own auto exposure read off the scene.
struct Meter {
    var aperture: Double
    var duration: Double
    var iso: Double
    /// Stops above (+) or below (-) the metered target.
    var offset: Double

    /// duration * iso / aperture^2 that gives a correct exposure.
    var constant: Double {
        duration * iso / (aperture * aperture) * pow(2, -offset)
    }
}

struct Settings: Equatable {
    var aperture: Double
    var duration: Double
    var iso: Double
    var warning: String?
}

enum Exposure {
    static func solve(kind: SceneKind, wantedAperture: Double?, wantedSlowest: Double?,
                      meter: Meter, limits: CameraLimits) -> Settings {
        let k = meter.constant
        var n = limits.minAperture
        if limits.variableAperture {
            let want = min(max(wantedAperture ?? kind.defaultAperture, limits.minAperture), limits.maxAperture)
            n = limits.stops.min(by: { abs($0 - want) < abs($1 - want) }) ?? want
        }
        let range = kind.shutterRange
        var slowest = wantedSlowest ?? range.upperBound
        slowest = min(max(slowest, range.lowerBound), range.upperBound)
        slowest = min(max(slowest, limits.minDuration), limits.maxDuration)

        // Keep ISO at the floor and let the shutter follow, unless that is too slow to hold.
        var iso = limits.minISO
        var t = k * n * n / iso
        if t > slowest {
            t = slowest
            iso = k * n * n / t
            // In dim light, open up before pushing ISO very high.
            if limits.variableAperture, iso > 800 {
                let openings = limits.stops.sorted(by: >).filter { $0 < n }
                for stop in openings where iso > 800 {
                    n = stop
                    iso = k * n * n / t
                }
                if iso < limits.minISO {
                    iso = limits.minISO
                    t = k * n * n / iso
                }
            }
        }
        var warning: String?
        if iso > limits.maxISO {
            iso = limits.maxISO
            t = k * n * n / iso
            if t > limits.maxDuration {
                t = limits.maxDuration
                warning = "Too dark for this setup. The photo will come out dim."
            } else {
                warning = "Very dark. Rest the phone on something."
            }
        }
        if t < limits.minDuration {
            t = limits.minDuration
            if limits.variableAperture {
                let needed = (t * iso / k).squareRoot()
                n = limits.stops.sorted().first(where: { $0 >= needed }) ?? limits.maxAperture
            }
            if t * iso / (n * n) > k * 1.4 { warning = "Very bright. Highlights may blow out." }
        }
        if warning == nil, t > 1.0 / 30 + 0.0001 {
            warning = "Slow shutter. Brace the phone or use a tripod."
        }
        iso = min(max(iso, limits.minISO), limits.maxISO)
        return Settings(aperture: n, duration: t, iso: iso, warning: warning)
    }

    static func shutterText(_ t: Double) -> String {
        if t <= 0 { return "-" }
        if t < 0.5 { return "1/\(Int((1 / t).rounded()))" }
        return String(format: "%.1fs", t)
    }

    static func apertureText(_ n: Double) -> String {
        var s = String(format: "%.2f", n)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return "f/" + s
    }
}
