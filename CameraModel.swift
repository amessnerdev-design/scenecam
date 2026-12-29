import AVFoundation
import CoreImage
import CoreMotion
import Photos
import SwiftUI
import UIKit

struct Lens: Identifiable, Equatable {
    let id: String
    let name: String
    let type: AVCaptureDevice.DeviceType
}

struct Reading: Equatable {
    var advice: Advice
    var settings: Settings
    var variableAperture: Bool
}

struct SceneInput {
    let jpeg: Data
    let meter: Meter
    let limits: CameraLimits
    let context: String
}

struct ReviewShot: Identifiable {
    let id = UUID()
    let jpeg: Data
    let lens: String
    let inputMeter: Meter?
    let limits: CameraLimits?
    let used: String
}

final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {
    @Published var lenses: [Lens] = []
    @Published var lens = "1x"
    @Published var reading: Reading?
    @Published var applied: String?
    @Published var manual = false
    @Published var busy = false
    @Published var message: String?
    @Published var denied = false
    @Published var capability = "Camera not started yet."

    @Published var lastQuestion: String?
    @Published var changedSettings: Settings?
    @Published var recentShot: ReviewShot?
    @Published var tilt: Int?
    private var sceneInput: SceneInput?
    var canAsk: Bool { sceneInput != nil }
    private let motion = CMMotionManager()
    private var levelCount = 0
    private var showLevel = false
    private var latestCaptureID: Int64?
    private var captureContext: (id: Int64, lens: String, meter: Meter?, limits: CameraLimits?)?

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "scenecam.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let ciContext = CIContext()
    private var device: AVCaptureDevice?
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private var frameHandler: ((UIImage?) -> Void)?
    let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    private static let allLenses = [
        Lens(id: "0.5x", name: "0.5", type: .builtInUltraWideCamera),
        Lens(id: "1x", name: "1×", type: .builtInWideAngleCamera),
        Lens(id: "tele", name: "Tele", type: .builtInTelephotoCamera),
    ]

    func start() {
        if demo { loadDemo(); return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { self.denied = !ok }
            guard ok else { return }
            self.queue.async {
                if !self.configured { self.configure() }
                if !self.session.isRunning { self.session.startRunning() }
                self.describe()
            }
        }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configure() {
        let found = Self.allLenses.filter { AVCaptureDevice.default($0.type, for: .video, position: .back) != nil }
        DispatchQueue.main.async { self.lenses = found }
        session.beginConfiguration()
        session.sessionPreset = .photo
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        photoOutput.maxPhotoQualityPrioritization = .quality
        session.commitConfiguration()
        useLens(.builtInWideAngleCamera)
        configured = true
    }

    private func useLens(_ type: AVCaptureDevice.DeviceType) {
        guard let dev = AVCaptureDevice.default(type, for: .video, position: .back),
              let newInput = try? AVCaptureDeviceInput(device: dev) else { return }
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        if session.canAddInput(newInput) {
            session.addInput(newInput)
            input = newInput
            device = dev
        }
        if let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90
        }
        session.commitConfiguration()
        setAuto()
    }

    func setNudges(_ enabled: Bool) {
        if !enabled {
            motion.stopDeviceMotionUpdates()
            levelCount = 0; showLevel = false; tilt = nil
            return
        }
        if demo {
            tilt = ProcessInfo.processInfo.arguments.contains("-composition") ? 4 : nil
            return
        }
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.16
        motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
            guard let self, let sample else { return }
            let g = sample.gravity
            // Portrait camera: ignore near-flat and sideways holds. Add hysteresis to avoid flicker.
            guard g.y < -0.45 else { self.levelCount = 0; self.showLevel = false; self.tilt = nil; return }
            let degrees = Int((atan2(g.x, -g.y) * 180 / .pi).rounded())
            let steady = abs(sample.rotationRate.z) < 0.25
            if !steady || abs(degrees) < 2 || abs(degrees) > 20 {
                self.levelCount = 0; self.showLevel = false; self.tilt = nil
                return
            }
            if abs(degrees) >= 4 { self.levelCount = min(self.levelCount + 1, 4) }
            else if !self.showLevel { self.levelCount = 0 }
            if self.levelCount >= 4 { self.showLevel = true }
            let next = self.showLevel ? degrees : nil
            if self.tilt != next { self.tilt = next }
        }
    }

    func select(_ id: String) {
        guard let choice = Self.allLenses.first(where: { $0.id == id }) else { return }
        guard !busy else { return }
        lens = id
        clearFollowUp()
        reading = nil
        applied = nil
        manual = false
        queue.async {
            self.useLens(choice.type)
            self.describe()
        }
    }

    private func limits(_ d: AVCaptureDevice) -> CameraLimits {
        let f = d.activeFormat
        var lo = Double(d.lensAperture), hi = Double(d.lensAperture)
        var stops: [Double] = []
        if #available(iOS 27.0, *), f.maxLensAperture > f.minLensAperture {
            lo = Double(f.minLensAperture)
            hi = Double(f.maxLensAperture)
            stops = f.recommendedLensApertureStops.map(Double.init)
            if stops.isEmpty { stops = [lo, hi] }
        }
        return CameraLimits(minAperture: lo, maxAperture: hi, stops: stops,
                            minDuration: f.minExposureDuration.seconds, maxDuration: f.maxExposureDuration.seconds,
                            minISO: Double(f.minISO), maxISO: Double(f.maxISO))
    }

    private func describe() {
        guard let d = device else { return }
        let l = limits(d)
        let aperture = l.variableAperture
            ? "Aperture: adjustable, \(l.stops.map(Exposure.apertureText).joined(separator: ", "))"
            : "Aperture: fixed at \(Exposure.apertureText(l.minAperture))"
        let text = """
        \(d.localizedName)
        \(aperture)
        Shutter: \(Exposure.shutterText(l.minDuration)) to \(Exposure.shutterText(l.maxDuration))
        ISO: \(Int(l.minISO)) to \(Int(l.maxISO))
        Custom exposure: \(d.isExposureModeSupported(.custom) ? "yes" : "no")
        Formats with adjustable aperture: \(variableFormats(d))
        """
        DispatchQueue.main.async { self.capability = text }
    }

    private func variableFormats(_ d: AVCaptureDevice) -> Int {
        guard #available(iOS 27.0, *) else { return 0 }
        return d.formats.filter { $0.maxLensAperture > $0.minLensAperture }.count
    }

    private func setAuto() {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
        d.unlockForConfiguration()
    }

    /// Drops the last answer, used when switching between Privacy and Better settings.
    private func clearFollowUp() {
        sceneInput = nil
        lastQuestion = nil
        changedSettings = nil
    }

    func clearReading() {
        clearFollowUp()
        reading = nil
        message = nil
        resetToAuto()
    }

    func resetToAuto() {
        manual = false
        applied = nil
        queue.async { self.setAuto() }
    }

    // MARK: Read the scene

    func readScene(with brain: Brain) {
        guard !busy else { return }
        if demo { loadDemo(); return }
        clearFollowUp()
        busy = true
        message = nil
        reading = nil
        applied = nil
        manual = false
        queue.async {
            // Meter in auto so the numbers reflect the light, not earlier manual settings.
            self.setAuto()
            self.queue.asyncAfter(deadline: .now() + 0.4) { self.meterThenGrab(brain: brain, tries: 12) }
        }
    }

    private func meterThenGrab(brain: Brain, tries: Int) {
        guard let d = device, session.isRunning else { return fail("Camera isn't ready.") }
        if d.isAdjustingExposure && tries > 0 {
            queue.asyncAfter(deadline: .now() + 0.1) { self.meterThenGrab(brain: brain, tries: tries - 1) }
            return
        }
        let meter = Meter(aperture: Double(d.lensAperture), duration: d.exposureDuration.seconds,
                          iso: Double(d.iso), offset: Double(d.exposureTargetOffset))
        let limits = self.limits(d)
        let lensText = limits.variableAperture
            ? "Lens: main camera with adjustable aperture. Pick one of: \(limits.stops.map(Exposure.apertureText).joined(separator: ", "))."
            : "Lens: fixed aperture \(Exposure.apertureText(limits.minAperture)). Use that value."
        let context = "\(lensText) The phone meters this scene at \(Exposure.apertureText(meter.aperture)), \(Exposure.shutterText(meter.duration)), ISO \(Int(meter.iso))."
        frameHandler = { image in
            guard let image, let data = Groq.jpeg(image) else { return self.fail("Couldn't grab a picture.") }
            Task {
                do {
                    let advice = try await brain.advise(jpeg: data, context: context)
                    let settings = Exposure.solve(kind: advice.kind, wantedAperture: advice.aperture,
                                                  wantedSlowest: advice.shutter, meter: meter, limits: limits)
                    await MainActor.run {
                        self.sceneInput = SceneInput(jpeg: data, meter: meter, limits: limits, context: context)
                        self.reading = Reading(advice: advice, settings: settings, variableAperture: limits.variableAperture)
                        self.busy = false
                    }
                } catch {
                    self.fail(error.localizedDescription)
                }
            }
        }
    }

    func ask(_ question: String, brain: Brain) {
        guard !busy, let previous = reading else { return }
        let prompt = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !prompt.isEmpty else { return }
        if demo { lastQuestion = prompt; return }
        guard let input = sceneInput else { return }
        let priorQuestion = lastQuestion ?? "None"
        busy = true
        message = nil
        Task { @MainActor in
            defer { self.busy = false }
            do {
                let context = """
                \(input.context)
                This is a follow-up about the same shot. Previous settings: \(Self.description(previous.settings)).
                Previous question: \(priorQuestion). Previous answer: \(previous.advice.why).
                Answer the latest photography question directly in why, then give the requested shutter duration and aperture. If no change is needed, keep the previous settings. Follow-up question: \(prompt)
                """
                let a = try await brain.advise(jpeg: input.jpeg, context: context)
                let settings = a.shutter.flatMap { Exposure.target($0, aperture: a.aperture ?? previous.settings.aperture, meter: input.meter, limits: input.limits) } ?? previous.settings
                self.changedSettings = previous.settings
                self.reading = Reading(advice: a, settings: settings, variableAperture: input.limits.variableAperture)
                self.lastQuestion = prompt
            } catch { self.message = error.localizedDescription }
        }
    }

    func fasterOption(_ reading: Reading) -> Settings? {
        guard let input = sceneInput else { return nil }
        let t = lens == "tele" ? 1.0 / 80.0 : Exposure.handheldLimit
        guard let fix = Exposure.target(t, aperture: reading.settings.aperture, meter: input.meter, limits: input.limits),
              fix.warning == nil, !Exposure.needsBrace(fix.duration, lens: lens) else { return nil }
        return fix
    }

    func chooseFaster(_ settings: Settings) {
        guard var r = reading else { return }
        changedSettings = r.settings
        r.settings = settings
        r.advice.why = "A faster shutter reduces camera shake. It may need a higher ISO."
        r.advice.tip = ""
        reading = r
    }

    static func description(_ s: Settings) -> String {
        "\(Exposure.apertureText(s.aperture)) · \(Exposure.shutterText(s.duration)) · ISO \(Int(s.iso.rounded()))"
    }

    private func fail(_ text: String) {
        DispatchQueue.main.async {
            self.message = text
            self.busy = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let handler = frameHandler else { return }
        frameHandler = nil
        var image: UIImage?
        if let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let ci = CIImage(cvPixelBuffer: buffer)
            if let cg = ciContext.createCGImage(ci, from: ci.extent) { image = UIImage(cgImage: cg) }
        }
        handler(image)
    }

    // MARK: Apply the settings

    func useReviewSettings(_ settings: Settings, advice: Advice, shot: ReviewShot) {
        guard shot.lens == lens, !busy else { return }
        clearFollowUp()
        reading = Reading(advice: advice, settings: settings, variableAperture: shot.limits?.variableAperture ?? true)
        if let meter = shot.inputMeter, let limits = shot.limits {
            sceneInput = SceneInput(jpeg: shot.jpeg, meter: meter, limits: limits, context: "For another shot of the same scene. \(shot.used)")
        }
        useSettings(settings)
    }

    func useSettings(_ override: Settings? = nil) {
        guard let wanted = override ?? reading?.settings else { return }
        if demo { manual = true; applied = "Set on camera: " + Self.description(wanted); return }
        queue.async {
            guard let d = self.device, d.isExposureModeSupported(.custom), (try? d.lockForConfiguration()) != nil else {
                return self.fail("This lens doesn't allow manual settings.")
            }
            let f = d.activeFormat
            let seconds = min(max(wanted.duration, f.minExposureDuration.seconds), f.maxExposureDuration.seconds)
            var duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
            duration = CMTimeMaximum(f.minExposureDuration, CMTimeMinimum(f.maxExposureDuration, duration))
            let iso = min(max(Float(wanted.iso), f.minISO), f.maxISO)
            let done: (CMTime) -> Void = { _ in self.readBack(wanted) }
            var sent = false
            if #available(iOS 27.0, *), f.maxLensAperture > f.minLensAperture {
                let n = min(max(Float(wanted.aperture), f.minLensAperture), f.maxLensAperture)
                if f.supportsExposureModeCustom(lensAperture: n, duration: duration, iso: iso) {
                    d.setExposureModeCustom(lensAperture: n, duration: duration, iso: iso, completionHandler: done)
                    sent = true
                }
            }
            if !sent { d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: done) }
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.manual = true }
        }
    }

    /// Shows what the camera reports, not what was asked for.
    private func readBack(_ wanted: Settings) {
        queue.asyncAfter(deadline: .now() + 0.5) {
            guard let d = self.device else { return }
            var text = "Set on camera: \(Exposure.apertureText(Double(d.lensAperture))) · \(Exposure.shutterText(d.exposureDuration.seconds)) · ISO \(Int(d.iso.rounded()))"
            if abs(Double(d.lensAperture) - wanted.aperture) > 0.15 { text += "\nAperture did not change to \(Exposure.apertureText(wanted.aperture))." }
            DispatchQueue.main.async { if self.manual { self.applied = text } }
        }
    }

    // MARK: Take the photo

    func takePhoto(offerReview: Bool) {
        if demo { return }
        let isManual = manual
        let lensID = lens
        recentShot = nil
        queue.async {
            guard self.session.isRunning else { return }
            if let c = self.photoOutput.connection(with: .video), let d = self.device {
                let angle = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
                if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            }
            let settings = AVCapturePhotoSettings()
            // Anything above .speed lets iOS override manual exposure.
            settings.photoQualityPrioritization = isManual ? .speed : .quality
            self.latestCaptureID = settings.uniqueID
            self.captureContext = nil
            if offerReview, let d = self.device {
                let meter = Meter(aperture: Double(d.lensAperture), duration: d.exposureDuration.seconds,
                                  iso: Double(d.iso), offset: Double(d.exposureTargetOffset))
                self.captureContext = (settings.uniqueID, lensID, meter, self.limits(d))
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return flash("Photo failed.") }
        queue.async {
            let id = photo.resolvedSettings.uniqueID
            if id == self.latestCaptureID, let capture = self.captureContext, capture.id == id {
                self.captureContext = nil
                if let image = UIImage(data: data), let jpeg = Groq.jpeg(image) {
                    let shot = ReviewShot(jpeg: jpeg, lens: capture.lens, inputMeter: capture.meter,
                                          limits: capture.limits, used: PhotoAdviceView.exif(data))
                    DispatchQueue.main.async {
                        self.recentShot = shot
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                            if self.recentShot?.id == shot.id { self.recentShot = nil }
                        }
                    }
                }
            }
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return self.flash("Allow photo saving in iPhone Settings.") }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            } completionHandler: { ok, _ in
                self.flash(ok ? "Saved to Photos" : "Couldn't save the photo.")
            }
        }
    }

    private func flash(_ text: String) {
        DispatchQueue.main.async {
            self.message = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.message == text { self.message = nil } }
        }
    }

    private func loadDemo() {
        lenses = Self.allLenses
        if ProcessInfo.processInfo.arguments.contains("-composition") { reading = nil; return }
        if ProcessInfo.processInfo.arguments.contains("-ask") || ProcessInfo.processInfo.arguments.contains("-handheld") {
            let ask = ProcessInfo.processInfo.arguments.contains("-ask")
            let advice = Advice(kind: .landscape, label: "shaded waterfall", aperture: 4, shutter: 0.3, iso: 50,
                                why: "A slower shutter turns the falls silky.", tip: "")
            let settings = Settings(aperture: 4, duration: 0.3, iso: 50, warning: nil)
            reading = Reading(advice: advice, settings: settings, variableAperture: true)
            let meter = Meter(aperture: 4, duration: 0.3, iso: 50, offset: 0)
            let limits = CameraLimits(minAperture: 1.48, maxAperture: 4, stops: [1.48, 1.8, 2.8, 4], minDuration: 1.0 / 8000, maxDuration: 1, minISO: 50, maxISO: 3200)
            sceneInput = SceneInput(jpeg: Data(), meter: meter, limits: limits, context: "")
            if ask { lastQuestion = "What if I want the water blurry?"; changedSettings = Settings(aperture: 2.8, duration: 1.0 / 250, iso: 200, warning: nil) }
            return
        }
        let advice = Advice(kind: .landscape, label: "mountain valley", aperture: 2.8, shutter: 1.0 / 60, iso: 50,
                            why: "Keeps the trees and far peaks sharp without blowing out the sky.", tip: "Hold level, or try 0.5x for a wider view.")
        reading = Reading(advice: advice, settings: Settings(aperture: 2.8, duration: 1.0 / 2000, iso: 50, warning: nil), variableAperture: true)
    }
}
