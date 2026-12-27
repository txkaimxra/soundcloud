import SwiftUI
import UIKit

// MARK: - Полноценная страница «Сообщения» (Cloud X Direct Chat: iPhone ↔ Windows ПК, без капчи)

struct ChatInboxView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var chat = CloudXChatManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var searchQuery: String = ""
    @State private var searchResults: [SCUser] = []
    @State private var isSearching: Bool = false

    private var quickContacts: [SCUser] {
        var seen = Set<Int>()
        var list: [SCUser] = []
        if let me = api.currentUser, seen.insert(me.id).inserted {
            list.append(me)
        }
        for conv in chat.conversations {
            if seen.insert(conv.peerID).inserted {
                list.append(conv.toPeerUser())
            }
        }
        for artist in api.followedArtists where seen.insert(artist.id).inserted {
            list.append(artist)
        }
        return Array(list.prefix(15))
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

                    // Быстрая горизонтальная полоса контактов (включая «Избранное» для себя)
                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !quickContacts.isEmpty {
                        Section("Быстрый доступ") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(quickContacts) { user in
                                        let isSelf = (user.id == api.currentUser?.id)
                                        NavigationLink(value: AppNavigationRoute.chatThread(user, nil)) {
                                            VStack(spacing: 6) {
                                                if isSelf {
                                                    ZStack {
                                                        Circle()
                                                            .fill(theme.accentColor.gradient)
                                                            .frame(width: 54, height: 54)
                                                        Image(systemName: "bookmark.fill")
                                                            .font(.system(size: 22, weight: .semibold))
                                                            .foregroundStyle(.white)
                                                    }
                                                } else {
                                                    ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 54)
                                                }
                                                Text(isSelf ? "Избранное" : user.displayName)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                    .frame(width: 64)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 2)
                            }
                        }
                        .listRowBackground(theme.cardBackground(in: systemScheme))
                    }

                    // Список диалогов Cloud X
                    Section {
                        if chat.conversations.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "bubble.left.and.bubble.right.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(theme.accentColor.opacity(0.85))
                                Text("Пока нет диалогов")
                                    .font(.system(size: 15.5, weight: .semibold))
                                Text("Нажмите на «Избранное» выше (чтобы кидать треки между телефоном и ПК) или найдите друга по нику в поиске сверху.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                        } else {
                            ForEach(chat.conversations) { conv in
                                let peer = conv.toPeerUser()
                                let isSelf = (conv.peerID == api.currentUser?.id)
                                let isUnread = chat.unreadPeerIDs.contains(conv.peerID)
                                NavigationLink(value: AppNavigationRoute.chatThread(peer, nil)) {
                                    HStack(spacing: 13) {
                                        ZStack(alignment: .topTrailing) {
                                            if isSelf {
                                                ZStack {
                                                    Circle()
                                                        .fill(theme.accentColor.gradient)
                                                        .frame(width: 48, height: 48)
                                                    Image(systemName: "bookmark.fill")
                                                        .font(.system(size: 19, weight: .semibold))
                                                        .foregroundStyle(.white)
                                                }
                                            } else {
                                                ArtistAvatarView(
                                                    url: peer.highResAvatarURL,
                                                    name: peer.displayName,
                                                    size: 48
                                                )
                                            }
                                            if isUnread {
                                                Circle()
                                                    .fill(theme.accentColor)
                                                    .frame(width: 11, height: 11)
                                                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack {
                                                Text(isSelf ? "Избранное (Заметки)" : peer.displayName)
                                                    .font(.system(size: 16, weight: isUnread ? .bold : .semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                if let ts = ChatDateFormatter.shortRelative(conv.lastAt) {
                                                    Text(ts)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }

                                            Text(conv.lastText)
                                                .font(.system(size: 13.5))
                                                .foregroundStyle(isUnread ? .primary : .secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Диалоги")
                            Spacer()
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(chat.isConnected ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(chat.isConnected ? "В сети" : "Подключение…")
                                    .font(.system(size: 11, weight: .medium))
                                    .textCase(nil)
                            }
                        }
                    }
                    .listRowBackground(theme.cardBackground(in: systemScheme))
                }
                .scrollContentBackground(.hidden)
                .refreshable {
                    chat.reconnectNow()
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
        .onAppear {
            chat.start()
        }
    }

    private func runSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchResults = (try? await api.searchArtists(query: trimmed, limit: 15)) ?? []
        isSearching = false
    }
}

// MARK: - Полноценный экран чата (мгновенная доставка iPhone ↔ ПК, даты, ответы, общие реакции, карточки треков с лайком)

struct ChatThreadView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var chat = CloudXChatManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let peer: SCUser
    let conversationID: String?

    @State private var draftText: String = ""
    @State private var replyToMessage: CloudXChatMessage? = nil
    @State private var showTrackPickerSheet: Bool = false
    @State private var forwardTrack: SCTrack? = nil

    private var isSelfChat: Bool {
        peer.id == api.currentUser?.id
    }

    private var messages: [CloudXChatMessage] {
        chat.messages(forPeerID: peer.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        if messages.isEmpty {
                            VStack(spacing: 10) {
                                if isSelfChat {
                                    ZStack {
                                        Circle()
                                            .fill(theme.accentColor.gradient)
                                            .frame(width: 64, height: 64)
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 26, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                    Text("Избранное")
                                        .font(.system(size: 18, weight: .bold))
                                    Text("Кидайте сюда треки и заметки — они мгновенно появятся на вашем ПК и iPhone.")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 28)
                                } else {
                                    ArtistAvatarView(url: peer.highResAvatarURL, name: peer.displayName, size: 64)
                                    Text(peer.displayName)
                                        .font(.system(size: 18, weight: .bold))
                                    Text("Напишите сообщение или прикрепите трек кнопкой с нотой слева — работает мгновенно между iPhone и ПК.")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 28)
                                }
                            }
                            .padding(.top, 44)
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

                            let isMine = (msg.senderID == api.currentUser?.id)
                            ChatMessageBubble(
                                message: msg,
                                isMine: isMine,
                                onReply: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        replyToMessage = msg
                                    }
                                },
                                onToggleReaction: { emoji in
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                                        chat.toggleReaction(emoji, messageID: msg.id, peerID: peer.id)
                                    }
                                },
                                onDelete: isMine ? {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        chat.deleteMessage(messageID: msg.id, peerID: peer.id)
                                    }
                                } : nil,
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
                .onAppear {
                    if let lastID = messages.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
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
                        Text(reply.senderID == api.currentUser?.id ? "Ответ себе" : "Ответ: \(peer.displayName)")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(theme.accentColor)
                        Text(replyPreviewText(reply))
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

            // Панель ввода: выбор трека + поле + отправка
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
                .accessibilityLabel("Прикрепить трек")

                TextField("Сообщение…", text: $draftText, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(theme.cardBackground(in: systemScheme))
                    )
                    .onChange(of: draftText) { _, newValue in
                        if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSelfChat {
                            chat.sendTyping(toPeerID: peer.id)
                        }
                    }

                Button {
                    let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    send(text: text, track: nil)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            Circle().fill(
                                draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.secondary.opacity(0.35)
                                    : theme.accentColor
                            )
                        )
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(theme.backgroundColor(in: systemScheme))
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(isSelfChat ? "Избранное" : peer.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    if !isSelfChat && chat.isPeerTyping(peer.id) {
                        Text("печатает…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.accentColor)
                            .transition(.opacity)
                    } else if isSelfChat {
                        Text("Заметки • iPhone ↔ ПК")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    if !isSelfChat {
                        NavigationLink(value: AppNavigationRoute.artist(peer)) {
                            ArtistAvatarView(url: peer.highResAvatarURL, name: peer.displayName, size: 28)
                        }
                    }
                    Menu {
                        if !messages.isEmpty {
                            Button(role: .destructive) {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    chat.clearConversation(peerID: peer.id)
                                }
                            } label: {
                                Label("Очистить переписку", systemImage: "trash")
                            }
                        }
                        Button {
                            chat.reconnectNow()
                        } label: {
                            Label("Переподключить чат", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .sheet(isPresented: $showTrackPickerSheet) {
            ChatAttachTrackSheet { chosenTrack in
                showTrackPickerSheet = false
                let caption = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                send(text: caption, track: chosenTrack)
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
        .sheet(item: $forwardTrack) { track in
            ShareTrackToChatSheetView(track: track)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .onAppear {
            chat.openThread(peerID: peer.id)
        }
        .onDisappear {
            chat.closeThread(peerID: peer.id)
        }
    }

    private func replyPreviewText(_ msg: CloudXChatMessage) -> String {
        if let tr = msg.track {
            return msg.text.isEmpty ? "♪ \(tr.title) — \(tr.artist)" : "♪ \(tr.title): \(msg.text)"
        }
        return msg.text.replacingOccurrences(of: "\n", with: " ")
    }

    private func shouldShowDayHeader(current: CloudXChatMessage, previous: CloudXChatMessage?) -> Bool {
        guard let curDate = ChatDateFormatter.parse(current.sentAt) else { return false }
        guard let prev = previous, let prevDate = ChatDateFormatter.parse(prev.sentAt) else { return true }
        return !Calendar.current.isDate(curDate, inSameDayAs: prevDate)
    }

    private func send(text: String, track: SCTrack?) {
        let replyQuote = replyToMessage.map { String(replyPreviewText($0).prefix(64)) }
        chat.sendMessage(to: peer, text: text, replyTo: replyQuote, track: track)
        draftText = ""
        replyToMessage = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                if let cur = player.currentTrack {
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

// MARK: - Пузырь сообщения + общие реакции + цитата ответа + время + мгновенная карточка трека

private struct ChatMessageBubble: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    let message: CloudXChatMessage
    let isMine: Bool
    let onReply: () -> Void
    let onToggleReaction: (String) -> Void
    let onDelete: (() -> Void)?
    let onForwardTrack: (SCTrack) -> Void

    private let reactionPalette = ["🔥", "❤️", "👍", "😭", "💀"]

    private var reactionEntries: [(emoji: String, count: Int)] {
        guard let rx = message.reactions else { return [] }
        return rx.compactMap { k, v in v.isEmpty ? nil : (k, v.count) }
            .sorted { $0.emoji < $1.emoji }
    }

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 40) }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 5) {
                if let chatTrack = message.track {
                    ChatTrackCardView(
                        chatTrack: chatTrack,
                        isMine: isMine,
                        onForwardTrack: onForwardTrack
                    )
                }

                if !message.text.isEmpty || (message.replyTo?.isEmpty == false) {
                    VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                        if let reply = message.replyTo, !reply.isEmpty {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(isMine ? Color.white.opacity(0.65) : theme.accentColor)
                                    .frame(width: 2.5, height: 18)
                                Text(reply)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(isMine ? Color.white.opacity(0.85) : Color.secondary)
                                    .lineLimit(1)
                            }
                        }

                        if !message.text.isEmpty {
                            Text(message.text)
                                .font(.system(size: 15))
                                .foregroundStyle(isMine ? Color.white : Color.primary)
                        }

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

                if !reactionEntries.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(reactionEntries, id: \.emoji) { item in
                            Button {
                                onToggleReaction(item.emoji)
                            } label: {
                                HStack(spacing: 3) {
                                    Text(item.emoji)
                                        .font(.system(size: 13))
                                    if item.count > 1 {
                                        Text("\(item.count)")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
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

                if !message.text.isEmpty {
                    Button {
                        UIPasteboard.general.string = message.text
                    } label: {
                        Label("Скопировать", systemImage: "doc.on.doc")
                    }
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

                if let onDelete {
                    Divider()
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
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

    let chatTrack: CloudXChatTrack
    let isMine: Bool
    let onForwardTrack: (SCTrack) -> Void

    @State private var fullTrack: SCTrack? = nil

    private var effectiveTrack: SCTrack {
        fullTrack ?? chatTrack.toSCTrack()
    }

    var body: some View {
        let track = effectiveTrack
        let isCurrent = (player.currentTrack?.id == chatTrack.id)
        let isLiked = api.isTrackLiked(chatTrack.id)

        HStack(spacing: 11) {
            Button {
                if isCurrent {
                    player.togglePlayPause()
                } else {
                    Task {
                        let playable = await resolvePlayableTrack()
                        player.playTrack(playable, in: [playable])
                    }
                }
            } label: {
                ZStack {
                    ArtworkImageView(
                        url: chatTrack.highResArtworkURL,
                        trackId: chatTrack.id,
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
                    Text(chatTrack.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(chatTrack.artist)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 10, weight: .semibold))
                        Text(chatTrack.formattedDuration)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(theme.accentColor)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 2)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    let resolved = await resolvePlayableTrack()
                    player.insertNextInQueue(resolved)
                }
            } label: {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            Button {
                let willLike = !isLiked
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    let resolved = await resolvePlayableTrack()
                    try? await api.toggleLike(for: resolved)
                    player.showToast(
                        willLike ? "Добавлено в любимые" : "Удалено из любимых",
                        icon: willLike ? "heart.fill" : "heart.slash"
                    )
                }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isLiked ? theme.accentColor : .secondary)
                    .frame(width: 28, height: 28)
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
                Task {
                    let resolved = await resolvePlayableTrack()
                    player.insertNextInQueue(resolved)
                }
            } label: {
                Label("Играть следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                onForwardTrack(effectiveTrack)
            } label: {
                Label("Переслать другу…", systemImage: "paperplane.fill")
            }
        }
        .task(id: chatTrack.id) {
            if fullTrack == nil {
                fullTrack = await resolvePlayableTrack()
            }
        }
    }

    private func resolvePlayableTrack() async -> SCTrack {
        if let fullTrack, (fullTrack.user?.id ?? 0) > 0 { return fullTrack }
        if let url = chatTrack.permalinkURL, !url.isEmpty,
           let resolved = await api.resolveChatTrack(urlString: url),
           (resolved.user?.id ?? 0) > 0 {
            fullTrack = resolved
            return resolved
        }
        if let byID = await api.fetchTrackByID(chatTrack.id) {
            fullTrack = byID
            return byID
        }
        return chatTrack.toSCTrack()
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

// MARK: - Быстрая отправка трека другу из меню «Отправить в чат»

struct ShareTrackToChatSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var chat = CloudXChatManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack

    @State private var commentText: String = ""
    @State private var searchQuery: String = ""
    @State private var searchResults: [SCUser] = []
    @State private var isSearching: Bool = false
    @State private var sentUserIDs: Set<Int> = []

    private var recentPeers: [SCUser] {
        var seen = Set<Int>()
        var list: [SCUser] = []
        if let me = api.currentUser, seen.insert(me.id).inserted {
            list.append(me)
        }
        for conv in chat.conversations {
            if seen.insert(conv.peerID).inserted {
                list.append(conv.toPeerUser())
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
            .onAppear {
                chat.start()
            }
        }
    }

    private func sendContactRow(_ user: SCUser) -> some View {
        let isSent = sentUserIDs.contains(user.id)
        let isSelf = (user.id == api.currentUser?.id)
        return HStack(spacing: 12) {
            if isSelf {
                ZStack {
                    Circle()
                        .fill(theme.accentColor.gradient)
                        .frame(width: 40, height: 40)
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
            } else {
                ArtistAvatarView(url: user.highResAvatarURL, name: user.displayName, size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isSelf ? "Избранное (Заметки)" : user.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(isSelf ? "Синхронизируется с ПК" : "@\(user.username)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                chat.sendMessage(to: user, text: commentText, replyTo: nil, track: track)
                sentUserIDs.insert(user.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                player.showToast("Отправлено: \(isSelf ? "Избранное" : user.displayName)", icon: "paperplane.fill")
            } label: {
                if isSent {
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
            .buttonStyle(.plain)
            .disabled(isSent)
        }
    }

    private func runSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchResults = (try? await api.searchArtists(query: trimmed, limit: 15)) ?? []
        isSearching = false
    }
}
