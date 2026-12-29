import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI

@main
struct SceneCamApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView().preferredColorScheme(.dark)
        }
    }
}

struct Preview: UIViewRepresentable {
    let session: AVCaptureSession

    final class Layered: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> Layered {
        let view = Layered()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Layered, context: Context) {}
}

struct SettingsRow: View {
    let aperture: String
    let shutter: String
    let iso: String
    var changed: Set<String> = []
    var body: some View {
        HStack {
            cell("Aperture", aperture)
            cell("Shutter", shutter)
            cell("ISO", iso)
        }
    }
    private func cell(_ name: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(changed.contains(name) ? Color.mint : Color.primary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The Privacy / Better settings switch that sits on top.
struct BrainToggle: View {
    @Binding var brain: Brain
    @Namespace private var slide

    var body: some View {
        HStack(spacing: 0) {
            segment(.privacy, "Privacy", "lock")
            segment(.better, "Better settings", "sparkles")
        }
        .padding(4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func segment(_ value: Brain, _ title: String, _ icon: String) -> some View {
        Button {
            withAnimation(.bouncy(duration: 0.35)) { brain = value }
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(brain == value ? Color.black : Color.white)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background {
                    if brain == value {
                        Capsule().fill(.white.opacity(0.9)).matchedGeometryEffect(id: "selected", in: slide)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(brain == value ? .isSelected : [])
    }
}

struct CameraView: View {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage("brain") private var brain = Brain.privacy
    @AppStorage("extraAsk") private var extraAsk = true
    @AppStorage("extraHandheld") private var extraHandheld = true
    @AppStorage("extraNudges") private var extraNudges = true
    @AppStorage("extraReview") private var extraReview = true
    @State private var question = ""
    @FocusState private var asking: Bool
    @State private var reviewShot: ReviewShot?
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-settings")
    @State private var showPhoto = ProcessInfo.processInfo.arguments.contains("-photo")

    private let glass = Glass.regular.tint(.black.opacity(0.25))

    var body: some View {
        ZStack {
            viewfinder.ignoresSafeArea()
            if let tilt = camera.tilt, extraNudges, !asking {
                ZStack {
                    Capsule().fill(.white.opacity(0.65)).frame(width: 138, height: 1)
                    Capsule().fill(.yellow.opacity(0.85)).frame(width: 94, height: 2)
                        .rotationEffect(.degrees(Double(tilt)))
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            VStack(spacing: 10) {
                BrainToggle(brain: $brain)
                    .disabled(camera.busy)
                Text(brain.note)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .glassEffect(glass, in: .capsule)
                Spacer(minLength: 0)
                if camera.denied {
                    notice("Allow camera access in iPhone Settings.")
                }
                if camera.busy {
                    ProgressView(camera.reading == nil ? "Reading the scene" : "Thinking about your question").padding(16).glassEffect(glass, in: .rect(cornerRadius: 20))
                }
                if let message = camera.message {
                    notice(message)
                }
                Spacer(minLength: 0)
                quietHints
                    .animation(.easeInOut(duration: 0.2), value: camera.recentShot?.id)
                panel
                lensRow
                bottomBar
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
        .background(Color.black.ignoresSafeArea())
        .tint(.white)
        .sheet(isPresented: $showSettings) {
            SettingsView(camera: camera).presentationDetents([.fraction(0.9)])
        }
        .sheet(isPresented: $showPhoto) {
            PhotoAdviceView().presentationDetents([.fraction(0.9)])
        }
        .sheet(item: $reviewShot) { shot in
            ShotReviewView(shot: shot, brain: brain, camera: camera)
                .presentationDetents([.large])
        }
        .onAppear {
            camera.start()
            updateNudges()
            let args = ProcessInfo.processInfo.arguments
            if camera.demo && args.contains("-review") {
                reviewShot = ReviewShot(jpeg: Data(), lens: "1x", inputMeter: nil, limits: nil, used: "Shot at f/2.8 · 1/250 · ISO 50")
            } else if camera.demo && args.contains("-review-button") {
                camera.recentShot = ReviewShot(jpeg: Data(), lens: "1x", inputMeter: nil, limits: nil, used: "")
            }
        }
        .onChange(of: extraNudges) { _, _ in updateNudges() }
        .onChange(of: showSettings) { _, _ in updateNudges() }
        .onChange(of: showPhoto) { _, _ in updateNudges() }
        .onChange(of: reviewShot?.id) { _, _ in updateNudges() }
        .onChange(of: brain) { _, _ in camera.clearReading(); question = "" }
        .onChange(of: phase) { _, new in
            updateNudges()
            if new == .active { camera.start() }
            if new == .background { camera.resetToAuto(); camera.stop() }
        }
    }

    private func updateNudges() {
        camera.setNudges(extraNudges && phase == .active && !showSettings && !showPhoto && reviewShot == nil)
    }

    @ViewBuilder private var quietHints: some View {
        if extraReview, let shot = camera.recentShot, !camera.busy, !asking {
            HStack {
                Button {
                    camera.recentShot = nil
                    reviewShot = shot
                } label: {
                    HStack(spacing: 7) {
                        if let image = UIImage(data: shot.jpeg) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 23, height: 23).clipShape(Circle())
                        }
                        Text(brain == .better ? "Review with Groq" : "Review shot")
                    }
                    .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.glass)
                Spacer(minLength: 0)
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: camera.recentShot?.id)
        } else if let tilt = camera.tilt, extraNudges, !asking {
            Text("Tilt \(tilt > 0 ? "left" : "right") a little · \(abs(tilt))°")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassEffect(glass, in: .capsule)
                .allowsHitTesting(false)
        }
    }

    private func sendQuestion() {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !camera.busy else { return }
        let text = question
        question = ""
        asking = false
        camera.ask(text, brain: brain)
    }

    private var questionField: some View {
        HStack(spacing: 8) {
            TextField(brain == .better ? "Ask Groq about this shot" : "Ask about this shot", text: $question)
                .font(.subheadline)
                .focused($asking)
                .submitLabel(.send)
                .onSubmit(sendQuestion)
            Button(action: sendQuestion) {
                Image(systemName: "arrow.up").frame(minWidth: 28, minHeight: 28)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(brain == .better ? "Send question to Groq" : "Ask on this iPhone")
            .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || camera.busy)
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .glassEffect(glass, in: .capsule)
    }

    private func changed(_ current: Settings) -> Set<String> {
        guard extraAsk, let previous = camera.changedSettings else { return [] }
        var fields: Set<String> = []
        if Exposure.apertureText(current.aperture) != Exposure.apertureText(previous.aperture) { fields.insert("Aperture") }
        if Exposure.shutterText(current.duration) != Exposure.shutterText(previous.duration) { fields.insert("Shutter") }
        if current.iso.rounded() != previous.iso.rounded() { fields.insert("ISO") }
        return fields
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.subheadline).multilineTextAlignment(.center)
            .padding(14).glassEffect(glass, in: .rect(cornerRadius: 20))
    }

    @ViewBuilder private var viewfinder: some View {
        if camera.demo {
            LinearGradient(colors: [.blue, .teal, .green, .brown], startPoint: .top, endPoint: .bottom)
        } else {
            Preview(session: camera.session)
        }
    }

    private var lensRow: some View {
        ZStack {
            HStack(spacing: 0) {
                ForEach(camera.lenses) { lens in
                    Button { camera.select(lens.id) } label: {
                        Text(lens.name)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(camera.lens == lens.id ? Color.black : Color.white)
                            .frame(width: 46, height: 32)
                            .background(camera.lens == lens.id ? Color.white.opacity(0.9) : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(camera.busy)
                }
            }
            .padding(3)
            .glassEffect(glass.interactive(), in: .capsule)
            HStack {
                Spacer()
                Button(camera.reading == nil ? "Read scene" : "Read again") { camera.readScene(with: brain) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.glass).disabled(camera.busy)
            }
        }
    }

    @ViewBuilder private var panel: some View {
        if let r = camera.reading {
            VStack(spacing: 10) {
                Text(r.advice.label.isEmpty ? r.advice.kind.title : "\(r.advice.kind.title) · \(r.advice.label)")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                if extraAsk, let q = camera.lastQuestion {
                    Text(q).font(.caption.weight(.medium)).lineLimit(2)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                SettingsRow(aperture: Exposure.apertureText(r.settings.aperture),
                            shutter: Exposure.shutterText(r.settings.duration),
                            iso: String(Int(r.settings.iso.rounded())), changed: changed(r.settings))
                Text(r.advice.why).font(.subheadline).multilineTextAlignment(.center)
                if extraHandheld && Exposure.needsBrace(r.settings.duration, lens: camera.lens) {
                    handheld(r)
                }
                Text([r.settings.warning == "Slow shutter. Brace the phone or use a tripod." ? nil : r.settings.warning,
                      camera.lastQuestion == nil ? r.advice.tip : nil, r.variableAperture ? nil : "This lens has a fixed aperture."]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let applied = camera.applied {
                    Text(applied).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                }
                if extraAsk && camera.canAsk { questionField }
                if !asking {
                    if camera.manual {
                        Button("Back to auto") { camera.resetToAuto() }
                            .buttonStyle(.glass).controlSize(.small)
                    }
                    Button { camera.useSettings() } label: {
                        Text("Use these settings").font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large).disabled(camera.busy)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            .glassEffect(glass, in: .rect(cornerRadius: 34))
        }
    }

    private func handheld(_ reading: Reading) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.raised")
            Text("Slow shutter. Brace your phone.")
            if let fix = camera.fasterOption(reading) {
                Button("Try \(Exposure.shutterText(fix.duration))") { camera.chooseFaster(fix) }
                    .buttonStyle(.plain).disabled(camera.busy)
            }
        }
        .font(.caption.weight(.medium)).foregroundStyle(Color.yellow)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private var bottomBar: some View {
        HStack {
            roundButton("photo", "Advice on a photo") { showPhoto = true }
            Spacer()
            Button { camera.takePhoto(offerReview: extraReview) } label: {
                Circle().fill(.white).frame(width: 58, height: 58)
                    .padding(5).overlay(Circle().stroke(.white, lineWidth: 3))
            }
            .accessibilityLabel("Take photo")
            Spacer()
            roundButton("slider.horizontal.3", "Settings") { showSettings = true }
        }
        .padding(.horizontal, 20)
    }

    private func roundButton(_ icon: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 30, height: 36)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(name)
    }
}

struct SettingsView: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = KeyStore.load()
    @AppStorage("groqModel") private var model = Groq.defaultModel
    @State private var result = ""
    @AppStorage("extraAsk") private var extraAsk = true
    @AppStorage("extraHandheld") private var extraHandheld = true
    @AppStorage("extraNudges") private var extraNudges = true
    @AppStorage("extraReview") private var extraReview = true

    private let card = Color.white.opacity(0.08)

    var body: some View {
        NavigationStack {
            Form {
                Section("Extras") {
                    Toggle("Ask the scene", isOn: $extraAsk)
                    Toggle("Handheld warning", isOn: $extraHandheld)
                    Toggle("Composition nudges", isOn: $extraNudges)
                    Toggle("Review after a shot", isOn: $extraReview)
                }.listRowBackground(card)
                Section {
                    LabeledContent("Apple Intelligence", value: AppleModel.problem == nil ? "Ready" : "Not ready")
                    LabeledContent("Internet needed", value: "No")
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(AppleModel.problem ?? "The picture stays on your iPhone. Free, no daily limit.")
                }
                .listRowBackground(card)
                Section {
                    SecureField("Groq API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(Groq.defaultModel, text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save and test") {
                        KeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                        result = "Testing..."
                        Task { result = await Groq.test() }
                    }
                    if !result.isEmpty { Text(result).font(.footnote) }
                    Link("Get a free key at console.groq.com/keys", destination: URL(string: "https://console.groq.com/keys")!)
                } header: {
                    Text("Better settings")
                } footer: {
                    Text("A small copy without location data goes to Groq only in Better settings, when you ask for a scene read, follow-up, or photo review.")
                }
                .listRowBackground(card)
                Section("This camera") {
                    Text(camera.capability).font(.footnote)
                }
                .listRowBackground(card)
            }
            .scrollContentBackground(.hidden)
            .containerBackground(.clear, for: .navigation)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") {
                    KeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
            }
        }
    }
}

struct PhotoAdviceView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("brain") private var brain = Brain.privacy
    @State private var item: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var small: Data?
    @State private var used = ""
    @State private var advice: Advice?
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    BrainToggle(brain: $brain)
                        .disabled(busy)
                    Text(brain.note).font(.caption).foregroundStyle(.secondary)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 300)
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                    }
                    if !used.isEmpty { Text(used).font(.footnote).foregroundStyle(.secondary) }
                    if busy { ProgressView("Reading the photo") }
                    if !message.isEmpty { Text(message).font(.subheadline).multilineTextAlignment(.center) }
                    if let a = advice {
                        Text("\(a.kind.title) · \(a.label)").font(.headline)
                        Text("Try next time").font(.caption).foregroundStyle(.secondary)
                        SettingsRow(aperture: a.aperture.map(Exposure.apertureText) ?? "-",
                                    shutter: a.shutter.map(Exposure.shutterText) ?? "-",
                                    iso: a.iso.map { String(Int($0)) } ?? "-")
                        Text(a.why).multilineTextAlignment(.center)
                        Text(a.tip).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Text("These are estimates from the photo. The live camera meters the real light.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    // Switching modes never sends a photo by itself.
                    if small != nil && advice == nil && !busy {
                        Button { Task { await read() } } label: { Text(brain == .better ? "Read this photo with Groq" : "Read this photo").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass).controlSize(.large)
                    }
                    PhotosPicker(selection: $item, matching: .images) {
                        Text(image == nil ? "Choose a photo" : "Choose another photo").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).controlSize(.large).disabled(busy)
                }
                .padding()
            }
            .containerBackground(.clear, for: .navigation)
            .navigationTitle("A photo you took")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: item) { _, new in
                guard let new else { return }
                Task { await load(new) }
            }
            .onChange(of: brain) { _, _ in
                advice = nil
                message = ""
            }
        }
    }

    @MainActor private func load(_ item: PhotosPickerItem) async {
        advice = nil
        message = ""
        used = ""
        image = nil
        small = nil
        busy = true
        guard let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data),
              let copy = Groq.jpeg(picked) else {
            message = "Couldn't open that photo."
            busy = false
            return
        }
        image = UIImage(data: copy)
        small = copy
        used = Self.exif(data)
        busy = false
    }

    @MainActor private func read() async {
        guard let small else { return }
        busy = true
        message = ""
        defer { busy = false }
        do {
            let context = used.isEmpty ? "The camera settings used for this photo are unknown." : "This photo was already taken. \(used)"
            advice = try await brain.advise(jpeg: small, context: context + " Say how to shoot it better with an iPhone.")
        } catch {
            message = error.localizedDescription
        }
    }

    nonisolated static func exif(_ data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return "" }
        var parts: [String] = []
        if let n = exif[kCGImagePropertyExifFNumber as String] as? Double { parts.append(Exposure.apertureText(n)) }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double { parts.append(Exposure.shutterText(t)) }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first { parts.append("ISO \(iso.intValue)") }
        return parts.isEmpty ? "" : "Shot at " + parts.joined(separator: " · ")
    }
}


struct ShotReviewView: View {
    let shot: ReviewShot
    let brain: Brain
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var advice: Advice?
    @State private var proposed: Settings?
    @State private var error: String?

    private var displaySample: Bool { camera.demo && shot.jpeg.isEmpty }
    private var settings: Settings? {
        displaySample ? Settings(aperture: 2.8, duration: 1.0 / 500, iso: 50, warning: nil) : proposed
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let image = UIImage(data: shot.jpeg) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 300)
                            .clipShape(.rect(cornerRadius: 26))
                    } else if displaySample {
                        LinearGradient(colors: [.blue, .teal, .green], startPoint: .top, endPoint: .bottom)
                            .frame(height: 235).clipShape(.rect(cornerRadius: 26))
                    }
                    if !shot.used.isEmpty { Text(shot.used).font(.caption).foregroundStyle(.secondary) }
                    if displaySample || advice != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Worked").font(.caption.weight(.semibold)).foregroundStyle(Color.mint)
                            Text(advice?.why ?? "Good depth from the rocks to the misty hills.")
                            Text("For take two").font(.caption.weight(.semibold)).foregroundStyle(Color.mint).padding(.top, 5)
                            Text(advice?.tip ?? "Move the subject away from the center to give the river room.")
                        }
                        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                        if let s = settings {
                            SettingsRow(aperture: Exposure.apertureText(s.aperture), shutter: Exposure.shutterText(s.duration), iso: String(Int(s.iso.rounded())))
                            if let w = s.warning { Text(w).font(.caption).foregroundStyle(.secondary) }
                            if camera.lens == shot.lens {
                                Button {
                                    if let advice { camera.useReviewSettings(s, advice: advice, shot: shot) }
                                    dismiss()
                                } label: { Text("Use for take two").frame(maxWidth: .infinity) }
                                .buttonStyle(.glassProminent).controlSize(.large)
                            } else {
                                Text("Switch back to the original lens to apply these settings.").font(.caption)
                            }
                        }
                        Label(brain == .privacy ? "Reviewed on your iPhone" : "Reviewed with Groq", systemImage: brain == .privacy ? "lock" : "sparkles")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    } else if let error {
                        Text(error).font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ProgressView("Reviewing the photo").frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
            .navigationTitle("Your shot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task(id: shot.id) { await analyze() }
    }

    @MainActor private func analyze() async {
        guard !displaySample, !Task.isCancelled else { return }
        do {
            let a = try await brain.advise(jpeg: shot.jpeg, context: """
            Critique this exact captured iPhone photo, rather than describing the scene. \(shot.used)
            In why, say one specific thing that worked. In tip, give one specific observation and one change for the next shot. Suggest shutter and aperture for the next shot in the same light.
            """)
            guard !Task.isCancelled else { return }
            advice = a
            if let meter = shot.inputMeter, let limits = shot.limits, let shutter = a.shutter {
                proposed = Exposure.target(shutter, aperture: a.aperture, meter: meter, limits: limits)
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
