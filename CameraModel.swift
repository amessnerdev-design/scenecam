import AVFoundation
import CoreImage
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

    func select(_ id: String) {
        guard let choice = Self.allLenses.first(where: { $0.id == id }) else { return }
        lens = id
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
    func clearReading() {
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
                        self.reading = Reading(advice: advice, settings: settings, variableAperture: limits.variableAperture)
                        self.busy = false
                    }
                } catch {
                    self.fail(error.localizedDescription)
                }
            }
        }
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

    func useSettings() {
        if demo { manual = true; applied = "Set on camera: f/2.8 · 1/2000 · ISO 50"; return }
        guard let wanted = reading?.settings else { return }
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

    func takePhoto() {
        if demo { return }
        let isManual = manual
        queue.async {
            guard self.session.isRunning else { return }
            if let c = self.photoOutput.connection(with: .video), let d = self.device {
                let angle = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
                if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            }
            let settings = AVCapturePhotoSettings()
            // Anything above .speed lets iOS override manual exposure.
            settings.photoQualityPrioritization = isManual ? .speed : .quality
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return flash("Photo failed.") }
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
        let advice = Advice(kind: .landscape, label: "mountain valley", aperture: 2.8, shutter: 1.0 / 60, iso: 50,
                            why: "Keeps the trees and far peaks sharp without blowing out the sky.", tip: "Hold level, or try 0.5x for a wider view.")
        reading = Reading(advice: advice, settings: Settings(aperture: 2.8, duration: 1.0 / 2000, iso: 50, warning: nil), variableAperture: true)
    }
}
