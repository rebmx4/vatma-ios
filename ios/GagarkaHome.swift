import AVFoundation
import CoreBluetooth
import SwiftUI
import UIKit
import VisionKit

struct GagarkaHome: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var glasses: GlassesTransport
    @EnvironmentObject private var voice: VoiceIO
    @EnvironmentObject private var diagnostics: BFA7Diagnostics
    @State private var hasSearched = false
    @State private var xiaomiKey = ""
    @State private var showsXiaomiKey = false
    @State private var scansXiaomiKey = false
    @State private var xiaomiImportMessage: String?
    #if canImport(MWDATCore) && canImport(MWDATCamera)
    @State private var showsMetaCamera = false
    #endif
    #if canImport(FluidAudio)
    @State private var showsLeoJournal = false
    #endif

    let showBluetoothDetails: () -> Void

    private var candidates: [BFA7Device] {
        glasses.devices.filter(\.isGlassesCandidate)
    }

    var body: some View {
        GagarkaPage("Очки") {
            GagarkaPanel {
                Label("Подключение очков", systemImage: "eyeglasses")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                connection
            }
            .buttonStyle(.bordered)

            #if canImport(MWDATCore) && canImport(MWDATCamera)
            GagarkaPanel {
                Button {
                    showsMetaCamera = true
                } label: {
                    GagarkaRow(title: "Камера Ray-Ban Meta", symbol: "video")
                }
            }
            .buttonStyle(.plain)
            #endif
            #if canImport(FluidAudio)
            if #available(iOS 26.0, *) {
                GagarkaPanel {
                    Button {
                        showsLeoJournal = true
                    } label: {
                        GagarkaRow(title: "Дневник Ле", symbol: "waveform")
                    }
                }
                .buttonStyle(.plain)
            }
            #endif

            GagarkaPanel {
                Label("Микрофон", systemImage: "mic")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                microphone
            }
            .buttonStyle(.bordered)

            GagarkaPanel {
                Button {
                    diagnostics.record("ui.device.open_diagnostics")
                    diagnostics.showsSettings = true
                } label: {
                    GagarkaRow(title: "Онлайн-диагностика", symbol: "waveform.path",
                               detail: diagnostics.receiver == nil ? nil : diagnostics.status)
                }
                Divider()
                Button(action: showBluetoothDetails) {
                    GagarkaRow(title: "Подробности Bluetooth", symbol: "info.circle")
                }
            }
            .buttonStyle(.plain)
        }
        #if canImport(MWDATCore) && canImport(MWDATCamera)
        .sheet(isPresented: $showsMetaCamera) { GagarkaMetaCameraView() }
        #endif
        #if canImport(FluidAudio)
        .sheet(isPresented: $showsLeoJournal) {
            if #available(iOS 26.0, *) { GagarkaLeoJournalView() }
        }
        #endif
        .sheet(isPresented: $scansXiaomiKey) {
            GagarkaQRCodeScanner(importCode: XiaomiGlassesSession.importedKey) { key in
                importXiaomiKey(key)
                scansXiaomiKey = false
            } unavailable: {
                scansXiaomiKey = false
                xiaomiImportMessage = "Камера недоступна. Можно вставить ключ из буфера обмена."
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { showsXiaomiKey = false }
        }
        .onChange(of: glasses.xiaomiLink) { _, state in
            if state == .ready { clearXiaomiInput() }
        }
        .onChange(of: glasses.linkState) { _, state in
            if state != .connected {
                clearXiaomiInput()
                scansXiaomiKey = false
            }
        }
    }

    @ViewBuilder private var connection: some View {
        switch glasses.state {
        case .poweredOn:
            if glasses.linkState == .connected {
                Label("Bluetooth LE подключён", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                xiaomiConnection
                Button("Отключить очки") {
                    diagnostics.record("ui.device.disconnect")
                    glasses.disconnect()
                }
            } else if glasses.linkState == .connecting {
                ProgressView("Подключаюсь к очкам…")
                Button("Отменить подключение") { glasses.disconnect() }
            } else {
                if glasses.isScanning {
                    ProgressView("Ищу очки рядом…")
                }
                if glasses.linkState.shouldRetry {
                    Text("Очки не ответили. Выключи Bluetooth на другом телефоне и повтори поиск.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if hasSearched, !glasses.isScanning, candidates.isEmpty {
                    Text("Очки не обнаружены. Поднеси их к iPhone и повтори поиск.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button {
                    diagnostics.record(glasses.isScanning ? "ui.device.scan_stop" : "ui.device.scan_start")
                    if glasses.isScanning {
                        glasses.stopScan()
                    } else {
                        hasSearched = true
                        glasses.startScan(limit: .seconds(15))
                    }
                } label: {
                    Label(glasses.isScanning ? "Остановить поиск" : "Найти очки",
                          systemImage: glasses.isScanning ? "stop.circle" : "magnifyingglass")
                }
                ForEach(candidates) { device in
                    if device.isConnectable == false {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(device.displayName)
                            Text("Сигнал виден. Очки сейчас не принимают BLE-соединение.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            diagnostics.record("ui.device.connect")
                            glasses.connect(device)
                        } label: {
                            Label("Подключить \(device.displayName)", systemImage: "eyeglasses")
                        }
                    }
                }
            }
        case .unauthorized:
            Text("Разреши приложению доступ к Bluetooth в настройках iPhone.")
                .foregroundStyle(.secondary)
            Button("Открыть настройки приложения") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .poweredOff:
            Text("Включи Bluetooth в настройках iPhone.")
                .foregroundStyle(.secondary)
        default:
            Text("Bluetooth пока недоступен.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var xiaomiConnection: some View {
        if glasses.xiaomiChannelReady {
            Text(glasses.xiaomiLink.title)
                .foregroundStyle(glasses.xiaomiLink == .ready ? Color.green : Color.secondary)
                .accessibilityIdentifier("xiaomiSessionStatus")
            if let code = glasses.xiaomiFailureCode {
                Text("Код ответа очков \(code)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let battery = glasses.xiaomiBattery {
                Label("Заряд очков \(battery)%", systemImage: "battery.75percent")
            } else if glasses.xiaomiLink == .ready {
                Text(glasses.xiaomiBatteryTimedOut ? "Ответ о заряде не получен" : "Читаю заряд очков…")
                    .font(.footnote)
            }
            if glasses.xiaomiSaveFailed {
                Text("Ключ не удалось сохранить в Связке ключей iPhone")
                    .font(.footnote)
            }
            if glasses.xiaomiLink != .ready {
                xiaomiKeyControls
                Button(xiaomiKey.isEmpty && glasses.xiaomiHasSavedKey
                       ? "Подключиться сохранённым ключом" : "Открыть сессию управления") {
                    glasses.connectXiaomi(with: xiaomiKey)
                    showsXiaomiKey = false
                }
                .disabled(glasses.xiaomiLink.busy || (xiaomiKey.isEmpty && !glasses.xiaomiHasSavedKey))
            }
        }
    }

    @ViewBuilder private var xiaomiKeyControls: some View {
        HStack {
            Group {
                if showsXiaomiKey {
                    TextField("Ключ очков", text: $xiaomiKey)
                } else {
                    SecureField("Ключ очков", text: $xiaomiKey)
                }
            }
            .font(.system(.body, design: .monospaced))
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .privacySensitive()
            Button(showsXiaomiKey ? "Скрыть" : "Показать") { showsXiaomiKey.toggle() }
        }
        .disabled(glasses.xiaomiLink.busy)

        HStack {
            PasteButton(payloadType: String.self) { values in
                guard let value = values.first else { return }
                importXiaomiKey(value)
            }
            .labelStyle(.titleOnly)
            if DataScannerViewController.isSupported {
                Button("Сканировать QR", systemImage: "qrcode.viewfinder") {
                    showsXiaomiKey = false
                    Task { @MainActor in
                        let allowed = await AVCaptureDevice.requestAccess(for: .video)
                        guard glasses.xiaomiChannelReady, !glasses.xiaomiLink.busy else { return }
                        if allowed {
                            scansXiaomiKey = true
                        } else {
                            xiaomiImportMessage = "Разреши камеру в настройках iPhone или вставь ключ из буфера обмена."
                        }
                    }
                }
            }
        }
        .disabled(glasses.xiaomiLink.busy)
        if let xiaomiImportMessage {
            Text(xiaomiImportMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func importXiaomiKey(_ input: String) {
        guard let key = XiaomiGlassesSession.importedKey(input) else {
            xiaomiImportMessage = "Нужен ключ очков из 32 шестнадцатеричных символов."
            return
        }
        xiaomiKey = key
        xiaomiImportMessage = "Ключ загружен. Очки проверят его при открытии сессии."
    }

    private func clearXiaomiInput() {
        xiaomiKey = ""
        showsXiaomiKey = false
        xiaomiImportMessage = nil
    }

    @ViewBuilder private var microphone: some View {
        let microphone = voice.glassesMicrophoneState
        Label(microphone.title, systemImage: microphone == .active ? "checkmark.circle.fill" : "mic")
            .foregroundStyle(microphone == .active ? .green : Color.primary)
        if microphone != .active {
            Text("Для звука выбери Xiaomi AI Glasses в «Настройки → Bluetooth» и вернись сюда.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        Button {
            diagnostics.record("ui.ask.check_route")
            voice.checkGlassesMicrophone()
        } label: {
            Label("Проверить микрофон", systemImage: "waveform")
        }
        .disabled(voice.isRecording || voice.isStartingRecording)

        if voice.isStartingRecording {
            ProgressView("Запускаю запись…")
        } else if voice.isRecording {
            Button {
                diagnostics.record("ui.ask.stop_recording")
                voice.stopRecording()
            } label: {
                Label("Остановить запись", systemImage: "stop.circle.fill")
            }
            .tint(.red)
        } else if microphone == .active {
            Button {
                diagnostics.record("ui.ask.start_recording")
                voice.startRecording(requiresGlassesMicrophone: true)
            } label: {
                Label("Записать пробу", systemImage: "record.circle")
            }
        }
        if voice.status != "Ожидание", voice.status != "Аудио готово" {
            Text(voice.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let recording = voice.lastGlassesRecordingURL, !voice.isRecording {
            ShareLink(item: recording) {
                Label("Поделиться пробной записью", systemImage: "square.and.arrow.up")
            }
        }
    }
}
