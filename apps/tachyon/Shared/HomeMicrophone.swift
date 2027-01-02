import SwiftUI

struct HomeMicrophone: View {
    @ObservedObject var dictation: Dictation
    @Binding var text: String
    var onStart: () -> Void = {}

    var body: some View {
        Button {
            onStart()
            dictation.toggle { words in
                if !text.isEmpty, text.last?.isWhitespace != true { text.append(" ") }
                text.append(words)
            }
        } label: {
            if dictation.phase == .transcribing {
                ProgressView().controlSize(ChatLayout.target < 44 ? .small : .regular).frame(width: ChatLayout.target, height: ChatLayout.target)
            } else {
                HomeIcon(symbol: dictation.phase == .recording ? "stop.circle.fill" : "mic", size: 21, surrounded: false)
                    .foregroundStyle(dictation.phase == .recording ? .red : HomeStyle.ink)
            }
        }
        .buttonStyle(.plain)
        .disabled(dictation.phase == .transcribing)
        .accessibilityLabel(dictation.phase == .recording ? "音声入力を終了" : "音声入力")
        .onDisappear { dictation.cancel() }
    }
}

struct HomeDictationStatus: View {
    @ObservedObject var dictation: Dictation

    var body: some View {
        if let error = dictation.error {
            ComposerNotice(text: error) { dictation.error = nil }
                .padding(.horizontal, 12).padding(.top, 8)
        }
        if dictation.phase != .idle {
            HStack(spacing: 8) {
                if dictation.phase == .recording { Image(systemName: "waveform").foregroundStyle(.red) }
                Text(dictation.partial.isEmpty
                     ? (dictation.phase == .recording ? "聞いています…" : "文字起こし中…") : dictation.partial)
                    .lineLimit(3).truncationMode(.head)
                Spacer(minLength: 0)
                HomeButton(title: "音声入力を取り消す", symbol: "xmark", surrounded: false) { dictation.cancel() }
            }
            .padding(.horizontal, 12).padding(.top, 8)
        }
    }
}
