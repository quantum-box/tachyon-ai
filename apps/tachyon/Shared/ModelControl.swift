import SwiftUI

struct ModelControl: View {
    @ObservedObject var model: ChatModel
    let openSettings: () -> Void
    @State private var isOpen = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { isOpen.toggle() } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .padding(.horizontal, ChatLayout.choice)
                .frame(minHeight: ChatLayout.target)
                Image(systemName: "slider.horizontal.3")
                    .frame(width: ChatLayout.target, height: ChatLayout.target)
            }
            #if os(macOS)
            .foregroundStyle(.secondary)
            #else
            .font(.callout.weight(.medium))
            .background(.quaternary, in: Capsule())
            #endif
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("モデルと思考量")
        .accessibilityValue(title)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            ModelPanel(model: model) {
                isOpen = false
                openSettings()
            }
            .dynamicTypeSize(typeSize)
            .presentationCompactAdaptation(.popover)
        }
        .help("モデルと思考量（\(title)）")
    }

    private var title: String {
        guard model.effortApplies, model.effort != .standard else { return model.selectedModelName }
        return "\(model.selectedModelName) · \(model.effort.title)"
    }
}

private struct ModelPanel: View {
    @ObservedObject var model: ChatModel
    let openSettings: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .vertical) {
            controls
            ScrollView { controls }
        }
        .frame(width: 290)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("モデル").font(.headline)
            if model.models.isEmpty {
                Button("モデルを再読み込み") { Task { await model.refreshModels() } }
                    .buttonStyle(.borderless)
            } else if model.visibleModels.isEmpty {
                Text("設定で表示するモデルを選んでください。")
                    .foregroundStyle(.secondary)
            } else {
                modelMenu
                if model.effortApplies {
                    Divider()
                    Text("思考量").font(.headline)
                    if typeSize.isAccessibilitySize {
                        effortPicker.pickerStyle(.menu)
                            .frame(minHeight: ChatLayout.target)
                    } else {
                        effortPicker.pickerStyle(.segmented)
                    }
                } else {
                    Text("このモデルの思考量は変更できません。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Button(action: openSettings) {
                Label("表示するモデルを選ぶ", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, minHeight: ChatLayout.target, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
        .padding(16)
    }

    private var modelMenu: some View {
        Menu {
            Picker("モデル", selection: $model.selectedModel) {
                ForEach(model.providers, id: \.self) { provider in
                    let offered = model.visibleModels.filter { $0.provider == provider }
                    if !offered.isEmpty {
                        Section(provider) {
                            ForEach(offered) { info in
                                Text(info.name).tag(Optional(info.id))
                            }
                        }
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(model.selectedModelName)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: ChatLayout.target)
            .background(.quaternary, in: .rect(cornerRadius: 10))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }

    private var effortPicker: some View {
        Picker("思考量", selection: $model.effort) {
            ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                Text(effort.title).tag(effort)
            }
        }
        .labelsHidden()
        .accessibilityLabel("思考量")
    }
}
