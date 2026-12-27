import SwiftUI
import UIKit

// MARK: - Локальное хранилище реакций на сообщения (мгновенный отклик без стороннего сервера)

@MainActor
final class ChatReactionsStore: ObservableObject {
    static let shared = ChatReactionsStore()
    private let key = "sc.chat.reactions.v1"

    @Published private(set) var reactionsByMessageID: [String: [String]] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            reactionsByMessageID = decoded
        }
    }

    func toggleReaction(_ emoji: String, for messageID: String) {
        var list = reactionsByMessageID[messageID] ?? []
        if let idx = list.firstIndex(of: emoji) {
            list.remove(at: idx)
        } else {
            list.append(emoji)
        }
        if list.isEmpty {
            reactionsByMessageID.removeValue(forKey: messageID)
        } else {
            reactionsByMessageID[messageID] = list
        }
        if let encoded = try? JSONEncoder().encode(reactionsByMessageID) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
}

// MARK: - Полноценная страница «Сообщения» (пушится в NavigationStack, не модальное окно)

struct ChatInboxView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil
    @State private var searchQuery: String = ""
    @State private var searchResults: [SCUser] = []
    @State private var isSearching: Bool = false

    private var quickContacts: [SCUser] {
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
        return Array(list.prefix(14))
    }

    var body: some View {
        Group {
            if !api.isAuthenticated {
                ContentUnavailableView(
                    "Войдите в SoundCloud",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Чтобы переписываться и делиться треками с друзьями, войдите в аккаунт в настройках.")
                )
            } else {
                List {
                    // Поиск пользователей SoundCloud
                    if !searchResults.isEmpty {
                        Section("Найдено на SoundCloud") {
                            ForEach(searchResults) { user in
                                NavigationLink(value: AppNavigationRoute.chatThread(user, nil)) {
                                    HStack(spacing: 12) {
                                        ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 42)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(user.displayName)
                                                .font(.system(size: 15.5, weight: .semibold))
                                                .foregroundStyle(.primary)
                                            Text("@\(user.username) • Написать")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                        .listRowBackground(theme.cardBackground(in: systemScheme))
                    } else if isSearching {
                        Section {
                            HStack {
                                Spacer()
                                ProgressView("Ищем друзей…")
                                Spacer()
                            }
                        }
                        .listRowBackground(theme.cardBackground(in: systemScheme))
                    }

                    // Быстрая горизонтальная полоса контактов (как в iMessage / Telegram)
                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !quickContacts.isEmpty {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(quickContacts) { user in
                                        NavigationLink(value: AppNavigationRoute.chatThread(user, conversationIDFor(peerID: user.id))) {
                                            VStack(spacing: 6) {
                                                ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 54)
                                                Text(user.displayName)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                    .frame(width: 62)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 2)
                            }
                        } header: {
                            Text("Быстрый доступ")
                        }
                        .listRowBackground(theme.cardBackground(in: systemScheme))
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                        }
                        .listRowBackground(theme.cardBackground(in: systemScheme))
                    }

                    // Список диалогов
                    Section("Диалоги") {
                        if isLoading && api.conversations.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView("Загружаем диалоги…")
                                    .padding(.vertical, 16)
                                Spacer()
                            }
                        } else if api.conversations.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 28))
                                    .foregroundStyle(theme.accentColor.opacity(0.8))
                                Text("Пока нет диалогов")
                                    .font(.system(size: 15.5, weight: .semibold))
                                Text("Выберите контакт выше или введите ник друга в поиске сверху.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                        } else {
                            ForEach(api.conversations) { conv in
                                if let peer = conv.peerUser(myID: api.currentUser?.id) {
                                    NavigationLink(value: AppNavigationRoute.chatThread(peer, conv.id)) {
                                        HStack(spacing: 13) {
                                            ZStack(alignment: .topTrailing) {
                                                ArtistAvatarView(
                                                    url: peer.highResAvatarURL,
                                                    name: peer.displayName,
                                                    size: 48
                                                )
                                                if conv.read == false {
                                                    Circle()
                                                        .fill(theme.accentColor)
                                                        .frame(width: 11, height: 11)
                                                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                                }
                                            }

                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack {
                                                    Text(peer.displayName)
                                                        .font(.system(size: 16, weight: conv.read == false ? .bold : .semibold))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    if let ts = ChatDateFormatter.shortRelative(conv.lastMessageAt) {
                                                        Text(ts)
                                                            .font(.system(size: 12))
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }

                                                Text(conv.previewText)
                                                    .font(.system(size: 13.5))
                                                    .foregroundStyle(conv.read == false ? .primary : .secondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                        .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }
                .scrollContentBackground(.hidden)
                .refreshable {
                    await reloadConversations()
                }
            }
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Сообщения")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Найти друга по нику SoundCloud")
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
        .task {
            if api.isAuthenticated {
                await reloadConversations()
            }
        }
    }

    private func conversationIDFor(peerID: Int) -> String? {
        api.conversations.first(where: { $0.peerUser(myID: api.currentUser?.id)?.id == peerID })?.id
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

    private func runSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchResults = (try? await api.searchArtists(query: trimmed, limit: 15)) ?? []
        isSearching = false
    }
}

// MARK: - Полноценный экран чата (даты, время, ответы, реакции, карточки треков с лайком, пикер треков)

struct ChatThreadView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var reactionsStore = ChatReactionsStore.shared

    let peer: SCUser
    let conversationID: String?

    @State private var messages: [SCMessage] = []
    @State private var draftText: String = ""
    @State private var replyToMessage: SCMessage? = nil
    @State private var isLoading: Bool = false
    @State private var isSending: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showTrackPickerSheet: Bool = false
    @State private var forwardTrack: SCTrack? = nil

    private let quickEmojis = ["🔥", "❤️", "👍", "😭", "💀"]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        if isLoading && messages.isEmpty {
                            ProgressView("Загружаем историю…")
                                .padding(.top, 44)
                        } else if messages.isEmpty {
                            VStack(spacing: 10) {
                                ArtistAvatarView(url: peer.highResAvatarURL, name: peer.displayName, size: 64)
                                Text(peer.displayName)
                                    .font(.system(size: 18, weight: .bold))
                                Text("Напишите сообщение или прикрепите трек кнопкой с нотой слева.")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 28)
                            }
                            .padding(.top, 44)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                        }

                        ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                            let prevMsg = idx > 0 ? messages[idx - 1] : nil
                            if shouldShowDayHeader(current: msg, previous: prevMsg),
                               let headerTitle = ChatDateFormatter.dayHeader(msg.sentAt) {
                                Text(headerTitle)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(theme.cardBackground(in: systemScheme).opacity(0.9)))
                                    .padding(.vertical, 4)
                            }

                            let isMine = (msg.effectiveSenderID == api.currentUser?.id)
                            ChatMessageBubble(
                                message: msg,
                                isMine: isMine,
                                reactions: reactionsStore.reactionsByMessageID[msg.id] ?? [],
                                onReply: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        replyToMessage = msg
                                    }
                                },
                                onToggleReaction: { emoji in
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                                        reactionsStore.toggleReaction(emoji, for: msg.id)
                                    }
                                },
                                onForwardTrack: { track in
                                    forwardTrack = track
                                }
                            )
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

            // Плашка ответа (Reply preview)
            if let reply = replyToMessage {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(theme.accentColor)
                        .frame(width: 3, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reply.effectiveSenderID == api.currentUser?.id ? "Ответ себе" : "Ответ: \(peer.displayName)")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(theme.accentColor)
                        Text(reply.content.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            replyToMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.cardBackground(in: systemScheme))
            }

            Divider()

            // Панель ввода: выбор трека (текущий / любимые / поиск) + поле + отправка
            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showTrackPickerSheet = true
                } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(theme.accentColor.opacity(0.14)))
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                .disabled(isSending)
                .accessibilityLabel("Прикрепить трек")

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
                NavigationLink(value: AppNavigationRoute.artist(peer)) {
                    ArtistAvatarView(url: peer.highResAvatarURL, name: peer.displayName, size: 30)
                }
            }
        }
        .sheet(isPresented: $showTrackPickerSheet) {
            ChatAttachTrackSheet { chosenTrack in
                showTrackPickerSheet = false
                if let url = chosenTrack.permalinkURL, !url.isEmpty {
                    let prefix = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let composed = prefix.isEmpty ? url : "\(prefix)\n\(url)"
                    Task { await send(text: composed) }
                }
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
        .sheet(item: $forwardTrack) { track in
            ShareTrackToChatSheetView(track: track)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .task {
            await loadMessages(showSpinner: true)
            await api.markConversationRead(peerID: peer.id)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                await loadMessages(showSpinner: false)
            }
        }
    }

    private func shouldShowDayHeader(current: SCMessage, previous: SCMessage?) -> Bool {
        guard let curDate = ChatDateFormatter.parse(current.sentAt) else { return false }
        guard let prev = previous, let prevDate = ChatDateFormatter.parse(prev.sentAt) else { return true }
        return !Calendar.current.isDate(curDate, inSameDayAs: prevDate)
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
        var finalPayload = text
        if let reply = replyToMessage {
            let snippet = String(reply.content.replacingOccurrences(of: "\n", with: " ").prefix(64))
            finalPayload = "↩︎ «\(snippet)»\n\(text)"
        }
        do {
            let sent = try await api.sendMessage(toPeerID: peer.id, content: finalPayload)
            draftText = ""
            replyToMessage = nil
            messages.append(sent)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            errorMessage = "Не удалось отправить: \(error.localizedDescription)"
        }
        isSending = false
    }
}

// MARK: - Выбор трека для отправки прямо внутри чата (Сейчас играет / Любимые / Поиск)

private struct ChatAttachTrackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onPickTrack: (SCTrack) -> Void

    @State private var query: String = ""
    @State private var searchResults: [SCTrack] = []
    @State private var isSearching: Bool = false

    private var filteredLikes: [SCTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(api.likedTracks.prefix(40)) }
        return api.likedTracks.filter {
            $0.displayTitle.lowercased().contains(q) || $0.artistName.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let cur = player.currentTrack, cur.permalinkURL != nil {
                    Section("Сейчас играет") {
                        pickTrackRow(cur)
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }

                if !searchResults.isEmpty {
                    Section("Найдено на SoundCloud") {
                        ForEach(searchResults) { tr in
                            pickTrackRow(tr)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                } else if isSearching {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView("Ищем треки…")
                            Spacer()
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }

                if !filteredLikes.isEmpty {
                    Section("Любимые треки") {
                        ForEach(filteredLikes) { tr in
                            pickTrackRow(tr)
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .searchable(text: $query, prompt: "Поиск трека…")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .navigationTitle("Прикрепить трек")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }

    private func pickTrackRow(_ track: SCTrack) -> some View {
        Button {
            onPickTrack(track)
        } label: {
            HStack(spacing: 11) {
                ArtworkImageView(url: track.highResArtworkURL, trackId: track.id, cornerRadius: 7)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(track.artistName)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "paperplane.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.accentColor)
            }
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        searchResults = (try? await api.searchTracks(query: q, limit: 18)) ?? []
        isSearching = false
    }
}

// MARK: - Пузырь сообщения + реакции + время + интерактивная карточка трека

private struct ChatMessageBubble: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    let message: SCMessage
    let isMine: Bool
    let reactions: [String]
    let onReply: () -> Void
    let onToggleReaction: (String) -> Void
    let onForwardTrack: (SCTrack) -> Void

    private let reactionPalette = ["🔥", "❤️", "👍", "😭", "💀"]

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 40) }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 5) {
                if let scURL = message.extractedSoundCloudURL {
                    ChatTrackCardView(
                        url: scURL,
                        isMine: isMine,
                        onForwardTrack: onForwardTrack
                    )
                }

                let textBody = message.extractedSoundCloudURL != nil
                    ? message.textWithoutSoundCloudURL
                    : message.content

                if !textBody.isEmpty {
                    VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                        Text(textBody)
                            .font(.system(size: 15))
                            .foregroundStyle(isMine ? Color.white : Color.primary)

                        if let hhmm = ChatDateFormatter.timeOnly(message.sentAt) {
                            Text(hhmm)
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(isMine ? Color.white.opacity(0.72) : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(isMine ? theme.accentColor : theme.cardBackground(in: systemScheme))
                    )
                } else if let hhmm = ChatDateFormatter.timeOnly(message.sentAt) {
                    Text(hhmm)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if !reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(reactions, id: \.self) { emoji in
                            Button {
                                onToggleReaction(emoji)
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 13))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill(theme.cardBackground(in: systemScheme))
                                            .overlay(Capsule().strokeBorder(theme.accentColor.opacity(0.35), lineWidth: 0.7))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .contextMenu {
                Button {
                    onReply()
                } label: {
                    Label("Ответить", systemImage: "arrowshape.turn.up.left")
                }

                Button {
                    UIPasteboard.general.string = message.content
                } label: {
                    Label("Скопировать", systemImage: "doc.on.doc")
                }

                Menu {
                    ForEach(reactionPalette, id: \.self) { emoji in
                        Button {
                            onToggleReaction(emoji)
                        } label: {
                            Text(emoji)
                        }
                    }
                } label: {
                    Label("Реакция", systemImage: "face.smiling")
                }
            }

            if !isMine { Spacer(minLength: 40) }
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
    let onForwardTrack: (SCTrack) -> Void

    @State private var resolvedTrack: SCTrack? = nil
    @State private var didFailResolve: Bool = false

    var body: some View {
        Group {
            if let track = resolvedTrack {
                let isCurrent = (player.currentTrack?.id == track.id)
                let isLiked = api.isTrackLiked(track.id)

                HStack(spacing: 11) {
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

                    NavigationLink(value: AppNavigationRoute.release(.single(track, resolveParentAlbum: true))) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.displayTitle)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(track.artistName)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            HStack(spacing: 5) {
                                Image(systemName: "waveform")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(track.formattedDuration)
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(theme.accentColor)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 2)

                    Button {
                        let willLike = !isLiked
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            try? await api.toggleLike(for: track)
                            player.showToast(
                                willLike ? "Добавлено в любимые" : "Удалено из любимых",
                                icon: willLike ? "heart.fill" : "heart.slash"
                            )
                        }
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isLiked ? theme.accentColor : .secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .frame(maxWidth: 288)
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
                .contextMenu {
                    Button {
                        player.insertNextInQueue(track)
                    } label: {
                        Label("Играть следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                    Button {
                        onForwardTrack(track)
                    } label: {
                        Label("Переслать другу…", systemImage: "paperplane.fill")
                    }
                }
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

// MARK: - Форматирование дат и времени в чате

private enum ChatDateFormatter {
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM"
        return f
    }()

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoWithFrac.date(from: raw) ?? isoBasic.date(from: raw)
    }

    static func timeOnly(_ raw: String?) -> String? {
        guard let d = parse(raw) else { return nil }
        return timeFmt.string(from: d)
    }

    static func dayHeader(_ raw: String?) -> String? {
        guard let d = parse(raw) else { return nil }
        if Calendar.current.isDateInToday(d) { return "Сегодня" }
        if Calendar.current.isDateInYesterday(d) { return "Вчера" }
        return dayFmt.string(from: d)
    }

    static func shortRelative(_ raw: String?) -> String? {
        guard let d = parse(raw) else { return nil }
        if Calendar.current.isDateInToday(d) { return timeFmt.string(from: d) }
        if Calendar.current.isDateInYesterday(d) { return "Вчера" }
        return dayFmt.string(from: d)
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
