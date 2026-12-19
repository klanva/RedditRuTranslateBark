import SwiftUI
import UIKit

/// Native iOS Settings sheet opened inside Reddit via 3-finger long press (0.55s).
/// Mirrors the Bark setup UX from PaperlessDiary-iOS-bark and adds Apple on-device EN -> RU translation controls.
struct SettingsSheetView: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var engine = AppleTranslationEngine.shared

    let onClose: () -> Void

    @State private var pasteBuffer = ""
    @State private var barkStatusMessage: String?
    @State private var barkStatusIsError = false
    @State private var isSendingTestPush = false
    @State private var copiedNotice: String?

    private let barkClient = BarkPushClient()

    var body: some View {
        NavigationStack {
            Form {
                translationSection
                barkSection
                relaySection
                aboutSection
            }
            .navigationTitle("Reddit RU + Bark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово", action: onClose)
                        .fontWeight(.semibold)
                }
            }
            .task {
                _ = await engine.refreshPackStatus()
            }
        }
    }

    // MARK: - Apple Translation

    private var translationSection: some View {
        Section {
            Toggle("Автоперевод постов и комментов", isOn: $store.isAutoTranslateEnabled)
            Toggle("Переводить заголовки постов", isOn: $store.translateTitles)
                .disabled(!store.isAutoTranslateEnabled)

            Picker("Режим показа", selection: $store.isBilingualMode) {
                Text("Только перевод").tag(false)
                Text("Перевод + оригинал").tag(true)
            }
            .disabled(!store.isAutoTranslateEnabled)

            HStack {
                Text("Модель Apple EN → RU")
                Spacer()
                Text(engine.packStatus.displayTitle)
                    .font(.footnote)
                    .foregroundStyle(engine.packStatus == .installed ? .green : .orange)
                    .multilineTextAlignment(.trailing)
            }

            Button {
                engine.requestLanguagePackDownload()
            } label: {
                HStack {
                    if engine.isDownloadingPack {
                        ProgressView()
                            .padding(.trailing, 6)
                    }
                    Text(engine.packStatus == .installed ? "Проверить офлайн-модель EN → RU" : "Скачать офлайн-модель EN → RU")
                }
            }

            HStack {
                Text("В кэше переводов")
                Spacer()
                Text("\(engine.cache.count)")
                    .foregroundStyle(.secondary)
            }

            Button("Очистить кэш переводов", role: .destructive) {
                engine.clearCache()
            }
        } header: {
            Text("Локальный перевод (Apple Translation)")
        } footer: {
            Text("Используется системный офлайн-переводчик iOS (0 МБ лишнего веса в IPA). После включения прокрутите ленту — новые карточки переведутся автоматически.")
        }
    }

    // MARK: - Bark Push (ported from PaperlessDiary-iOS-bark)

    private var barkSection: some View {
        Section {
            Toggle("Уведомления через Bark", isOn: $store.barkConfig.isEnabled)

            if store.barkConfig.isEnabled {
                HStack {
                    TextField("Вставить ссылку из Bark (https://api.day.app/KEY)", text: $pasteBuffer)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Применить") {
                        applyPastedBarkDestination()
                    }
                    .buttonStyle(.bordered)
                    .disabled(pasteBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                TextField("Сервер Bark", text: $store.barkConfig.serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("Device Key", text: $store.barkConfig.deviceKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("Группа уведомлений", text: $store.barkConfig.group)
                    .autocorrectionDisabled()

                Picker("Приоритет", selection: $store.barkConfig.level) {
                    ForEach(BarkNotificationLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }

                Picker("Источник пушей", selection: $store.barkConfig.deliveryMode) {
                    ForEach(BarkDeliveryMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Toggle("Переводить текст пуша на русский", isOn: $store.barkConfig.translateNotificationBody)

                TextField("Звук Bark (необязательно)", text: $store.barkConfig.sound)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button {
                    sendTestPush()
                } label: {
                    HStack {
                        if isSendingTestPush {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text("Отправить тестовый пуш в Bark")
                    }
                }
                .disabled(isSendingTestPush || store.barkConfig.trimmedDeviceKey.isEmpty)

                if let status = barkStatusMessage {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(barkStatusIsError ? .red : .green)
                }

                Link("Открыть Bark в App Store", destination: BarkConfiguration.appStoreURL)
            }
        } header: {
            Text("Мгновенные уведомления (Bark)")
        } footer: {
            Text(store.barkConfig.deliveryMode.summary)
        }
    }

    // MARK: - 24/7 Linux Relay Helper

    private var relaySection: some View {
        Section {
            TextField("Ник Reddit (без u/)", text: $store.redditUsername)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField("Приватный RSS feed-токен", text: $store.redditFeedToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("Скопировать готовый .env для сервера") {
                let envText = BarkRelayConfigBuilder.envFile(
                    config: store.barkConfig,
                    redditUser: store.redditUsername,
                    redditFeedToken: store.redditFeedToken
                )
                UIPasteboard.general.string = envText
                copiedNotice = ".env скопирован в буфер обмена"
            }

            Button("Скопировать команду установки на VPS") {
                UIPasteboard.general.string = BarkRelayConfigBuilder.quickInstallCommand
                copiedNotice = "Команда install.sh скопирована"
            }

            if let copiedNotice {
                Text(copiedNotice)
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        } header: {
            Text("Сервер 24/7 (когда Reddit закрыт)")
        } footer: {
            Text("Чтобы пуши приходили при выгруженном Reddit, возьмите приватный feed-токен на old.reddit.com/prefs/feeds/ («your unread messages» → JSON) и разверните relay на Linux-сервере.")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack {
                Text("Жест открытия")
                Spacer()
                Text("3 пальца, удержать 0.55с")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Сборка твика")
                Spacer()
                Text("Reddit 2026.50.0 + MoesReddit")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions

    private func applyPastedBarkDestination() {
        let parsed = BarkConfiguration.parsePastedDestination(pasteBuffer)
        if let server = parsed.serverURL {
            store.barkConfig.serverURL = server
        }
        if !parsed.deviceKey.isEmpty {
            store.barkConfig.deviceKey = parsed.deviceKey
        }
        pasteBuffer = ""
        barkStatusIsError = false
        barkStatusMessage = "Ключ и сервер распознаны."
    }

    private func sendTestPush() {
        isSendingTestPush = true
        barkStatusMessage = nil
        let cfg = store.barkConfig
        Task { @MainActor in
            defer { isSendingTestPush = false }
            do {
                try await barkClient.sendTest(config: cfg)
                barkStatusIsError = false
                barkStatusMessage = "Тестовый пуш отправлен! Проверьте шторку уведомлений."
            } catch {
                barkStatusIsError = true
                barkStatusMessage = error.localizedDescription
            }
        }
    }
}
