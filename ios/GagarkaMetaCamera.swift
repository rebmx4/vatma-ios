import MWDATCamera
import MWDATCore
import SwiftUI
import UIKit

@MainActor
final class GagarkaMetaCamera: ObservableObject {
    static let shared = GagarkaMetaCamera()

    @Published private(set) var status = "Подключение через Meta AI"
    @Published private(set) var registrationState: RegistrationState?
    @Published private(set) var preview: UIImage?
    @Published private(set) var isStarting = false
    @Published private(set) var hasSession = false
    @Published private(set) var hasEligibleDevice = false
    @Published private(set) var discoveredDeviceCount = 0

    private let wearables: WearablesInterface?
    private let deviceSelector: AutoDeviceSelector?
    private var session: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private let sessionListeners = ListenerTokenBag()
    private let streamListeners = ListenerTokenBag()
    private var operationID = UUID()

    private init() {
        do {
            try Wearables.configure()
            let sdk = Wearables.shared
            wearables = sdk
            deviceSelector = AutoDeviceSelector(wearables: sdk)
            registrationState = sdk.registrationState
        } catch {
            wearables = nil
            deviceSelector = nil
            status = error.localizedDescription
        }
    }

    func observeDeviceAvailability() async {
        guard let deviceSelector else { return }
        hasEligibleDevice = deviceSelector.activeDevice != nil
        for await device in deviceSelector.activeDeviceStream() {
            hasEligibleDevice = device != nil
        }
    }

    func observeDiscoveredDevices() async {
        guard let wearables else { return }
        for await devices in wearables.devicesStream() {
            discoveredDeviceCount = devices.count
        }
    }

    func observeRegistration() async {
        guard let wearables else { return }
        registrationState = wearables.registrationState
        for await state in wearables.registrationStateStream() {
            if state == .registered, registrationState != .registered, !hasSession {
                status = "Подключение через Meta AI подтверждено"
            }
            registrationState = state
        }
    }

    func handleCallback(_ url: URL) async {
        guard let wearables, url.scheme == "gaga-meta-dat",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        do {
            _ = try await wearables.handleUrl(url)
        } catch {
            status = error.localizedDescription
        }
    }

    func connectOrPreview() async {
        guard let wearables, let deviceSelector, !isStarting, !hasSession,
              registrationState != .registering else { return }
        let id = UUID()
        operationID = id
        isStarting = true
        defer { if operationID == id { isStarting = false } }
        do {
            if wearables.registrationState != .registered {
                status = "Подтверди подключение в Meta AI"
                try await wearables.startRegistration()
                return
            }
            status = "Проверяю разрешение на камеру очков"
            if try await wearables.checkPermissionStatus(.camera) != .granted {
                guard operationID == id else { return }
                status = "Разреши доступ к камере в Meta AI"
                guard try await wearables.requestPermission(.camera) == .granted else {
                    if operationID == id { status = "Meta AI не предоставил доступ к камере" }
                    return
                }
            }
            guard operationID == id else { return }
            status = "Жду, пока Meta подключит очки"
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(12)
            while deviceSelector.activeDevice == nil, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                guard operationID == id else { return }
            }
            guard deviceSelector.activeDevice != nil else {
                status = "Meta не открыла подключение к очкам для камеры"
                return
            }
            let nextSession = try wearables.createSession(deviceSelector: deviceSelector)
            session = nextSession
            hasSession = true
            status = "Подключаюсь к Ray-Ban"
            nextSession.statePublisher.listen { [weak self] state in
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    if state == .started { self.startCamera(operation: id) }
                    if state == .stopped { self.stop(message: "Сессия очков завершилась") }
                }
            }.store(in: sessionListeners)
            nextSession.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    self.stop(message: error.localizedDescription)
                }
            }.store(in: sessionListeners)
            try nextSession.start()
        } catch {
            if operationID == id { stop(message: error.localizedDescription) }
        }
    }

    private func startCamera(operation id: UUID) {
        guard let session, camera == nil else { return }
        do {
            let configuration = StreamConfiguration(videoCodec: .raw, resolution: .low, frameRate: 15)
            guard let nextCamera = try session.addCamera(config: configuration) else {
                stop(message: "SDK Meta не открыл камеру очков")
                return
            }
            camera = nextCamera
            status = "Жду первый кадр от очков"
            nextCamera.stream.videoFramePublisher.listen { [weak self] frame in
                guard let image = frame.makeUIImage() else { return }
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    if self.preview == nil { self.status = "Камера Ray-Ban передаёт видео" }
                    self.preview = image
                }
            }.store(in: streamListeners)
            nextCamera.stream.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    self.stop(message: error.localizedDescription)
                }
            }.store(in: streamListeners)
            nextCamera.stream.statePublisher.listen { [weak self] state in
                guard state == .stopped else { return }
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    self.stop(message: "Поток с камеры очков завершился")
                }
            }.store(in: streamListeners)
            nextCamera.stream.start()
        } catch {
            stop(message: error.localizedDescription)
        }
    }

    func stop(message: String = "Камера отключена") {
        operationID = UUID()
        streamListeners.clear()
        sessionListeners.clear()
        session?.stop()
        camera = nil
        session = nil
        preview = nil
        hasSession = false
        isStarting = false
        status = message
    }
}

@MainActor
struct GagarkaMetaCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = GagarkaMetaCamera.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(camera.status)
                        .accessibilityIdentifier("meta-camera-status")
                    if camera.registrationState == .registered {
                        Text("Очков найдено: \(camera.discoveredDeviceCount) · Доступ к сеансу: \(camera.hasEligibleDevice ? "есть" : "ожидание")")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let preview = camera.preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel("Видео с камеры очков")
                    }
                    if camera.hasSession {
                        Button("Выключить камеру") { camera.stop() }
                    } else {
                        Button(camera.registrationState == .registered ? "Показать видео с очков" : "Подключить через Meta AI") {
                            Task { await camera.connectOrPreview() }
                        }
                        .disabled(camera.isStarting || camera.registrationState == nil || camera.registrationState == .registering)
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Ray-Ban Meta")
            .toolbar { Button("Готово") { dismiss() } }
        }
        .task { await camera.observeRegistration() }
        .task { await camera.observeDeviceAvailability() }
        .task { await camera.observeDiscoveredDevices() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, camera.hasSession { camera.stop() }
        }
        .onDisappear { camera.stop() }
    }
}
