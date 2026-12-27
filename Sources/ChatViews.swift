import SwiftUI
import UIKit

// MARK: - Список диалогов Cloud X (на базе родных ЛС SoundCloud)

struct ChatInboxView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showNewChatPicker: Bool = false
    @State private var selectedPeer: SCUser? = nil

    var body: some View {
        NavigationStack {
            Group {
                if !api.isAuthenticated {
                    ContentUnavailableView(
                        "Войдите в SoundCloud",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Чтобы переписываться и обмениваться треками с друзьями, войдите в аккаунт в настройках.")
                    )
                } else if isLoading && api.conversations.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Загружаем диалоги…")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if api.conversations.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(theme.accentColor.opacity(0.8))
                        Text("Пока нет диалогов")
                            .font(.system(size: 18, weight: .bold))
                        Text(errorMessage ?? "Нажмите «+» сверху, чтобы написать другу или отправить ему трек.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)

                        Button {
                            showNewChatPicker = true
                        } label: {
                            Label("Новый диалог", systemImage: "square.and.pencil")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(Capsule().fill(theme.accentColor))
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.95))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                                .listRowBackground(theme.cardBackground(in: systemScheme))
                        }

                        ForEach(api.conversations) { conv in
                            if let peer = conv.peerUser(myID: api.currentUser?.id) {
                                NavigationLink {
                                    ChatThreadView(peer: peer, conversationID: conv.id)
                                } label: {
                                    HStack(spacing: 13) {
                                        ZStack(alignment: .topTrailing) {
                                            ArtistAvatarView(
                                                url: peer.highResAvatarURL,
                                                name: peer.displayName,
                                                size: 46
                                            )
                                            if conv.read == false {
                                                Circle()
                                                    .fill(theme.accentColor)
                                                    .frame(width: 11, height: 11)
                                                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(peer.displayName)
                                                .font(.system(size: 16, weight: conv.read == false ? .bold : .semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)

                                            Text(conv.previewText)
                                                .font(.system(size: 13.5))
                                                .foregroundStyle(conv.read == false ? .primary : .secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)
                                    }
                                    .padding(.vertical, 4)
                                }
                                .listRowBackground(theme.cardBackground(in: systemScheme))
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .refreshable {
                        await reloadConversations()
                    }
                }
            }
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .navigationTitle("Сообщения")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                if api.isAuthenticated {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showNewChatPicker = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 16, weight: .semibold))
                        }
                    }
                }
            }
            .navigationDestination(item: $selectedPeer) { peer in
                ChatThreadView(peer: peer, conversationID: nil)
            }
            .sheet(isPresented: $showNewChatPicker) {
                ChatUserPickerSheet { pickedUser in
                    showNewChatPicker = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        selectedPeer = pickedUser
                    }
                }
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
            }
            .task {
                if api.isAuthenticated {
                    await reloadConversations()
                }
            }
        }
    }

    private func reloadConversations() async {
        isLoading = true
        errorMessage = nil
        do {
            _ = try await api.fetchConversations()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Выбор контакта для нового диалога

private struct ChatUserPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onSelect: (SCUser) -> Void

    @State private var query: String = ""
    @State private var results: [SCUser] = []
    @State private var isSearching: Bool = false

    var body: some View {
        NavigationStack {
            List {
                if !results.isEmpty {
                    Section("Результаты поиска") {
                        ForEach(results) { user in
                            userRow(user)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                } else if isSearching {
                    HStack {
                        Spacer()
                        ProgressView("Ищем пользователей…")
                        Spacer()
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }

                if !api.followedArtists.isEmpty {
                    Section("Ваши подписки") {
                        ForEach(api.followedArtists) { user in
                            userRow(user)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .searchable(text: $query, prompt: "Ник друга на SoundCloud")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .onChange(of: query) { _, newVal in
                let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    results = []
                } else if trimmed.count >= 2 {
                    Task { await runSearch() }
                }
            }
            .navigationTitle("Новый диалог")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }

    private func userRow(_ user: SCUser) -> some View {
        Button {
            onSelect(user)
        } label: {
            HStack(spacing: 12) {
                ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("@\(user.username)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        results = (try? await api.searchArtists(query: trimmed, limit: 15)) ?? []
        isSearching = false
    }
}

// MARK: - Экран переписки с карточками треков

struct ChatThreadView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let peer: SCUser
    let conversationID: String?

    @State private var messages: [SCMessage] = []
    @State private var draftText: String = ""
    @State private var isLoading: Bool = false
    @State private var isSending: Bool = false
    @State private var errorMessage: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        if isLoading && messages.isEmpty {
                            ProgressView("Загружаем историю…")
                                .padding(.top, 40)
                        } else if messages.isEmpty {
                            Text("Напишите первое сообщение или отправьте текущий трек кнопкой с нотой слева.")
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                                .padding(.top, 44)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                        }

                        ForEach(messages) { msg in
                            let isMine = (msg.effectiveSenderID == api.currentUser?.id)
                            ChatMessageBubble(message: msg, isMine: isMine)
                                .id(msg.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .onChange(of: messages.count) { _, _ in
                    if let lastID = messages.last?.id {
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            // Поле ввода + кнопка вставки играющего трека в 1 тап
            HStack(spacing: 10) {
                if let currentTrack = player.currentTrack, let trackURL = currentTrack.permalinkURL, !trackURL.isEmpty {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let prefix = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let composed = prefix.isEmpty ? trackURL : "\(prefix)\n\(trackURL)"
                        Task { await send(text: composed) }
                    } label: {
                        Image(systemName: "music.note")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(theme.accentColor.opacity(0.14)))
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                    .disabled(isSending)
                    .accessibilityLabel("Отправить текущий трек")
                }

                TextField("Сообщение…", text: $draftText, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(theme.cardBackground(in: systemScheme))
                    )

                Button {
                    let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    Task { await send(text: text) }
                } label: {
                    Group {
                        if isSending {
                            ProgressView().tint(.white).scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(
                        Circle().fill(
                            draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.secondary.opacity(0.35)
                                : theme.accentColor
                        )
                    )
                }
                .disabled(isSending || draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(theme.backgroundColor(in: systemScheme))
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle(peer.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ArtistAvatarView(url: peer.highResAvatarURL, name: peer.displayName, size: 28)
            }
        }
        .task {
            await loadMessages(showSpinner: true)
            await api.markConversationRead(peerID: peer.id)
            // Мягкий опрос новых сообщений каждые 6 сек, пока открыт чат
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { break }
                await loadMessages(showSpinner: false)
            }
        }
    }

    private func loadMessages(showSpinner: Bool) async {
        if showSpinner { isLoading = true }
        do {
            let fetched = try await api.fetchConversationMessages(peerID: peer.id, conversationID: conversationID)
            messages = fetched
            errorMessage = nil
        } catch {
            if showSpinner {
                errorMessage = error.localizedDescription
            }
        }
        if showSpinner { isLoading = false }
    }

    private func send(text: String) async {
        guard !isSending else { return }
        isSending = true
        errorMessage = nil
        do {
            let sent = try await api.sendMessage(toPeerID: peer.id, content: text)
            draftText = ""
            messages.append(sent)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            errorMessage = "Не удалось отправить: \(error.localizedDescription)"
        }
        isSending = false
    }
}

// MARK: - Пузырь сообщения + встроенная карточка трека SoundCloud

private struct ChatMessageBubble: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    let message: SCMessage
    let isMine: Bool

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 44) }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 6) {
                if let scURL = message.extractedSoundCloudURL {
                    ChatTrackCardView(url: scURL, isMine: isMine)
                }

                let textBody = message.extractedSoundCloudURL != nil
                    ? message.textWithoutSoundCloudURL
                    : message.content

                if !textBody.isEmpty {
                    Text(textBody)
                        .font(.system(size: 15))
                        .foregroundStyle(isMine ? Color.white : Color.primary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(isMine ? theme.accentColor : theme.cardBackground(in: systemScheme))
                        )
                }
            }

            if !isMine { Spacer(minLength: 44) }
        }
    }
}

private struct ChatTrackCardView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let url: URL
    let isMine: Bool

    @State private var resolvedTrack: SCTrack? = nil
    @State private var didFailResolve: Bool = false

    var body: some View {
        Group {
            if let track = resolvedTrack {
                let isCurrent = (player.currentTrack?.id == track.id)
                HStack(spacing: 12) {
                    Button {
                        if isCurrent {
                            player.togglePlayPause()
                        } else {
                            player.playTrack(track, in: [track])
                        }
                    } label: {
                        ZStack {
                            ArtworkImageView(
                                url: track.highResArtworkURL,
                                trackId: track.id,
                                cornerRadius: 9
                            )
                            .frame(width: 54, height: 54)

                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.black.opacity(isCurrent ? 0.45 : 0.25))
                                .frame(width: 54, height: 54)

                            Image(systemName: (isCurrent && player.isPlaying) ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.displayTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(track.artistName)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .semibold))
                            Text(track.formattedDuration)
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                        }
                        .foregroundStyle(theme.accentColor)
                    }

                    Spacer(minLength: 4)
                }
                .padding(10)
                .frame(maxWidth: 276)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    isMine ? theme.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                                    lineWidth: 1
                                )
                        )
                )
            } else if didFailResolve {
                Link(destination: url) {
                    Label(url.absoluteString, systemImage: "link")
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(theme.cardBackground(in: systemScheme))
                        )
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("Загружаем трек…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                )
            }
        }
        .task(id: url.absoluteString) {
            if let cached = api.resolvedChatTracks[url.absoluteString] {
                resolvedTrack = cached
                return
            }
            if let track = await api.resolveChatTrack(urlString: url.absoluteString) {
                withAnimation(.easeOut(duration: 0.2)) {
                    resolvedTrack = track
                }
            } else {
                didFailResolve = true
            }
        }
    }
}

// MARK: - Быстрая отправка трека другу из меню «Поделиться / Отправить в чат»

struct ShareTrackToChatSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack

    @State private var commentText: String = ""
    @State private var searchQuery: String = ""
    @State private var searchResults: [SCUser] = []
    @State private var isSearching: Bool = false
    @State private var sendingToUserID: Int? = nil
    @State private var sentUserIDs: Set<Int> = []
    @State private var errorMessage: String? = nil

    private var recentPeers: [SCUser] {
        var seen = Set<Int>()
        var list: [SCUser] = []
        let myID = api.currentUser?.id
        for conv in api.conversations {
            if let peer = conv.peerUser(myID: myID), seen.insert(peer.id).inserted {
                list.append(peer)
            }
        }
        for artist in api.followedArtists where seen.insert(artist.id).inserted {
            list.append(artist)
        }
        return list
    }

    var body: some View {
        NavigationStack {
            List {
                // Превью отправляемого трека + комментарий
                Section {
                    HStack(spacing: 12) {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 8
                        )
                        .frame(width: 48, height: 48)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.displayTitle)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            Text(track.artistName)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    TextField("Добавить комментарий (необязательно)…", text: $commentText)
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }

                if !searchResults.isEmpty {
                    Section("Результаты поиска") {
                        ForEach(searchResults) { user in
                            sendContactRow(user)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                } else if isSearching {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView("Ищем…")
                            Spacer()
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }

                if !recentPeers.isEmpty {
                    Section("Контакты и подписки") {
                        ForEach(recentPeers) { user in
                            sendContactRow(user)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .searchable(text: $searchQuery, prompt: "Найти друга по нику")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .onChange(of: searchQuery) { _, val in
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    searchResults = []
                } else if trimmed.count >= 2 {
                    Task { await runSearch() }
                }
            }
            .navigationTitle("Отправить в чат")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .task {
                if api.isAuthenticated && api.conversations.isEmpty {
                    _ = try? await api.fetchConversations()
                }
            }
        }
    }

    private func sendContactRow(_ user: SCUser) -> some View {
        let isSent = sentUserIDs.contains(user.id)
        let isBusy = (sendingToUserID == user.id)
        return HStack(spacing: 12) {
            ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(user.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text("@\(user.username)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                Task { await sendTrack(to: user) }
            } label: {
                Group {
                    if isBusy {
                        ProgressView().scaleEffect(0.8)
                    } else if isSent {
                        Label("Отправлено", systemImage: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text("Отправить")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(theme.accentColor))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isSent)
        }
    }

    private func runSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchResults = (try? await api.searchArtists(query: trimmed, limit: 15)) ?? []
        isSearching = false
    }

    private func sendTrack(to user: SCUser) async {
        guard let trackURL = track.permalinkURL, !trackURL.isEmpty else {
            errorMessage = "У этого трека нет ссылки SoundCloud."
            return
        }
        sendingToUserID = user.id
        errorMessage = nil
        let comment = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = comment.isEmpty ? trackURL : "\(comment)\n\(trackURL)"
        do {
            _ = try await api.sendMessage(toPeerID: user.id, content: payload)
            sentUserIDs.insert(user.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            player.showToast("Отправлено: \(user.displayName)", icon: "paperplane.fill")
        } catch {
            errorMessage = "Ошибка отправки: \(error.localizedDescription)"
        }
        sendingToUserID = nil
    }
}
