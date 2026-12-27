import SwiftUI

/// 工具栏弹出面板：目录与书内搜索（桌面端已精简移除高亮面板）。
struct InspectorView: View {
    @Bindable var model: ReaderModel
    let mode: InspectorMode

    var body: some View {
        VStack(spacing: 0) {
            switch mode {
            case .toc: TocPanel(model: model)
            case .search: SearchPanel(model: model)
            }
        }
        .padding(.top, 10)
        .frame(width: 340, height: 480, alignment: .top)
    }
}

/// 空状态温和提示。
private struct PanelMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 44)
        Spacer(minLength: 0)
    }
}

// MARK: - 目录

private struct TocPanel: View {
    @Bindable var model: ReaderModel
    @State private var isHovering = false
    @State private var tocFilter = ""

    private var filteredToc: [FlatTocItem] {
        let q = tocFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.toc }
        return model.toc.filter { $0.title.localizedStandardContains(q) }
    }

    var body: some View {
        if !model.hasBook {
            PanelMessage(text: "打开一本书后即可查看目录。")
        } else if model.toc.isEmpty {
            PanelMessage(text: "本书暂无章节目录。")
        } else {
            VStack(spacing: 8) {
                if model.toc.count > 10 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("筛选章节…", text: $tocFilter)
                            .textFieldStyle(.plain)
                            .font(.callout)
                        if !tocFilter.isEmpty {
                            Button {
                                tocFilter = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                    .padding(.horizontal, 12)
                }

                if filteredToc.isEmpty {
                    PanelMessage(text: "没有匹配的章节。")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(filteredToc) { item in
                                    TocRow(item: item, isActive: item.id == model.activeTocIndex) {
                                        model.goToToc(item)
                                        model.openPanel = nil
                                    }
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 16)
                        }
                        .scrollIndicators(.automatic)
                        .onHover { isHovering = $0 }
                        .onChange(of: model.activeTocIndex, initial: true) { _, active in
                            guard tocFilter.isEmpty, let active, !isHovering else { return }
                            proxy.scrollTo(active, anchor: .center)
                        }
                    }
                }
            }
        }
    }
}

private struct TocRow: View {
    let item: FlatTocItem
    let isActive: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isActive {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                }
                Text(item.title)
                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive || item.level == 1 ? .primary : .secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(item.level - 1) * 14 + (isActive ? 4 : 10))
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isActive ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                          : hovered ? Color.primary.opacity(0.06) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - 书内搜索（强化结果统计与鼠标一键上一处 / 下一处跳转）

private struct SearchPanel: View {
    @Bindable var model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在当前书中搜索…", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if !model.searchResults.isEmpty {
                            model.openNextSearchResult()
                        }
                    }
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if let status = model.searchStatus {
                PanelMessage(text: status)
            } else {
                // 结果计数 + 纯鼠标可点的「上一处 / 下一处」跳转栏
                HStack(spacing: 8) {
                    Text(resultSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    HStack(spacing: 4) {
                        Button {
                            model.openPreviousSearchResult()
                        } label: {
                            Label("上一处", systemImage: "chevron.up")
                                .labelStyle(.iconOnly)
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("上一处匹配")

                        Button {
                            model.openNextSearchResult()
                        } label: {
                            Label("下一处", systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("下一处匹配")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 6)

                Divider()

                let terms = SearchIndex.terms(for: model.searchQuery)
                ScrollViewReader { proxy in
                    List(Array(model.searchResults.enumerated()), id: \.element.id) { index, result in
                        let isCurrent = model.activeSearchIndex == index
                        Button { model.openSearchResult(result) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                if !result.title.isEmpty {
                                    Text(result.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                                        .lineLimit(1)
                                }
                                Text(Self.highlighted(result.snippet, terms: terms))
                                    .font(.system(size: 13))
                                    .lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.12) : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .onChange(of: model.activeSearchIndex) { _, active in
                        if let active {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                proxy.scrollTo(active, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: model.searchFocusRequest) { focused = true }
    }

    private var resultSummary: String {
        let total = model.searchResults.count
        if let active = model.activeSearchIndex {
            return "第 \(active + 1) / \(total) 处"
        }
        return "共找到 \(total) 处"
    }

    static func highlighted(_ snippet: String, terms: [String]) -> AttributedString {
        var attributed = AttributedString(snippet)
        let lower = snippet.lowercased()
        for term in terms where !term.isEmpty {
            var from = lower.startIndex
            while let range = lower.range(of: term, range: from..<lower.endIndex) {
                let start = lower.distance(from: lower.startIndex, to: range.lowerBound)
                let length = lower.distance(from: range.lowerBound, to: range.upperBound)
                let chars = attributed.characters
                if start + length <= chars.count {
                    let lowerBound = chars.index(chars.startIndex, offsetBy: start)
                    let upperBound = chars.index(lowerBound, offsetBy: length)
                    attributed[lowerBound..<upperBound].backgroundColor = Color.yellow.opacity(0.45)
                    attributed[lowerBound..<upperBound].font = .system(size: 13, weight: .semibold)
                }
                from = range.upperBound
            }
        }
        return attributed
    }
}
