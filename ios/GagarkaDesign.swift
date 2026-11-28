import SwiftUI

enum GagarkaPalette {
    static let canvas = Color(red: 0.067, green: 0.075, blue: 0.067)
    static let panel = Color(red: 0.098, green: 0.110, blue: 0.098)
    static let border = Color(red: 0.169, green: 0.192, blue: 0.169)
    static let accent = Color(red: 0.824, green: 0.965, blue: 0.541)
    static let ink = Color(red: 0.125, green: 0.157, blue: 0.090)
    static let quiet = Color(red: 0.663, green: 0.702, blue: 0.647)
    static let tint = Color(red: 0.145, green: 0.180, blue: 0.125)
}

struct GagarkaPage<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                VStack(alignment: .leading, spacing: 4) {
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(GagarkaPalette.quiet)
                    }
                    Text(title)
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                }

                content
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 17)
            .padding(.vertical, 19)
            .frame(maxWidth: .infinity)
        }
        .background(GagarkaPalette.canvas.ignoresSafeArea())
    }
}

struct GagarkaPanel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GagarkaPalette.panel, in: RoundedRectangle(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17)
                .strokeBorder(GagarkaPalette.border)
                .allowsHitTesting(false)
        }
    }
}

struct GagarkaRow: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    var accessory = "chevron.right"

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(GagarkaPalette.accent)
                .frame(width: 36, height: 36)
                .background(GagarkaPalette.tint, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(GagarkaPalette.quiet)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: accessory)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(GagarkaPalette.quiet)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct GagarkaButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .foregroundStyle(filled ? GagarkaPalette.ink : Color.white)
            .background(filled ? GagarkaPalette.accent : GagarkaPalette.tint, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(filled ? .clear : GagarkaPalette.border)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.53)
    }
}

struct GagarkaToday: View {
    @EnvironmentObject private var glasses: GlassesTransport
    @EnvironmentObject private var voice: VoiceIO
    @EnvironmentObject private var diagnostics: BFA7Diagnostics

    let showRecords: () -> Void
    let showGlasses: () -> Void

    var body: some View {
        GagarkaPage("Сегодня", subtitle: Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "ru_RU")))) {
            recordingHero

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Последние записи")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Все", systemImage: "arrow.right", action: showRecords)
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                }

                GagarkaJournal()
            }

            GagarkaPanel {
                Button(action: showGlasses) {
                    GagarkaRow(title: "Xiaomi AI Glasses", symbol: "eyeglasses",
                               detail: glasses.linkState == .connected ? "Bluetooth подключён" : "Подключение очков")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var recordingHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(voice.isRecording ? Color.red : GagarkaPalette.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(recordingStatus)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(GagarkaPalette.quiet)
            }

            Text("Дневная\nзапись")
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel("Дневная запись")

            Text("Звук с микрофона\nумных очков.")
                .font(.subheadline)
                .foregroundStyle(GagarkaPalette.quiet)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    recordButton.fixedSize(horizontal: true, vertical: false)
                    recordsButton.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    recordButton
                    recordsButton
                }
            }

            if voice.status != "Ожидание", voice.status != "Аудио готово" {
                Text(voice.status)
                    .font(.footnote)
                    .foregroundStyle(GagarkaPalette.quiet)
            }
        }
        .padding(19)
        .frame(maxWidth: .infinity, minHeight: 258, alignment: .leading)
        .background { GagarkaHeroArtwork() }
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .overlay {
            RoundedRectangle(cornerRadius: 19)
                .strokeBorder(GagarkaPalette.border)
                .allowsHitTesting(false)
        }
    }

    private var recordingStatus: String {
        if voice.isStartingRecording { return "Запускается запись" }
        if voice.isRecording { return "Запись идёт" }
        return voice.glassesMicrophoneState == .active ? "Готово к записи" : "Микрофон очков"
    }

    private var recordButton: some View {
        let recording = voice.isRecording
        let ready = voice.glassesMicrophoneState == .active
        return Button {
            if recording {
                diagnostics.record("ui.ask.stop_recording")
                voice.stopRecording()
            } else if ready {
                diagnostics.record("ui.ask.start_recording")
                voice.startRecording(requiresGlassesMicrophone: true)
            } else {
                diagnostics.record("ui.ask.check_route")
                voice.checkGlassesMicrophone()
            }
        } label: {
            Label(recording ? "Остановить" : ready ? "Начать запись" : "Проверить микрофон",
                  systemImage: recording ? "stop.fill" : ready ? "record.circle" : "mic")
        }
        .buttonStyle(GagarkaButtonStyle(filled: true))
        .disabled(voice.isStartingRecording)
    }

    private var recordsButton: some View {
        Button("Медиа", systemImage: "photo.on.rectangle", action: showRecords)
            .buttonStyle(GagarkaButtonStyle())
    }
}

private struct GagarkaHeroArtwork: View {
    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .trailing) {
                RadialGradient(colors: [
                    Color(red: 0.38, green: 0.46, blue: 0.31),
                    Color(red: 0.18, green: 0.25, blue: 0.17),
                    Color(red: 0.10, green: 0.15, blue: 0.10)
                ], center: UnitPoint(x: 0.86, y: 0.44), startRadius: 10, endRadius: width * 0.7)
                ForEach([CGFloat(0.53), CGFloat(0.72)], id: \.self) { scale in
                    Circle()
                        .strokeBorder(GagarkaPalette.accent.opacity(0.15))
                        .frame(width: width * scale, height: width * scale)
                        .offset(x: width * 0.12, y: -16)
                }
                Image("GlassesHero")
                    .resizable()
                    .scaledToFit()
                    .frame(width: min(width * 0.78, 385))
                    .rotationEffect(.degrees(-7))
                    .offset(x: width * 0.21, y: -16)
                    .shadow(color: .black.opacity(0.6), radius: 10, x: 5, y: 10)
                LinearGradient(colors: [.black.opacity(0.21), .clear],
                               startPoint: .leading, endPoint: .trailing)
            }
            .frame(width: width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

struct GagarkaJournal: View {
    @EnvironmentObject private var voice: VoiceIO
    @EnvironmentObject private var speech: SpeechTranscriber
    @EnvironmentObject private var media: MediaTransfer

    private var recording: URL? {
        voice.isRecording ? nil : voice.lastGlassesRecordingURL ?? voice.lastRecordingURL
    }

    var body: some View {
        GagarkaPanel {
            if let recording {
                ShareLink(item: recording) {
                    GagarkaRow(title: "Аудиозапись", symbol: "waveform",
                               detail: recording.lastPathComponent, accessory: "square.and.arrow.up")
                }
            }
            if !speech.lastTranscript.isEmpty {
                ShareLink(item: speech.lastTranscript) {
                    GagarkaRow(title: "Транскрипт", symbol: "text.quote", detail: speech.lastTranscript,
                               accessory: "square.and.arrow.up")
                }
            }
            if let item = media.latestDownloaded, let url = item.localURL {
                ShareLink(item: url) {
                    GagarkaRow(title: "Медиа с очков", symbol: "photo.on.rectangle",
                               detail: item.filename, accessory: "square.and.arrow.up")
                }
            }
            if recording == nil, speech.lastTranscript.isEmpty, media.latestDownloaded?.localURL == nil {
                Text("Здесь появятся записи, транскрипты и загруженные кадры.")
                    .font(.subheadline)
                    .foregroundStyle(GagarkaPalette.quiet)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }
}
