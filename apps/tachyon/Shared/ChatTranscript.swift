import SwiftUI

/// The same conversation on all three devices. The side pane actions are
/// supplied by the Mac window only.
struct ChatTranscript: View {
    @ObservedObject var model: ChatModel
    let focusInput: () -> Void
    var canChoose: Bool = true
    var onOpenFile: ((Attachment) -> Void)?
    var onOpenSharedFile: ((SharedFile) -> Void)?
    var onOpenReply: ((ChatMessage) -> Void)?
    var onOpenArtifact: ((ArtifactReference) -> Void)?
    var onRepeat: ((ChatMessage) -> Void)?
    #if os(iOS)
    var dismissInput: (() -> Void)?
    #endif

    var body: some View {
        Group {
            if model.isLoadingHistory {
                ProgressView("チャットを読み込み中…")
            } else if let error = model.historyError, let session = model.sessionID {
                ScrollView {
                    ChatLoadFailure(title: "チャットを読み込めませんでした", detail: error) {
                        model.open(session)
                    }
                    .frame(maxWidth: 420)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment)
            } else if let first = model.messages.first {
                messages.id(first.id)
            } else {
                #if os(iOS)
                MobileWelcome(project: model.currentProject,
                              fileCount: model.attachments.filter { $0.projectFileID != nil }.count)
                    .contentShape(Rectangle())
                    .onTapGesture { dismissInput?() }
                #else
                ChatWelcome { starter in
                    model.draft = starter.inserting(into: model.draft)
                    focusInput()
                }
                .disabled(!canChoose)
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
        // Keep the scrolling text between the title and the composer.
        // Only the backdrop extends under those controls. On iOS the text
        // fades out under them instead.
        .clipped()
        .padding(.vertical, 1)
        #endif
        .background {
            #if os(iOS)
            HomeStyle.paper
            #else
            ChatBackdrop(welcoming: model.messages.isEmpty && !model.isLoadingHistory && model.historyError == nil)
            #endif
        }
    }

    private var messages: some View {
        TranscriptScrollView(sending: model.isRunning) {
            LazyVStack(alignment: .leading, spacing: 20) {
                #if os(iOS)
                if let date = model.sessions.first(where: { $0.id == model.sessionID })?.updatedAt {
                    Text(date, format: .dateTime.month().day().hour().minute())
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                #endif
                ForEach(model.messages) { message in
                    let last = message.id == model.messages.last?.id
                    MessageRow(
                        message: message,
                        isStreaming: last && model.isRunning,
                        onOption: last && !model.isRunning && canChoose ? { model.send($0) } : nil,
                        onRestore: canChoose && model.canRestoreRequest(from: message) ? {
                            model.restoreRequest(from: message.id)
                            focusInput()
                        } : nil,
                        onRetry: canChoose && !model.isRunning && message.delivery?.canRetry == true ? {
                            model.retrySend(message.id)
                        } : nil,
                        onOpenFile: onOpenFile,
                        onOpenSharedFile: onOpenSharedFile,
                        onOpenReply: onOpenReply.map { show in { show(message) } },
                        onOpenArtifact: onOpenArtifact,
                        groupLists: true,
                        onRepeat: last && !model.isRunning && canChoose ? onRepeat.map { ask in { ask(message) } } : nil)
                }
                if let status {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(status).zoomedFont(.callout).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
            #if os(iOS)
            .padding(.horizontal, 24)
            #else
            .padding(.horizontal, ChatLayout.inset + 4)
            #endif
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .environment(model.apps)
        .environment(\.newestMcpApp, model.messages.last { !$0.apps.isEmpty }?.apps.last?.id)
    }

    private var status: String? {
        if let activity = model.activity { return activity }
        guard model.isRunning, !model.sending, let last = model.messages.last,
              last.role == .user || last.text.isEmpty else { return nil }
        return "返答を準備中…"
    }
}

/// Use the same recovery action in the history and in a conversation.
struct ChatLoadFailure: View {
    let title: String
    let detail: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .fontWeight(.semibold)
                .foregroundStyle(Color.primary)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .foregroundStyle(Color.primary.opacity(0.7))
            Button("再読み込み", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(ChatLayout.blue)
                .foregroundStyle(.white)
                .controlSize(.large)
        }
        .multilineTextAlignment(.center)
    }
}

/// Only a reader's gesture can turn off following. An incoming line of text,
/// resizing a window or showing the keyboard also changes the distance to the
/// bottom, but none of those should stop a live reply from following.
struct TranscriptScrollView<Content: View>: View {
    let sending: Bool
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var userScrolling = false
    @State private var following = true
    @State private var awayFromBottom = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Metrics: Equatable {
        let bottom: CGFloat
        let away: Bool

        init(_ geometry: ScrollGeometry) {
            bottom = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
            away = bottom - geometry.contentOffset.y > 40
        }
    }

    var body: some View {
        ScrollView {
            content()
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .scrollEdgeEffectStyle(.soft, for: .all)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .onScrollPhaseChange { _, phase, context in
            if phase == .interacting || phase == .decelerating {
                userScrolling = true
            } else if phase == .idle, userScrolling {
                userScrolling = false
                following = !Metrics(context.geometry).away
            }
        }
        .onScrollGeometryChange(for: Metrics.self, of: Metrics.init) { old, new in
            awayFromBottom = new.away
            if !userScrolling && following && old.bottom != new.bottom {
                position.scrollTo(edge: .bottom)
            }
        }
        .onChange(of: sending) {
            if sending { goToLatest() }
        }
        .overlay(alignment: .bottom) {
            if awayFromBottom && (!following || userScrolling) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { goToLatest() }
                } label: {
                    Label("最新へ", systemImage: "arrow.down")
                        .font(.callout.weight(.medium))
                        .frame(minHeight: ChatLayout.target - 12)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .accessibilityLabel("最新のメッセージへ移動")
                .padding(.bottom, 8)
            }
        }
    }

    private func goToLatest() {
        userScrolling = false
        following = true
        position.scrollTo(edge: .bottom)
    }
}
