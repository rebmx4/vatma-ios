import AVFoundation
import SwiftUI
import VisionKit

@available(iOS 26.0, *)
@MainActor
final class GagarkaLeoJournal: ObservableObject {
    static let shared = GagarkaLeoJournal()
    @Published private(set) var status = "Дневник выключен"
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var profile = false
    @Published private(set) var paired = GagarkaLeoReceiver.stored() != nil
    @Published private(set) var pending = 0
    @Published private(set) var inputName: String?
    @Published private(set) var pairingStatus: String?
    @Published private(set) var pairingInProgress = false
    @Published private(set) var speechStatus: String?

    private let processor = GagarkaLeoVoiceProcessing()
    private let delivery = GagarkaLeoNotesDelivery.shared
    private let audio = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var writer: AsyncStream<[Float]>.Continuation?
    private var consumer: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var preferredUID: String?
    private var attempt = UUID()

    func refresh() async {
        profile = await processor.hasProfile
        pending = await delivery.pendingCount()
    }

    func pair(_ pairing: String) async -> Bool {
        guard !running, !busy, !pairingInProgress else { return false }
        guard let receiver = GagarkaLeoReceiver(pairing: pairing) else {
            pairingStatus = "Код неполный или содержит лишние символы. Отсканируй QR с ПК или вставь код целиком."
            return false
        }
        pairingInProgress = true
        pairingStatus = "Проверяю подключение к Obsidian…"
        defer { pairingInProgress = false }
        do {
            try await delivery.configure(receiver)
            paired = true
            pairingStatus = "Приёмник Obsidian подключён"
            await sendPending()
            return true
        } catch GagarkaLeoDeliveryError.rejected {
            pairingStatus = "Приёмник ответил, но отклонил подключение. Используй актуальный QR с ПК."
        } catch GagarkaLeoDeliveryError.storage {
            pairingStatus = "iPhone не смог сохранить подключение. Повтори после разблокировки."
        } catch GagarkaLeoDeliveryError.certificatePin {
            pairingStatus = "Сертификат ПК не совпадает с QR. Открой актуальный QR на ПК."
        } catch GagarkaLeoDeliveryError.certificateTrust {
            pairingStatus = "iPhone не подтвердил сертификат приёмника."
        } catch let error as URLError {
            pairingStatus = "Ошибка подключения к приёмнику (\(error.code.rawValue))."
        } catch {
            pairingStatus = "Приёмник недоступен. Проверь Tailscale и ПК."
        }
        return false
    }

    func start(enrollment: Bool = false) {
        guard !running, !busy, !pairingInProgress else { return }
        if !enrollment, !profile {
            status = "Сначала запиши образец голоса"
            return
        }
        if !enrollment, !paired {
            status = "Сначала подключи приёмник Obsidian"
            return
        }
        busy = true
        speechStatus = nil
        status = "Готовлю распознавание на iPhone"
        let id = UUID()
        attempt = id
        preparation = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw GagarkaLeoVoiceError.microphone }
                try Task.checkCancellation()
                try await processor.prepare(forEnrollment: enrollment)
                guard attempt == id else { return }
                if enrollment {
                    try await connect(enrollment: true, attempt: id)
                } else {
                    running = true
                    watch()
                }
            } catch {
                guard attempt == id else { return }
                detach()
                status = error.localizedDescription
            }
            if attempt == id { busy = enrollment && engine != nil }
        }
    }

    func stop() {
        attempt = UUID()
        preparation?.cancel()
        preparation = nil
        watcher?.cancel()
        watcher = nil
        running = false
        busy = false
        detach()
        status = "Дневник выключен"
        Task {
            do {
                try await delivery.finishDraft()
                await sendPending()
            } catch {
                if !running && !busy { status = "Дневник выключен · проверь место на iPhone" }
            }
        }
    }

    private func watch() {
        let id = attempt
        watcher = Task {
            var nextReconnect = Date.distantPast
            while !Task.isCancelled, attempt == id, running {
                if let engine, !engine.isRunning || !hasGlassesRoute {
                    detach()
                    status = "Пауза · жду Bluetooth-микрофон Ray-Ban"
                }
                if engine == nil, Date() >= nextReconnect {
                    do {
                        try await connect(enrollment: false, attempt: id)
                    } catch {
                        guard !Task.isCancelled, attempt == id else { return }
                        detach()
                        status = "Пауза · жду Bluetooth-микрофон Ray-Ban"
                        nextReconnect = Date().addingTimeInterval(8)
                    }
                }
                scheduleDelivery()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var hasGlassesRoute: Bool {
        guard let preferredUID else { return false }
        return audio.currentRoute.inputs.contains { $0.portType == .bluetoothHFP && $0.uid == preferredUID }
    }

    private func connect(enrollment: Bool, attempt id: UUID) async throws {
        try audio.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .mixWithOthers])
        try audio.setActive(true)
        let inputs = audio.availableInputs?.filter { port in
            let name = port.portName.lowercased()
            return port.portType == .bluetoothHFP &&
                ["ray-ban", "ray ban", "rb meta", "wayfarer", "headliner", "skyler"].contains { name.contains($0) }
        } ?? []
        guard inputs.count == 1, let chosen = inputs.first else { throw GagarkaLeoVoiceError.glasses }
        try audio.setPreferredInput(chosen)
        preferredUID = chosen.uid
        for _ in 0..<16 where !hasGlassesRoute {
            try await Task.sleep(for: .milliseconds(150))
            guard attempt == id else { throw CancellationError() }
        }
        guard hasGlassesRoute else { throw GagarkaLeoVoiceError.glasses }
        let recorder = AVAudioEngine()
        let node = recorder.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate >= 8_000, format.channelCount > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw GagarkaLeoVoiceError.format
        }
        let (stream, writer) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .bufferingOldest(128))
        self.writer = writer
        engine = recorder
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { packet, _ in
            guard let channel = packet.floatChannelData?.pointee, packet.frameLength > 0 else { return }
            if case .dropped = writer.yield(Array(UnsafeBufferPointer(start: channel, count: Int(packet.frameLength)))) {
                writer.finish()
            }
        }
        recorder.prepare()
        try recorder.start()
        inputName = nil
        let rate = format.sampleRate
        // Route switches can occur after setPreferredInput returns. Discard until iOS reports Ray-Ban.
        consumer = Task {
            var samples = [Float]()
            let window = Int(rate * (enrollment ? 14 : 10))
            var confirmed = false
            var first = Date()
            defer {
                if !Task.isCancelled, engine === recorder {
                    detach()
                    if enrollment { busy = false }
                }
            }
            for await packet in stream {
                guard !Task.isCancelled, engine === recorder else { return }
                guard hasGlassesRoute else {
                    samples.removeAll(keepingCapacity: true)
                    confirmed = false
                    continue
                }
                if !confirmed {
                    confirmed = true
                    inputName = chosen.portName
                    status = enrollment ? "Говори своим голосом 14 секунд" : "Слушаю через Ray-Ban"
                }
                if samples.isEmpty { first = Date() }
                samples.append(contentsOf: packet)
                guard samples.count >= window else { continue }
                let chunk = Array(samples.prefix(window))
                samples.removeFirst(window)
                do {
                    if enrollment {
                        try await processor.enroll(chunk, rate: rate)
                        guard !Task.isCancelled, engine === recorder, hasGlassesRoute else { return }
                        profile = true
                        status = "Образец голоса сохранён на iPhone"
                        return
                    }
                    if speechStatus == nil { speechStatus = "Обрабатываю звук" }
                    let result = try await processor.transcribe(chunk, rate: rate)
                    guard !Task.isCancelled, engine === recorder, hasGlassesRoute else { return }
                    switch result {
                    case .noSpeech:
                        if speechStatus == "Обрабатываю звук" { speechStatus = "Речь пока не обнаружена" }
                    case .unverifiedSpeaker:
                        speechStatus = "Речь обнаружена, голос не совпал с образцом"
                    case .emptyDictation:
                        speechStatus = "Голос совпал, диктовка не выдала текст"
                    case .text(let text):
                        try await delivery.enqueue(text: text, at: first)
                        pending = await delivery.pendingCount()
                        speechStatus = "Текст распознан"
                        scheduleDelivery()
                    }
                } catch {
                    guard !Task.isCancelled, engine === recorder else { return }
                    status = error.localizedDescription
                    if !enrollment { running = false }
                    return
                }
            }
            if !Task.isCancelled, engine === recorder {
                status = "Пауза · iPhone не успевает обработать звук"
            }
        }
    }

    private func detach() {
        consumer?.cancel()
        consumer = nil
        writer?.finish()
        writer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        preferredUID = nil
        inputName = nil
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private var nextSend = Date.distantPast

    private func scheduleDelivery() {
        guard sender == nil, Date() >= nextSend else { return }
        sender = Task {
            await sendPending()
            nextSend = Date().addingTimeInterval(12)
            sender = nil
        }
    }

    func sendPending() async {
        _ = await delivery.flush()
        pending = await delivery.pendingCount()
    }
}

@available(iOS 26.0, *)
struct GagarkaLeoJournalView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var journal = GagarkaLeoJournal.shared
    @State private var pairing = ""
    @State private var showsPairingCode = false
    @State private var scansPairingCode = false
    @State private var scannerMessage: String?
    @FocusState private var editingPairingCode: Bool

    private var pairingDisabled: Bool {
        journal.running || journal.busy || journal.pairingInProgress
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Состояние", value: journal.status)
                    if let name = journal.inputName {
                        LabeledContent("Микрофон", value: name)
                    }
                    if let speech = journal.speechStatus {
                        LabeledContent("Распознавание", value: speech)
                    }
                    LabeledContent("Ожидают отправки", value: "\(journal.pending)")
                    if journal.running || journal.busy {
                        Button("Остановить", role: .destructive) { journal.stop() }
                    } else {
                        Button("Включить дневник") { journal.start() }
                            .disabled(!journal.profile || !journal.paired || journal.pairingInProgress)
                    }
                } footer: {
                    Text("Дневник может работать при заблокированном экране после включения. Расшифровка и проверка голоса выполняются на iPhone. В Obsidian отправляется текст.")
                }
                Section("Твой голос") {
                    Button(journal.profile ? "Обновить образец голоса" : "Записать образец голоса") {
                        journal.start(enrollment: true)
                    }
                    .disabled(pairingDisabled)
                    Text("В тихом месте надень очки и говори своим обычным голосом 14 секунд.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Obsidian") {
                    if let message = journal.pairingStatus {
                        Text(message)
                    } else {
                        Text(journal.paired ? "Приёмник подключён" : "Нужен код приёмника с ПК")
                    }
                    pairingControls
                    Button("Отправить ожидающие") {
                        Task { await journal.sendPending() }
                    }
                    .disabled(!journal.paired || journal.pending == 0)
                }
            }
            .navigationTitle("Дневник Ле")
            .toolbar { Button("Готово") { dismiss() } }
            .task { await journal.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    editingPairingCode = false
                    showsPairingCode = false
                }
            }
            .sheet(isPresented: $scansPairingCode) {
                NavigationStack {
                    GagarkaQRCodeScanner(importCode: { payload in
                        GagarkaLeoReceiver(pairing: payload) == nil ? nil : payload
                    }) { code in
                        scansPairingCode = false
                        submit(code)
                    } unavailable: {
                        scansPairingCode = false
                        scannerMessage = "Камера недоступна. Можно вставить код."
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("QR для Obsidian")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Отмена") { scansPairingCode = false } }
                }
            }
        }
    }

    private var pairingControls: some View {
        Group {
            if DataScannerViewController.isSupported {
                Button("Сканировать QR с ПК", systemImage: "qrcode.viewfinder") {
                    editingPairingCode = false
                    showsPairingCode = false
                    scannerMessage = nil
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video) {
                            if !pairingDisabled { scansPairingCode = true }
                        } else {
                            scannerMessage = "Разреши камеру в настройках iPhone или вставь код."
                        }
                    }
                }
            }
            if let scannerMessage {
                Text(scannerMessage).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Group {
                    if showsPairingCode {
                        TextField("Код приёмника", text: $pairing)
                    } else {
                        SecureField("Код приёмника", text: $pairing)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .focused($editingPairingCode)
                .onSubmit { submit(pairing) }
                Button(showsPairingCode ? "Скрыть" : "Показать код") {
                    editingPairingCode = false
                    showsPairingCode.toggle()
                }
                .buttonStyle(.borderless)
            }
            PasteButton(payloadType: String.self) { values in
                if let code = values.first { submit(code) }
            }
            .labelStyle(.titleOnly)
            .accessibilityLabel("Вставить код и подключиться")
            Button("Связать с Obsidian") { submit(pairing) }
                .disabled(pairing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(pairingDisabled)
    }

    private func submit(_ code: String) {
        guard !pairingDisabled, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editingPairingCode = false
        pairing = code
        scannerMessage = nil
        Task {
            if await journal.pair(code) {
                pairing = ""
                showsPairingCode = false
            }
        }
    }
}
