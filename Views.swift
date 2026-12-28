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
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-settings")
    @State private var showPhoto = ProcessInfo.processInfo.arguments.contains("-photo")

    private let glass = Glass.regular.tint(.black.opacity(0.25))

    var body: some View {
        ZStack {
            viewfinder.ignoresSafeArea()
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
                    ProgressView("Reading the scene").padding(16).glassEffect(glass, in: .rect(cornerRadius: 20))
                }
                if let message = camera.message {
                    notice(message)
                }
                Spacer(minLength: 0)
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
        .onAppear { camera.start() }
        .onChange(of: brain) { _, _ in camera.clearReading() }
        .onChange(of: phase) { _, new in
            if new == .active { camera.start() }
            if new == .background { camera.resetToAuto(); camera.stop() }
        }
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
                SettingsRow(aperture: Exposure.apertureText(r.settings.aperture),
                            shutter: Exposure.shutterText(r.settings.duration),
                            iso: String(Int(r.settings.iso.rounded())))
                Text(r.advice.why).font(.subheadline).multilineTextAlignment(.center)
                Text([r.settings.warning, r.advice.tip, r.variableAperture ? nil : "This lens has a fixed aperture."]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let applied = camera.applied {
                    Text(applied).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                }
                if camera.manual {
                    Button { camera.resetToAuto() } label: { Text("Back to auto").frame(maxWidth: .infinity) }
                        .buttonStyle(.glass).controlSize(.large)
                } else {
                    Button { camera.useSettings() } label: {
                        Text("Use these settings").font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            .glassEffect(glass, in: .rect(cornerRadius: 34))
        }
    }

    private var bottomBar: some View {
        HStack {
            roundButton("photo", "Advice on a photo") { showPhoto = true }
            Spacer()
            Button { camera.takePhoto() } label: {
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

    private let card = Color.white.opacity(0.08)

    var body: some View {
        NavigationStack {
            Form {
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
                    Text("A small copy without location data goes to Groq only in Better settings, when you tap Read scene or read a photo.")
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
                        Button { Task { await read() } } label: { Text("Read this photo").frame(maxWidth: .infinity) }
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
        await read()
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

    static func exif(_ data: Data) -> String {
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
