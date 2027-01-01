import SwiftUI

struct MessageRow: View {
    let message: ChatMessage
    let isStreaming: Bool
    /// Only the last question in a finished turn can be answered.
    let onOption: ((String) -> Void)?
    var onRestore: (() -> Void)?
    var onRetry: (() -> Void)?
    var onOpenFile: ((Attachment) -> Void)?
    var onOpenSharedFile: ((SharedFile) -> Void)?
    var onOpenReply: (() -> Void)?
    var onOpenArtifact: ((ArtifactReference) -> Void)?
    var groupLists = false
    var onWorkspace: (() -> Void)?
    var onRepeat: (() -> Void)?

    var body: some View {
        switch message.role {
        case .user:
            userMessage
        case .assistant:
            if !message.text.isEmpty || message.failure != nil || message.stopped || !message.options.isEmpty
                || !message.artifacts.isEmpty {
                reply
            }
        }
    }

    private var userMessage: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 28)
            VStack(alignment: .trailing, spacing: 6) {
                // Use position, not name: two attachments can have the same filename.
                ForEach(message.attachments.indices, id: \.self) { index in
                    attachment(at: index)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        #if os(iOS)
                        .lineSpacing(5)
                        .padding(.horizontal, 17)
                        .padding(.vertical, 13)
                        .background(HomeStyle.fill, in: .rect(cornerRadius: 23))
                        #else
                        .lineSpacing(3)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 11)
                        .background(ChatLayout.blue, in: .rect(cornerRadius: 18))
                        #endif
                        .contextMenu {
                            Button {
                                CopyTextButton.copy(message.text)
                            } label: {
                                Label("コピー", systemImage: "doc.on.doc")
                            }
                        }
                }
                if let delivery = message.delivery {
                    deliveryStatus(delivery)
                }
            }
            .frame(maxWidth: 560, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func deliveryStatus(_ delivery: MessageDelivery) -> some View {
        switch delivery {
        case .sending:
            Label("送信中…", systemImage: "clock")
                .zoomedFont(.caption)
                .foregroundStyle(.secondary)
        case .failed(let detail), .unconfirmed(let detail):
            VStack(alignment: .trailing, spacing: 5) {
                Label {
                    Text(delivery.canRetry ? "未送信" : "送信結果を確認できません")
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                .zoomedFont(.callout, weight: .medium)
                Text(detail)
                    .zoomedFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                if onRestore != nil || (delivery.canRetry && onRetry != nil) {
                    HStack(spacing: 8) {
                        if let onRestore {
                            Button("入力欄に戻す", action: onRestore)
                                .accessibilityHint("送信せずに編集します。")
                        }
                        if let onRetry, delivery.canRetry {
                            Button(action: onRetry) {
                                Label("再送", systemImage: "arrow.clockwise")
                            }
                            .accessibilityHint("このメッセージをもう一度送ります。")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
    }

    @ViewBuilder
    private func attachment(at index: Int) -> some View {
        let file = message.files.indices.contains(index) ? message.files[index] : nil
        let shared = message.sharedFiles.indices.contains(index) ? message.sharedFiles[index] : nil
        let isImage = file?.isImage ?? shared?.isImage ?? false
        let label = Label(message.attachments[index], systemImage: isImage ? "photo" : "paperclip")
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.quaternary, in: .capsule)
        if let file, let onOpenFile {
            Button { onOpenFile(file) } label: { label }
                .buttonStyle(.plain)
                .help("右に表示")
        } else if let shared, let onOpenSharedFile {
            Button { onOpenSharedFile(shared) } label: { label }
                .buttonStyle(.plain)
                .help("右に表示")
        } else {
            label
        }
    }

    /// Opens the page beside the chat; where there is no side pane, it only names it.
    @ViewBuilder
    private func artifact(_ reference: ArtifactReference) -> some View {
        let label = Label("\(reference.title) 版\(reference.version)", systemImage: "wand.and.sparkles")
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.quaternary, in: .capsule)
        if let onOpenArtifact {
            Button { onOpenArtifact(reference) } label: { label }
                .buttonStyle(.plain)
                .help("右に表示")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                label
                Text("Mac 版で開けます").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(iOS)
            HomeAssistant(model: message.modelName).padding(.bottom, 8)
            #else
            HStack(spacing: 7) {
                ChatMark(size: 22)
                Text("Tachyon AI")
                    .zoomedFont(.callout, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
            }

            #endif
            assistantContent

            #if os(iOS)
            if !isStreaming, let onWorkspace, !message.text.isEmpty, !message.stopped, message.failure == nil {
                Button(action: onWorkspace) {
                    HStack(spacing: 12) {
                        Image(systemName: "terminal")
                        Text("Workspaceで作業を依頼").font(.callout.weight(.semibold))
                        Image(systemName: "arrow.right").font(.body.weight(.semibold))
                    }
                    .padding(.horizontal, 17).frame(minHeight: 48)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 12)
                .accessibilityIdentifier("chat.workspace")
            }
            #endif

            if !isStreaming && !message.text.isEmpty {
                HStack(spacing: 18) {
                    CopyTextButton(text: message.text)
                        #if os(iOS)
                        .labelStyle(.iconOnly).frame(width: 30)
                        #endif
                    #if os(iOS)
                    ShareLink(item: message.text) { Image(systemName: "square.and.arrow.up").frame(width: 32, height: 44) }
                        .accessibilityLabel("回答を共有")
                    if let onRepeat {
                        Button(action: onRepeat) { Image(systemName: "arrow.clockwise").frame(width: 32, height: 44) }
                            .accessibilityLabel("もう一度質問する")
                    }
                    #endif
                    if let onOpenReply {
                        Button(action: onOpenReply) {
                            Label("右で開く", systemImage: "sidebar.right")
                                .frame(minHeight: ChatLayout.target)
                                .contentShape(Rectangle())
                        }
                        .help("この返答を右のペインに全文表示")
                    }
                }
                .zoomedFont(.callout, weight: .medium)
                .foregroundStyle(.primary.opacity(0.68))
                .buttonStyle(.plain)
                .padding(.vertical, -6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Both transcripts use the same Markdown, recovery and option controls.
    @ViewBuilder var assistantContent: some View {
        if !message.text.isEmpty {
            MarkdownView(message.text, inertLinks: message.inertLinks, groupLists: groupLists)
                .equatable()
                .lineSpacing(4)
        }

        ForEach(message.artifacts, id: \.artifactID) { reference in
            artifact(reference)
        }

        if let failure = message.failure {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(failure).textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if let onRestore {
                    Button(action: onRestore) {
                        Label("入力欄に戻す", systemImage: "arrow.uturn.backward")
                            .frame(minHeight: ChatLayout.target - 12)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("前のメッセージを編集できます。自動では送信しません。")
                }
            }
            .padding(12)
            .background(.orange.opacity(0.10), in: .rect(cornerRadius: 12))
        }

        if message.stopped {
            Label("生成を停止しました", systemImage: "stop.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        if let onOption, message.failure == nil, !message.options.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(message.options.indices, id: \.self) { index in
                    Button {
                        onOption(message.options[index])
                    } label: {
                        Text(message.options[index])
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: ChatLayout.target - 14)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 16))
                }
            }
        }
    }
}
