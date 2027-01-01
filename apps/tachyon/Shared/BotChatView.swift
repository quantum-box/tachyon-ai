import SwiftUI

struct BotChatView: View {
    @Bindable var chat: BotChat
    let library: BotLibrary
    #if os(iOS)
    var dictation: Dictation?
    @Environment(BotIcons.self) private var icons
    #endif
    @Environment(\.appearsActive) private var active
    @FocusState private var focused: Bool
    @State private var showingSchedule = false
    @State private var showingMemories = false
    @State private var showingFriends = false
    @State private var showingMac = false
    @State private var atBottom = true
    #if os(iOS)
    @State private var following = true
    @State private var userScrolling = false
    #endif

    private var visible: Bool {
        active && !showingSchedule && !showingMemories && !showingFriends && !showingMac && library.sheet == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            transcript.safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HomeHeader(title: chat.bot.name, subtitle: chat.bot.visibility == "tenant" ? "共有Bot" : "マイBot",
                               openSubtitle: { library.sheet = .edit(chat.bot) }) {
                        HomeButton(title: "Bot一覧に戻る", symbol: "chevron.left") { library.close() }
                    } trailing: {
                        HomeButton(title: "Botの設定", symbol: "slider.horizontal.3") { library.sheet = .edit(chat.bot) }
                    }
                    BotDevelopmentView(developments: chat.developments)
                }
                .homeTitleBackdrop()
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                MobileBotComposer(chat: chat, dictation: dictation, focused: $focused,
                                  schedule: { showingSchedule = true }, memories: { showingMemories = true },
                                  friends: { showingFriends = true }, mac: { showingMac = true })
            }
            #else
            header
            BotDevelopmentView(developments: chat.developments)
            transcript.safeAreaInset(edge: .bottom, spacing: 0) { composer }
            #endif
        }
        .environment(chat.apps)
        .environment(\.newestMcpApp, chat.log.lines.last { !$0.message.apps.isEmpty }?.message.apps.last?.id)
        .navigationTitle(chat.bot.name)
        #if os(iOS)
        .fullScreenCover(isPresented: $showingSchedule) { MobileBotSchedule(chat: chat) { showingSchedule = false } }
        .fullScreenCover(isPresented: $showingMemories) { MobileBotMemories(chat: chat) { showingMemories = false } }
        #else
        .sheet(isPresented: $showingSchedule) { BotActivityView(chat: chat) }
        .sheet(isPresented: $showingMemories) { BotMemoriesView(chat: chat) }
        #endif
        .sheet(isPresented: $showingFriends) {
            if chat.bot.canHaveFriends { BotFriendsView(inbox: chat.friends, name: chat.bot.name) }
        }
        .sheet(isPresented: $showingMac) {
            if chat.bot.isPrivateOwner { BotMacRequestsView(library: library, bot: chat.bot) }
        }
        .onChange(of: chat.bot.isPrivateOwner) {
            if !chat.bot.isPrivateOwner { showingFriends = false; showingMac = false }
        }
        .task(id: active && chat.bot.canHaveFriends && !showingFriends) {
            guard active, chat.bot.canHaveFriends, !showingFriends else { return }
            while !Task.isCancelled && !chat.friends.unavailable {
                await chat.friends.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .task(id: active) {
            guard active || !chat.loaded else { return }
            repeat {
                await chat.refresh()
                guard active else { return }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            } while !Task.isCancelled
        }
        .task(id: active && chat.answering && !chat.sending) {
            while active && chat.answering && !chat.sending && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await chat.refresh()
            }
        }
        // An answer or a notice may have changed the development. Look more often while some runs.
        .task(id: DevelopmentWatch(active: active, busy: chat.answering || chat.sending, notice: chat.lastUnread)) {
            guard active, !chat.answering, !chat.sending else { return }
            while !Task.isCancelled && !chat.developments.unavailable {
                await chat.developments.refresh()
                do { try await Task.sleep(for: .seconds(chat.developments.active > 0 ? 15 : 60)) } catch { return }
            }
        }
        .onChange(of: library.unread.contains(chat.bot.id)) {
            // The first read already brings the notice. Another one would discard its answer.
            if active && chat.loaded && library.unread.contains(chat.bot.id) { Task { await chat.refresh() } }
        }
        .task(id: visible && atBottom ? chat.lastUnread : nil) {
            if visible, atBottom, let notice = chat.lastUnread {
                await chat.markRead(through: notice)
            }
        }
    }

    private struct DevelopmentWatch: Equatable {
        let active: Bool
        let busy: Bool
        let notice: String?
    }

    private var hasProposal: Bool {
        #if os(macOS) && SWIFT_PACKAGE
        library.macHost?.hasProposal(bot: chat.bot.id) == true
        #else
        false
        #endif
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { showingSchedule = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: chat.triggers?.paused == true ? "pause.circle" : "calendar.badge.clock")
                        .foregroundStyle(.tint)
                    ViewThatFits(in: .horizontal) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chat.triggers?.summary ?? "予定と自動実行")
                                .zoomedFont(.callout, weight: .medium)
                            if let check = chat.triggers?.lastCheckedAt {
                                Text("前回の確認 \(BotClock.display(check))")
                                    .zoomedFont(.caption).foregroundStyle(.secondary)
                            } else if chat.triggerError != nil {
                                Text("設定を読み直す").zoomedFont(.caption).foregroundStyle(.secondary)
                            }
                        }.fixedSize()
                        Text(chat.triggers?.paused == true ? "停止中" : "予定")
                            .zoomedFont(.callout, weight: .medium).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("予定と自動実行")
            .accessibilityValue(chat.triggers?.summary ?? "")
            .help("予定、Gmail、外部接続と Marketplace、一時停止を管理")
            Spacer(minLength: 0)
            if !chat.loaded && !chat.log.lines.isEmpty {
                ProgressView().controlSize(.small).accessibilityLabel("最新の会話を確認中")
            }
            if chat.bot.isPrivateOwner {
                Button { showingMac = true } label: {
                    Label("Mac に実装を依頼", systemImage: "laptopcomputer")
                        .foregroundStyle(hasProposal ? Color.accentColor : .primary)
                }
                .help(hasProposal ? "Mac で差分を確認できます" : "Mac に実装を依頼")
                .accessibilityValue(hasProposal ? "変更案あり" : "")
            }
            if chat.bot.canHaveFriends {
                Button { showingFriends = true } label: {
                    Label("Bot の友達", systemImage: chat.friends.waiting > 0 ? "person.2.badge.plus" : "person.2")
                        .foregroundStyle(chat.friends.waiting > 0 ? Color.accentColor : .primary)
                }
                .accessibilityValue("未対応 \(chat.friends.waiting)件")
                .help(chat.friends.waiting > 0 ? "Bot の友達・未対応 \(chat.friends.waiting)件" : "Bot の友達")
            }
            Button { showingMemories = true } label: {
                Label("覚えていること", systemImage: "book.closed")
            }
            .help("覚えていること")
            Button { library.sheet = .edit(chat.bot) } label: {
                Label("Bot の設定", systemImage: "slider.horizontal.3")
            }
            .help("Bot の設定")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // A fast scroll can remove the last lazy row before it reports becoming
    // invisible. Use the viewport for both read receipts and the return button.
    static func isAtBottom(_ geometry: ScrollGeometry) -> Bool {
        // On Mac, containerSize already excludes the composer. visibleRect
        // also includes the area behind it, so subtract its inset exactly once.
        let visibleEnd = geometry.visibleRect.maxY - geometry.contentInsets.bottom
        return geometry.contentSize.height - visibleEnd <= 32 // bottom padding, spacer and marker
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !chat.loaded {
                        if !chat.needsRefresh && chat.log.lines.isEmpty {
                            ProgressView("会話を読み込み中…").frame(maxWidth: .infinity).padding(.top, 50)
                        }
                    } else if chat.log.lines.isEmpty && chat.failedSends.isEmpty {
                        #if os(iOS)
                        MobileBotWelcome(bot: chat.bot, created: icons.created == chat.bot.id) { text in
                            chat.draft = text
                            focused = true
                        }
                        #else
                        welcome
                        #endif
                    }
                    if chat.before != nil {
                        Button(chat.loadingEarlier ? "読み込み中…" : "以前の会話を読む") {
                            let anchor = chat.earlier.first?.id ?? chat.log.lines.first?.id
                            #if os(iOS)
                            following = false
                            #endif
                            Task {
                                await chat.readEarlier()
                                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                            }
                        }
                        .buttonStyle(.glass)
                        .disabled(chat.loadingEarlier)
                        .frame(maxWidth: .infinity)
                    }
                    rows(chat.earlier, history: true)
                    rows(chat.log.lines, history: false)
                        .disabled(!chat.loaded)
                    if chat.loaded {
                        ForEach(chat.failedSends) { item in
                            MessageRow(message: item.user, isStreaming: false, onOption: nil,
                                       onRestore: chat.canWrite && chat.draft.isEmpty ? {
                                           chat.restoreSend(item.id)
                                           focused = true
                                       } : nil,
                                       onRetry: chat.canWrite ? { chat.retrySend(item.id) } : nil)
                        }
                    }
                    if !chat.submitting && (chat.sending || chat.answering) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(chat.sending ? "返答中です。画面を閉じても続きます。" : "最新の会話を確認中…")
                                .zoomedFont(.callout)
                        }
                        .foregroundStyle(.secondary)
                    }
                    #if os(iOS)
                    if let triggers = chat.triggers, !triggers.paused,
                       triggers.schedule != nil || !triggers.followUps.isEmpty {
                        Button { showingSchedule = true } label: {
                            let next = triggers.nextTask
                            HomeRow(symbol: "bell", title: next?.title ?? "予定と自動実行",
                                    detail: next.map { BotClock.display($0.time) })
                                .padding(.horizontal, 12).padding(.vertical, 4)
                                .background(HomeStyle.panel, in: .rect(cornerRadius: 18))
                        }.buttonStyle(.plain)
                    }
                    #endif
                    Color.clear.frame(height: 2).id("bot-bottom")
                }
                .frame(maxWidth: 780)
                #if os(iOS)
                .padding(.horizontal, 24).padding(.vertical, 16)
                #else
                .padding(16)
                #endif
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            #if os(iOS)
            // The schedule card arrives after the messages. Stay at the end when it does.
            // Only the reader's own scrolling leaves the end: a card that arrives while
            // the first layout settles also changes the distance to it.
            .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting || phase == .decelerating {
                    userScrolling = true
                } else if phase == .idle, userScrolling {
                    userScrolling = false
                    following = Self.isAtBottom(context.geometry)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height + $0.contentInsets.bottom - $0.containerSize.height } action: { _, _ in
                if following && !userScrolling { proxy.scrollTo("bot-bottom", anchor: .bottom) }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            #endif
            .onScrollGeometryChange(for: Bool.self, of: Self.isAtBottom) { _, shown in atBottom = shown }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.sending) {
                if chat.sending { goToEnd(proxy) }
            }
            .onChange(of: chat.log.lines.last?.message.text) { previous, _ in
                // Revalidating an unchanged preview must not move someone
                // who has already started scrolling through the conversation.
                if previous == nil || atBottom || chat.sending || chat.answering {
                    proxy.scrollTo("bot-bottom", anchor: .bottom)
                }
            }
            .overlay(alignment: .bottom) {
                if showsJump && chat.loaded {
                    Button {
                        withAnimation { goToEnd(proxy) }
                    } label: {
                        Label(chat.lastUnread == nil ? "最新へ" : "新しいお知らせ", systemImage: "arrow.down")
                    }
                    .buttonStyle(.glass)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private var showsJump: Bool {
        #if os(iOS)
        !atBottom && (!following || userScrolling)
        #else
        !atBottom
        #endif
    }

    private func goToEnd(_ proxy: ScrollViewProxy) {
        #if os(iOS)
        following = true
        userScrolling = false
        #endif
        proxy.scrollTo("bot-bottom", anchor: .bottom)
    }

    private func rows(_ lines: [BotLine], history: Bool) -> some View {
        ForEach(lines.enumerated(), id: \.element.id) { index, line in
            let latest = !history && index == lines.count - 1
            let previous = index > 0 ? lines[index - 1] : (history ? nil : chat.earlier.last)
            let row = MessageRow(message: line.message, isStreaming: latest && chat.sending,
                                 onOption: latest && chat.canWrite ? { chat.send($0) } : nil,
                                 groupLists: true)
            if line.message.role == .user {
                row
            } else if !line.message.text.isEmpty || line.message.failure != nil || !line.message.options.isEmpty
                || !line.message.apps.isEmpty {
                let grouped = line.continuesReply(after: previous)
                VStack(alignment: .leading, spacing: 5) {
                    #if os(iOS)
                    if !grouped {
                        Button { library.sheet = .edit(chat.bot) } label: {
                            HStack(spacing: 12) {
                                BotAvatar(icon: icons.value(chat.bot), size: 32)
                                Text(chat.bot.name).font(.subheadline.bold())
                                if line.notice != nil { Image(systemName: "bell.fill").foregroundStyle(.blue) }
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain).accessibilityHint("Botの設定を開く")
                    }
                    VStack(alignment: .leading, spacing: 8) { row.assistantContent }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contextMenu {
                            Button("コピー", systemImage: "doc.on.doc") { CopyTextButton.copy(line.message.text) }
                        }
                    #else
                    BotReplyBubble(row: row, notice: line.notice != nil, grouped: grouped)
                    #endif
                    if let notice = line.notice, notice.rateable {
                        HStack(spacing: 12) {
                            rating(notice, value: "good", icon: "hand.thumbsup", label: "役に立った")
                            rating(notice, value: "bad", icon: "hand.thumbsdown", label: "知らせなくてよかった")
                        }
                        .disabled(!chat.loaded || chat.rating != nil)
                        .padding(.leading, 42)
                    }
                }
                .padding(.top, grouped ? -7 : 0)
            }
        }
    }

    private func rating(_ notice: BotNotice, value: String, icon: String, label: String) -> some View {
        let chosen = chat.displayedRating(notice) == value
        return Button {
            Task { await chat.rate(notice, value) }
        } label: {
            Image(systemName: icon + (chosen ? ".fill" : ""))
                .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                .frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .help(label)
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 76, height: 76)
                .glassEffect(.regular, in: .circle)
            Text(chat.bot.name).zoomedFont(.title2, weight: .semibold)
            Text(chat.bot.description.isEmpty ? "この会話はあなただけが読めます。" : chat.bot.description)
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            ForEach(["今日やることを一緒に整理して", "返事は要点を3つまでにして。覚えておいて",
                     "10分後に一度だけ、休憩しようと教えて"], id: \.self) { prompt in
                Button(prompt) {
                    chat.draft = prompt
                    focused = true
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        }
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = chat.error {
                HStack {
                    Text(error).zoomedFont(.callout).foregroundStyle(.red)
                    Spacer(minLength: 4)
                    Button(chat.needsRefresh ? "読み直す" : "閉じる") {
                        if chat.needsRefresh { Task { await chat.refresh() } }
                        else { chat.error = nil }
                    }
                    .buttonStyle(.borderless)
                }
            }
            if chat.tooLong {
                Text("メッセージは64 KiB 以内にしてください。").foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("\(chat.bot.name) にメッセージ", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .zoomedFont(.body)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { chat.send() }
                    .padding(.leading, 6)
                    .padding(.vertical, 8)
                Button { chat.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(Circle().fill(chat.canSend ? Color.accentColor : Color.secondary.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .disabled(!chat.canSend)
                .accessibilityLabel("送信")
                .help("送信")
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(11)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
        .frame(maxWidth: 800)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct BotReplyBubble: View {
    let row: MessageRow
    let notice: Bool
    let grouped: Bool
    @Environment(\.colorScheme) private var scheme
    #if os(macOS)
    @State private var hovering = false
    @FocusState private var copyFocused: Bool
    #endif

    var body: some View {
        let bubble = UnevenRoundedRectangle(
            topLeadingRadius: grouped ? 18 : 6, bottomLeadingRadius: 18,
            bottomTrailingRadius: 18, topTrailingRadius: 18, style: .continuous
        )
        let text = row.message.text
        HStack(alignment: .top, spacing: 9) {
            ChatMark(size: 24)
                .opacity(grouped ? 0 : 1)
                .padding(.top, 7)
            VStack(alignment: .leading, spacing: 8) {
                if notice {
                    Label("お知らせ", systemImage: "bell.fill")
                        .zoomedFont(.caption, weight: .semibold)
                        .foregroundStyle(scheme == .dark ? Color.cyan : ChatLayout.blue)
                }
                row.assistantContent
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 11)
            .background(notice ? ChatLayout.blue.opacity(scheme == .dark ? 0.23 : 0.07) : .clear, in: bubble)
            .background(.white.opacity(scheme == .dark ? 0.09 : 0.94), in: bubble)
            .overlay {
                bubble.strokeBorder(notice ? Color.accentColor.opacity(0.40) : Color.primary.opacity(0.10))
                    .allowsHitTesting(false)
            }
            .contextMenu {
                if !text.isEmpty {
                    Button { CopyTextButton.copy(text) } label: {
                        Label("返答をコピー", systemImage: "doc.on.doc")
                    }
                }
            }
            #if os(macOS)
            if !row.isStreaming && !text.isEmpty {
                CopyTextButton(text: text)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .focused($copyFocused)
                    .opacity(hovering || copyFocused ? 1 : 0)
                    .padding(.top, 3)
            }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tachyon AI")
        .frame(maxWidth: 675, alignment: .leading)
        #if os(macOS)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        #else
        .padding(.trailing, 12)
        #endif
    }
}
