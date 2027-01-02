import SwiftUI

/// The models of an agent come under its own name.
private func providerName(_ provider: String) -> String { WorkAgent(provider)?.name ?? PiRemoteText.line(provider) }

/// The models to choose from: a strip of providers that jumps to each, and a long press that pins or hides.
struct PiRemoteModelList: View {
    let models: [PiRemoteModel]
    let current: PiRemoteModel?
    let shelf: PiRemoteModelShelf
    var search = ""
    /// Says why a model is not here.
    var note: String?
    let select: (PiRemoteModel) -> Void

    /// One flat list, because a lazy stack only scrolls to what it knows by the data.
    private enum Row: Identifiable {
        case title(PiRemoteModelChoices.Group)
        case model(PiRemoteModel, last: Bool)

        var id: String {
            switch self {
            case .title(let group): group.id
            case .model(let model, _): "model\n" + PiRemoteModelChoices.key(model)
            }
        }
    }

    var body: some View {
        let found = PiRemoteModelChoices.found(models, search)
        let groups = shelf.choices.groups(found, current: current)
        let rows = groups.flatMap { group in
            [Row.title(group)] + group.models.enumerated().map { .model($1, last: $0 == group.models.count - 1) }
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .title(let group): title(group)
                        case .model(let model, let last): choice(model, last: last)
                        }
                    }
                    footer(found, empty: groups.isEmpty)
                }
                .homeColumn(inset: 20).padding(.bottom, 24)
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                if groups.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(groups) { group in
                                chip(group) { withAnimation { proxy.scrollTo(group.id, anchor: .top) } }
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    private func name(_ group: PiRemoteModelChoices.Group) -> String { group.provider.map(providerName) ?? "ピン留め" }

    private func chip(_ group: PiRemoteModelChoices.Group, jump: @escaping () -> Void) -> some View {
        Button(action: jump) {
            HStack(spacing: 6) {
                if group.provider.map(shelf.choices.pinned) ?? true { Image(systemName: "pin.fill").font(.caption2) }
                Text(name(group)).lineLimit(1)
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(HomeStyle.ink)
            .padding(.horizontal, 14).frame(minHeight: 36)
            .background(HomeStyle.chip, in: .capsule)
            #if os(iOS)
            .contentShape(.contextMenuPreview, Capsule())
            #endif
            .frame(minHeight: ChatLayout.target).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("このプロバイダのモデルへ移動します")
        .contextMenu { if let provider = group.provider { menu(provider) } }
    }

    private func title(_ group: PiRemoteModelChoices.Group) -> some View {
        Text(name(group)).font(.subheadline.bold()).foregroundStyle(HomeStyle.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 6).contentShape(Rectangle())
            .accessibilityAddTraits(.isHeader)
            .contextMenu { if let provider = group.provider { menu(provider) } }
    }

    private func choice(_ model: PiRemoteModel, last: Bool) -> some View {
        let chosen = model.same(as: current)
        return VStack(spacing: 0) {
            Button { select(model) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(PiRemoteText.line(model.name ?? model.id)).foregroundStyle(HomeStyle.ink)
                        // Its own title does not say which provider it is.
                        if shelf.choices.pinned(model) {
                            Text(providerName(model.provider)).font(.caption).foregroundStyle(HomeStyle.muted)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            // The row itself has no background, so what lifts is a card with its name.
            .contextMenu { menu(model) } preview: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(PiRemoteText.line(model.name ?? model.id)).foregroundStyle(HomeStyle.ink)
                    Text(providerName(model.provider)).font(.caption).foregroundStyle(HomeStyle.muted)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(minWidth: 240, alignment: .leading)
            }
            if !last { Divider() }
        }
    }

    @ViewBuilder private func menu(_ provider: String) -> some View {
        let pinned = shelf.choices.pinned(provider)
        Button(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") {
            withAnimation { shelf.choices.pin(provider, !pinned) }
        }
        // Without the provider, its model in use is all that is left here.
        let shown = shelf.choices.shows(provider)
        Button(shown ? "すべて非表示" : "すべて表示", systemImage: shown ? "eye.slash" : "eye") {
            withAnimation { shelf.choices.show(provider, !shown) }
        }
    }

    @ViewBuilder private func menu(_ model: PiRemoteModel) -> some View {
        let pinned = shelf.choices.pinned(model)
        Button(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") {
            withAnimation { shelf.choices.pin(model, !pinned) }
        }
        let shown = shelf.choices.shows(model)
        Button(shown ? "非表示" : "表示", systemImage: shown ? "eye.slash" : "eye") {
            withAnimation { shelf.choices.show(model, !shown) }
        }
    }

    @ViewBuilder private func footer(_ found: [PiRemoteModel], empty: Bool) -> some View {
        let hidden = shelf.choices.hiddenCount(found)
        VStack(alignment: .leading, spacing: 4) {
            if empty { Text(found.isEmpty && !models.isEmpty ? "一致するモデルがありません。" : "表示するモデルがありません。").padding(.top, 24) }
            if let note { Text(note).font(.footnote).foregroundStyle(HomeStyle.muted) }
            Text(hidden > 0 ? "\(hidden)件のモデルを非表示にしています。" : ThisDevice.hold + "すると、ピン留めや非表示にできます。")
                .font(.footnote).foregroundStyle(HomeStyle.muted)
            NavigationLink { PiRemoteModelsPane(shelf: shelf) } label: {
                Text("表示するモデルを選ぶ").font(.subheadline.weight(.medium)).frame(minHeight: ChatLayout.target).contentShape(Rectangle())
            }
            .rowButton()
        }
        .padding(.top, 20)
    }
}

/// Which models the list offers. It knows those that a computer offered before.
struct PiRemoteModelsPane: View {
    let shelf: PiRemoteModelShelf

    var body: some View {
        Form { PiRemoteModelSections(shelf: shelf) }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("表示するモデル").inlineTitle()
    }
}

struct PiRemoteModelSections: View {
    let shelf: PiRemoteModelShelf

    var body: some View {
        let providers = Dictionary(grouping: shelf.choices.seen, by: \.provider).sorted { $0.key < $1.key }
        Group {
            if providers.isEmpty {
                Text("コンピュータにつないで新しいセッションを開くと、ここでモデルを選べます。").foregroundStyle(.secondary)
            }
            ForEach(providers, id: \.key) { provider, models in
                Section {
                    Toggle(isOn: Binding(get: { shelf.choices.shows(provider) }, set: { shelf.choices.show(provider, $0) })) {
                        Text(providerName(provider)).bold()
                    }
                    DisclosureGroup("\(models.count)件中\(models.count - shelf.choices.hiddenCount(models))件を表示") {
                        ForEach(models, id: \.self) { model in
                            Toggle(PiRemoteText.line(model.name ?? model.id), isOn: Binding(
                                get: { shelf.choices.shows(model) }, set: { shelf.choices.show(model, $0) }))
                        }
                    }
                }
            }
            if !providers.isEmpty {
                Section {} footer: {
                    Text("プロバイダをオフにすると、あとから増えたモデルも表示しません。使用中のモデルは、オフでも一覧に残ります。この設定は、この \(ThisDevice.word) だけに保存します。")
                }
            }
        }
    }
}
