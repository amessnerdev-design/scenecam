import Foundation

@main
struct LogicTests {
    static var failures = 0
    static func check(_ ok: Bool, _ name: String) {
        print((ok ? "PASS " : "FAIL ") + name)
        if !ok { failures += 1 }
    }
    static func main() {
        let main = CameraLimits(minAperture: 1.48, maxAperture: 4, stops: [1.48, 1.8, 2.8, 4],
                                minDuration: 1.0 / 80000, maxDuration: 1, minISO: 50, maxISO: 6400)
        func ok(_ s: Settings, _ m: Meter, _ l: CameraLimits) -> Bool {
            abs(log2((s.duration * s.iso / (s.aperture * s.aperture)) / m.constant)) < 0.05
        }
        let day = Meter(aperture: 1.8, duration: 1.0 / 4000, iso: 50, offset: 0)
        let l = Exposure.solve(kind: .landscape, wantedAperture: 2.8, wantedSlowest: 1.0 / 60, meter: day, limits: main)
        check(l.aperture == 2.8 && l.iso == 50 && ok(l, day, main), "landscape keeps base ISO, same exposure")

        let dim = Meter(aperture: 1.48, duration: 1.0 / 30, iso: 500, offset: 0)
        let n = Exposure.solve(kind: .night, wantedAperture: 1.48, wantedSlowest: 1.0 / 30, meter: dim, limits: main)
        check(n.aperture == 1.48 && n.duration <= 1.0 / 30 + 1e-6 && ok(n, dim, main), "night opens wide")

        let indoor = Meter(aperture: 1.48, duration: 1.0 / 30, iso: 100, offset: 0)
        let act = Exposure.solve(kind: .action, wantedAperture: 4, wantedSlowest: 1.0 / 60, meter: indoor, limits: main)
        check(act.duration <= 1.0 / 500 + 1e-9 && act.aperture < 4 && ok(act, indoor, main), "action stays fast and opens up")

        var fixed = main
        fixed.minAperture = 2.2; fixed.maxAperture = 2.2; fixed.stops = []
        let f = Exposure.solve(kind: .landscape, wantedAperture: 4, wantedSlowest: nil, meter: day, limits: fixed)
        check(f.aperture == 2.2 && ok(f, day, fixed), "fixed lens keeps its aperture")

        let black = Meter(aperture: 1.48, duration: 1, iso: 6400, offset: -2)
        let b = Exposure.solve(kind: .action, wantedAperture: nil, wantedSlowest: nil, meter: black, limits: main)
        check(b.iso == 6400 && b.duration <= 1 && b.warning != nil, "impossible light warns, stays in range")

        let shade = Meter(aperture: 4, duration: 0.3, iso: 50, offset: 0)
        if let creative = Exposure.target(0.3, aperture: 4, meter: shade, limits: main),
           let faster = Exposure.target(1.0 / 30, aperture: 4, meter: shade, limits: main),
           let bright = Exposure.target(0.3, aperture: 4, meter: day, limits: main) {
            check(abs(creative.duration - 0.3) < 0.001 && ok(creative, shade, main), "creative shutter preserves intended blur in shade")
            check(faster.warning == nil && !Exposure.needsBrace(faster.duration, lens: "1x") && ok(faster, shade, main), "handheld fix keeps exposure")
            check(bright.duration < 0.3 && bright.warning != nil && ok(bright, day, main), "bright light clamps creative shutter with a warning")
        } else { check(false, "creative shutter produces a result") }
        check(Exposure.needsBrace(1.0 / 60, lens: "tele") && !Exposure.needsBrace(1.0 / 60, lens: "1x"), "telephoto is more sensitive to shake")

        let a = Advice.parse("ok {\"scene\":\"close-up\",\"aperture\":\"f/2.8\",\"shutter\":\"1/250\",\"iso\":100,\"why\":\"x\"}")
        check(a?.kind == .closeup && a?.aperture == 2.8 && a?.shutter == 1.0 / 250 && a?.iso == 100, "parses reply")
        check(Advice.parse("sorry") == nil, "rejects non-JSON")
        check(Exposure.shutterText(1.0 / 500) == "1/500" && Exposure.apertureText(1.48) == "f/1.48" && Exposure.apertureText(4) == "f/4", "formatting")
        exit(failures == 0 ? 0 : 1)
    }
}
