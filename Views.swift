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
        view.preview.videoGravity = .resizeAspect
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

struct CameraView: View {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var phase
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-settings")
    @State private var showPhoto = false

    var body: some View {
        VStack(spacing: 10) {
            topBar
            viewfinder
            lensPicker
            panel
            bottomBar
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .background(Color.black.ignoresSafeArea())
        .tint(.white)
        .sheet(isPresented: $showSettings) { SettingsView(camera: camera) }
        .sheet(isPresented: $showPhoto) { PhotoAdviceView() }
        .onAppear { camera.start() }
        .onChange(of: phase) { _, new in
            if new == .active { camera.start() }
            if new == .background { camera.resetToAuto(); camera.stop() }
        }
    }

    private var topBar: some View {
        HStack {
            Button { showPhoto = true } label: {
                Image(systemName: "photo").frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            Spacer()
            if let r = camera.reading {
                Text(r.advice.label.isEmpty ? r.advice.kind.title : "\(r.advice.kind.title) · \(r.advice.label)")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
        }
    }

    private var viewfinder: some View {
        ZStack {
            if camera.demo {
                LinearGradient(colors: [Color(white: 0.75), Color(white: 0.45), Color(white: 0.2)], startPoint: .top, endPoint: .bottom)
            } else {
                Preview(session: camera.session)
            }
            if camera.denied {
                Text("Allow camera access in iPhone Settings.").padding()
            }
            if camera.busy {
                ProgressView("Reading the scene").padding(16).glassEffect()
            }
            if let message = camera.message {
                Text(message).font(.subheadline).multilineTextAlignment(.center)
                    .padding(12).glassEffect(.regular, in: .rect(cornerRadius: 16)).padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private var lensPicker: some View {
        HStack(spacing: 8) {
            ForEach(camera.lenses) { lens in
                Button(lens.name) { camera.select(lens.id) }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .foregroundStyle(camera.lens == lens.id ? Color.black : Color.white)
                    .background(camera.lens == lens.id ? Color.white : Color.white.opacity(0.12), in: Capsule())
            }
        }
    }

    @ViewBuilder private var panel: some View {
        if let r = camera.reading {
            VStack(spacing: 8) {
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
            .padding(14)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private var bottomBar: some View {
        ZStack {
            Button { camera.takePhoto() } label: {
                Circle().fill(.white).frame(width: 56, height: 56)
                    .padding(5).overlay(Circle().stroke(.white, lineWidth: 3))
            }
            .accessibilityLabel("Take photo")
            HStack {
                Spacer()
                Button(camera.reading == nil ? "Read scene" : "Read again") { camera.readScene() }
                    .buttonStyle(.glass).disabled(camera.busy)
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = KeyStore.load()
    @AppStorage("groqModel") private var model = Groq.defaultModel
    @State private var result = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Groq API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save and test") {
                        KeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                        result = "Testing..."
                        Task { result = await Groq.test() }
                    }
                    if !result.isEmpty { Text(result).font(.footnote) }
                    Link("Get a free key at console.groq.com/keys", destination: URL(string: "https://console.groq.com/keys")!)
                }
                Section("Model") {
                    TextField(Groq.defaultModel, text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("This camera") {
                    Text(camera.capability).font(.footnote)
                }
                Section {
                    Text("A small copy of the picture, without location data, is sent to Groq only when you tap Read scene or pick a photo.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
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
    @State private var item: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var used = ""
    @State private var advice: Advice?
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    PhotosPicker(selection: $item, matching: .images) {
                        Text(image == nil ? "Choose a photo" : "Choose another").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).controlSize(.large)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    if !used.isEmpty { Text(used).font(.footnote).foregroundStyle(.secondary) }
                    if busy { ProgressView("Reading the photo") }
                    if !message.isEmpty { Text(message).font(.subheadline) }
                    if let a = advice {
                        Text("\(a.kind.title) · \(a.label)").font(.headline)
                        Text("Try next time").font(.caption).foregroundStyle(.secondary)
                        SettingsRow(aperture: a.aperture.map(Exposure.apertureText) ?? "-",
                                    shutter: a.shutter.map(Exposure.shutterText) ?? "-",
                                    iso: a.iso.map { String(Int($0)) } ?? "-")
                        Text(a.why).multilineTextAlignment(.center)
                        Text(a.tip).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Text("These are estimates from the photo. The live camera meters the real light.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            .navigationTitle("A photo you took")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: item) { _, new in
                guard let new else { return }
                Task { await load(new) }
            }
        }
    }

    @MainActor private func load(_ item: PhotosPickerItem) async {
        advice = nil
        message = ""
        used = ""
        busy = true
        defer { busy = false }
        guard let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data),
              let small = Groq.jpeg(picked) else {
            message = "Couldn't open that photo."
            return
        }
        image = UIImage(data: small)
        used = Self.exif(data)
        do {
            let context = used.isEmpty ? "The camera settings used for this photo are unknown." : "This photo was already taken. \(used)"
            advice = try await Groq.advise(jpeg: small, context: context + " Say how to shoot it better with an iPhone.")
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
