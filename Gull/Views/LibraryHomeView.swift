import AppKit
import SwiftUI

/// 封面书架首页：打开即见的温暖简洁阅读入口，支持全鼠标搜书、筛选、分类管理、导入单书与一键续读。
struct LibraryHomeView: View {
    let onOpenBook: (String) -> Void
    var onOpenZLib: (() -> Void)? = nil

    @Bindable private var library = LibraryStore.shared
    @Bindable private var positions = PositionStore.shared
    @Bindable private var settings = ReaderSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    enum ShelfFilter: String, CaseIterable, Identifiable {
        case all, reading, pinned, finished
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "全部"
            case .reading: "正在读"
            case .pinned: "已收藏"
            case .finished: "已读完"
            }
        }
    }

    enum ViewLayout: String, CaseIterable, Identifiable {
        case grid, list
        var id: String { rawValue }
    }

    enum ShelfSort: String, CaseIterable, Identifiable {
        case recent, name, added
        var id: String { rawValue }
        var title: String {
            switch self {
            case .recent: "最近阅读"
            case .name: "按书名"
            case .added: "最新添加"
            }
        }
    }

    @State private var searchText = ""
    @AppStorage("shelfSelectedFilter") private var selectedFilterRaw: String = ShelfFilter.all.rawValue
    @State private var selectedCategoryPath: String? = nil
    @AppStorage("shelfViewLayout") private var layoutRaw: String = ViewLayout.grid.rawValue
    @AppStorage("shelfSortBy") private var sortByRaw: String = ShelfSort.recent.rawValue
    @State private var isDropTargeted = false

    private var selectedFilter: ShelfFilter {
        get { ShelfFilter(rawValue: selectedFilterRaw) ?? .all }
        nonmutating set { selectedFilterRaw = newValue.rawValue }
    }

    private var layout: ViewLayout {
        get { ViewLayout(rawValue: layoutRaw) ?? .grid }
        nonmutating set { layoutRaw = newValue.rawValue }
    }

    private var sortBy: ShelfSort {
        get { ShelfSort(rawValue: sortByRaw) ?? .recent }
        nonmutating set { sortByRaw = newValue.rawValue }
    }

    // 鼠标弹窗状态：新建分类 / 重命名书名 / 移至废纸篓确认
    @State private var showNewCategorySheet = false
    @State private var newCategoryName = ""
    @State private var renamingBook: LibraryBook? = nil
    @State private var renameText = ""
    @State private var pendingTrashBook: LibraryBook? = nil

    private var theme: ReaderTheme { settings.theme(dark: colorScheme == .dark) }

    private var continueBook: LibraryBook? {
        library.recentBooks(limit: 1).first
    }

    private var filteredBooks: [LibraryBook] {
        _ = positions.uiRevision
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = library.books.filter { book in
            if !query.isEmpty, !LibraryRules.matches(book, filter: query) { return false }
            if let cat = selectedCategoryPath, book.folderPath != cat { return false }
            switch selectedFilter {
            case .all: return true
            case .reading:
                let p = positions.position(for: book.filePath)?.progress ?? 0
                return !book.finished && p > 0.005
            case .pinned: return book.pinned
            case .finished: return book.finished
            }
        }

        switch sortBy {
        case .recent:
            list.sort { a, b in
                let ta = positions.lastReadAt(for: a.filePath)
                let tb = positions.lastReadAt(for: b.filePath)
                if ta != tb { return ta > tb }
                if a.pinned != b.pinned { return a.pinned && !b.pinned }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
        case .name:
            list.sort { a, b in
                if a.pinned != b.pinned { return a.pinned && !b.pinned }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
        case .added:
            list.sort { a, b in
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
        }
        return list
    }

    private var readingCount: Int {
        _ = positions.uiRevision
        return library.books.filter { !$0.finished && (positions.position(for: $0.filePath)?.progress ?? 0) > 0.005 }.count
    }

    private var pinnedCount: Int { library.books.filter(\.pinned).count }
    private var finishedCount: Int { library.books.filter(\.finished).count }

    var body: some View {
        ZStack {
            Color(hex: theme.background)
                .ignoresSafeArea()

            if library.books.isEmpty {
                emptyShelfView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        topActionBar
                        if searchText.isEmpty, selectedFilter == .all, selectedCategoryPath == nil, let book = continueBook {
                            continueReadingCard(book)
                        }
                        filterAndSortBar
                        if filteredBooks.isEmpty {
                            noMatchView
                        } else if layout == .grid {
                            bookGridView
                        } else {
                            bookListView
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 20)
                    .padding(.bottom, 36)
                }
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(Color.accentColor)
                            Text("松开鼠标即可导入电子书或文件夹")
                                .font(.headline)
                        }
                        .padding(20)
                        .adaptiveGlassRect(cornerRadius: 14)
                    }
                    .padding(16)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            Task { await library.importDroppedURLs(urls) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .sheet(isPresented: $showNewCategorySheet) {
            newCategorySheet
        }
        .sheet(item: $renamingBook) { book in
            renameBookSheet(book)
        }
        .confirmationDialog(
            "移至废纸篓",
            isPresented: Binding(
                get: { pendingTrashBook != nil },
                set: { if !$0 { pendingTrashBook = nil } }
            ),
            presenting: pendingTrashBook
        ) { book in
            Button("移至废纸篓", role: .destructive) {
                Task { await library.moveBookToTrash(book.filePath) }
                pendingTrashBook = nil
            }
            Button("取消", role: .cancel) { pendingTrashBook = nil }
        } message: { book in
            Text("《\(book.displayTitle)》将被移到系统废纸篓，随时可以从废纸篓恢复。")
        }
    }

    // MARK: - 顶部搜索与导入栏

    private var topActionBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索书名、分类或文件名…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.body)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

            if let onOpenZLib {
                Button(action: onOpenZLib) {
                    Label("在线找书", systemImage: "icloud.and.arrow.down")
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help("通过 Z-Library 搜索并下载电子书到书库")
            }

            Button {
                library.importBooksFromPanel(window: NSApp.keyWindow, destinationFolder: selectedCategoryPath)
            } label: {
                Label("导入书籍", systemImage: "plus")
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("选择单本或多本电子书导入书库")

            Menu {
                Button {
                    library.addFolderFromPanel(window: NSApp.keyWindow)
                } label: {
                    Label("添加书籍文件夹…", systemImage: "folder.badge.plus")
                }
                Button {
                    newCategoryName = ""
                    showNewCategorySheet = true
                } label: {
                    Label("新建书籍分类…", systemImage: "folder.badge.gearshape")
                }
            } label: {
                Label("管理", systemImage: "folder")
            }
            .menuStyle(.borderedButton)
            .controlSize(.large)
            .fixedSize()
            .help("添加本地书籍文件夹或新建分类")
        }
    }

    // MARK: - 继续阅读大卡

    private func continueReadingCard(_ book: LibraryBook) -> some View {
        let progress = positions.position(for: book.filePath)?.progress ?? 0
        let percent = Int((min(1, max(0, progress)) * 100).rounded())

        return HStack(spacing: 18) {
            BookCoverArt(book: book, width: 76, height: 108, cornerRadius: 8)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 8) {
                Text("继续阅读")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())

                Text(book.displayTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)

                HStack(spacing: 10) {
                    if let cat = book.categoryName {
                        Label(cat, systemImage: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(book.finished ? "已读完" : "已读 \(percent)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: book.finished ? 1.0 : progress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 260)
                    .tint(book.finished ? .green : .accentColor)
            }

            Spacer(minLength: 12)

            Button {
                onOpenBook(book.filePath)
            } label: {
                Label("继续阅读", systemImage: "book.pages")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(18)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { onOpenBook(book.filePath) }
    }

    // MARK: - 筛选与排序条

    private var filterAndSortBar: some View {
        HStack(spacing: 8) {
            ForEach(ShelfFilter.allCases) { filter in
                let isSelected = selectedFilter == filter
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedFilter = filter
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter.title)
                        Text("\(count(for: filter))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
                    )
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
            }

            let categories = library.availableCategories
            if categories.count > 1 {
                Menu {
                    Button {
                        selectedCategoryPath = nil
                    } label: {
                        Label("全部分类", systemImage: selectedCategoryPath == nil ? "checkmark" : "folder")
                    }
                    Divider()
                    ForEach(categories, id: \.path) { cat in
                        Button {
                            selectedCategoryPath = cat.path
                        } label: {
                            let prefix = String(repeating: "  ", count: cat.depth)
                            Label("\(prefix)\(cat.name)", systemImage: selectedCategoryPath == cat.path ? "checkmark" : "folder")
                        }
                    }
                } label: {
                    let currentName = categories.first(where: { $0.path == selectedCategoryPath })?.name ?? "全部分类"
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(currentName)
                            .lineLimit(1)
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(selectedCategoryPath != nil ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            Spacer()

            Menu {
                ForEach(ShelfSort.allCases) { option in
                    Button {
                        sortBy = option
                    } label: {
                        Label(option.title, systemImage: sortBy == option ? "checkmark" : "arrow.up.arrow.down")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text(sortBy.title)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Picker("", selection: $layoutRaw) {
                Image(systemName: "square.grid.2x2").tag(ViewLayout.grid.rawValue)
                Image(systemName: "list.bullet").tag(ViewLayout.list.rawValue)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 72)
            .controlSize(.small)
        }
    }

    private func count(for filter: ShelfFilter) -> Int {
        switch filter {
        case .all: library.books.count
        case .reading: readingCount
        case .pinned: pinnedCount
        case .finished: finishedCount
        }
    }

    // MARK: - 封面网格与列表

    private var bookGridView: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 168), spacing: 20)], spacing: 24) {
            ForEach(filteredBooks) { book in
                ShelfBookCard(
                    book: book,
                    progress: positions.position(for: book.filePath)?.progress ?? 0,
                    categories: library.availableCategories,
                    onOpen: { onOpenBook(book.filePath) },
                    onTogglePin: { library.togglePin(book.filePath) },
                    onToggleFinished: { library.toggleFinished(book.filePath) },
                    onRename: {
                        renameText = book.displayTitle
                        renamingBook = book
                    },
                    onMoveToCategory: { target in
                        Task { await library.moveBook(book.filePath, toFolder: target) }
                    },
                    onNewCategory: {
                        newCategoryName = ""
                        showNewCategorySheet = true
                    },
                    onTrash: { pendingTrashBook = book }
                )
            }
        }
    }

    private var bookListView: some View {
        VStack(spacing: 6) {
            ForEach(filteredBooks) { book in
                ShelfBookListRow(
                    book: book,
                    progress: positions.position(for: book.filePath)?.progress ?? 0,
                    categories: library.availableCategories,
                    onOpen: { onOpenBook(book.filePath) },
                    onTogglePin: { library.togglePin(book.filePath) },
                    onToggleFinished: { library.toggleFinished(book.filePath) },
                    onRename: {
                        renameText = book.displayTitle
                        renamingBook = book
                    },
                    onMoveToCategory: { target in
                        Task { await library.moveBook(book.filePath, toFolder: target) }
                    },
                    onNewCategory: {
                        newCategoryName = ""
                        showNewCategorySheet = true
                    },
                    onTrash: { pendingTrashBook = book }
                )
            }
        }
    }

    // MARK: - 空状态与弹窗

    private var emptyShelfView: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.accentColor.opacity(0.8))

            VStack(spacing: 6) {
                Text("欢迎来到 Folio 书架")
                    .font(.title2.weight(.semibold))
                Text("导入 EPUB、Kindle 或 PDF 电子书，随时轻松静心阅读。\n也可以直接将电子书文件或文件夹拖到这里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            HStack(spacing: 12) {
                if let onOpenZLib {
                    Button(action: onOpenZLib) {
                        Label("在线找书 (Z-Library)", systemImage: "icloud.and.arrow.down")
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                Button {
                    library.importBooksFromPanel(window: NSApp.keyWindow)
                } label: {
                    Label("导入电子书…", systemImage: "plus.circle.fill")
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    library.addFolderFromPanel(window: NSApp.keyWindow)
                } label: {
                    Label("添加书籍文件夹…", systemImage: "folder.badge.plus")
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(40)
    }

    private var noMatchView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("没有找到符合条件的书籍")
                .font(.headline)
            Button("查看全部书籍") {
                searchText = ""
                selectedFilter = .all
                selectedCategoryPath = nil
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var newCategorySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建书籍分类")
                .font(.headline)
            Text("将在书库中创建一个新的分类文件夹，方便整理书籍。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("例如：小说、历史、心理学", text: $newCategoryName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitNewCategory() }
            HStack {
                Spacer()
                Button("取消") { showNewCategorySheet = false }
                Button("创建") { commitNewCategory() }
                    .buttonStyle(.borderedProminent)
                    .disabled(newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commitNewCategory() {
        let name = newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        showNewCategorySheet = false
        Task {
            if let path = await library.createCategory(name: name) {
                selectedCategoryPath = path
            }
        }
    }

    private func renameBookSheet(_ book: LibraryBook) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("修改书名")
                .font(.headline)
            Text("仅修改书架显示名称，不会改动原文件。留空可恢复默认书名。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("输入书名", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    library.renameBook(book.filePath, displayTitle: renameText)
                    renamingBook = nil
                }
            HStack {
                Spacer()
                Button("取消") { renamingBook = nil }
                Button("保存") {
                    library.renameBook(book.filePath, displayTitle: renameText)
                    renamingBook = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 书架封面卡片（全鼠标悬停操作）

private struct ShelfBookCard: View {
    let book: LibraryBook
    let progress: Double
    let categories: [(name: String, path: String, depth: Int)]
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onToggleFinished: () -> Void
    let onRename: () -> Void
    let onMoveToCategory: (String) -> Void
    let onNewCategory: () -> Void
    let onTrash: () -> Void

    @State private var hovered = false

    private var percent: Int { Int((min(1, max(0, progress)) * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                BookCoverArt(book: book, width: 142, height: 198, cornerRadius: 9)
                    .shadow(color: .black.opacity(hovered ? 0.18 : 0.10), radius: hovered ? 10 : 5, y: hovered ? 5 : 2)
                    .scaleEffect(hovered ? 1.02 : 1.0)
                    .animation(.easeOut(duration: 0.16), value: hovered)
                    .onTapGesture(perform: onOpen)

                // 全鼠标轻操作按钮：收藏星标 + 更多菜单，无需记右键
                if hovered || book.pinned {
                    HStack(spacing: 4) {
                        Button(action: onTogglePin) {
                            Image(systemName: book.pinned ? "star.fill" : "star")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(book.pinned ? .orange : .primary)
                                .frame(width: 24, height: 24)
                                .adaptiveGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help(book.pinned ? "取消收藏" : "收藏置顶")

                        if hovered {
                            Menu {
                                bookMenuItems
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 24, height: 24)
                                    .adaptiveGlassCircle(interactive: true)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("更多书籍管理操作")
                        }
                    }
                    .padding(7)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(book.displayTitle)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(height: 34, alignment: .topLeading)
                    .onTapGesture(perform: onOpen)

                HStack(spacing: 6) {
                    if book.finished {
                        Label("已读完", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else if percent > 0 {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .frame(height: 4)
                        Text("\(percent)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(book.categoryName ?? "未开始")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 142, alignment: .leading)
        }
        .onHover { hovered = $0 }
        .contextMenu { bookMenuItems }
    }

    @ViewBuilder
    private var bookMenuItems: some View {
        Button { onOpen() } label: { Label("打开阅读", systemImage: "book.pages") }
        Button { AppDelegate.shared.openBook(book.url) } label: { Label("在新窗口打开", systemImage: "macwindow.badge.plus") }
        Divider()
        Button(action: onTogglePin) {
            Label(book.pinned ? "取消收藏" : "收藏置顶", systemImage: book.pinned ? "star.slash" : "star")
        }
        Button(action: onToggleFinished) {
            Label(book.finished ? "标为未读" : "标为已读完", systemImage: book.finished ? "circle" : "checkmark.circle")
        }
        Button(action: onRename) {
            Label("修改书名…", systemImage: "pencil")
        }
        if !categories.isEmpty {
            Menu("移入分类") {
                ForEach(categories, id: \.path) { cat in
                    Button {
                        onMoveToCategory(cat.path)
                    } label: {
                        let prefix = String(repeating: "  ", count: cat.depth)
                        Label("\(prefix)\(cat.name)", systemImage: book.folderPath == cat.path ? "checkmark" : "folder")
                    }
                    .disabled(book.folderPath == cat.path)
                }
                Divider()
                Button("新建分类…", action: onNewCategory)
            }
        }
        Divider()
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([book.url])
        } label: {
            Label("在访达中显示", systemImage: "folder")
        }
        Button(role: .destructive, action: onTrash) {
            Label("移至废纸篓…", systemImage: "trash")
        }
    }
}

// MARK: - 书架简洁列表行

private struct ShelfBookListRow: View {
    let book: LibraryBook
    let progress: Double
    let categories: [(name: String, path: String, depth: Int)]
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onToggleFinished: () -> Void
    let onRename: () -> Void
    let onMoveToCategory: (String) -> Void
    let onNewCategory: () -> Void
    let onTrash: () -> Void

    @State private var hovered = false

    private var percent: Int { Int((min(1, max(0, progress)) * 100).rounded()) }

    var body: some View {
        HStack(spacing: 12) {
            BookCoverArt(book: book, width: 34, height: 48, cornerRadius: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(book.displayTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let cat = book.categoryName {
                        Text(cat)
                    }
                    Text(book.url.pathExtension.uppercased())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if book.finished {
                Label("已读完", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if percent > 0 {
                HStack(spacing: 6) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 68)
                    Text("\(percent)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }

            Button(action: onTogglePin) {
                Image(systemName: book.pinned ? "star.fill" : "star")
                    .foregroundStyle(book.pinned ? .orange : .secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovered || book.pinned ? 1 : 0.35)
            .help(book.pinned ? "取消收藏" : "收藏置顶")

            Menu {
                Button("打开阅读", action: onOpen)
                Button("在新窗口打开") { AppDelegate.shared.openBook(book.url) }
                Divider()
                Button(book.finished ? "标为未读" : "标为已读完", action: onToggleFinished)
                Button("修改书名…", action: onRename)
                if !categories.isEmpty {
                    Menu("移入分类") {
                        ForEach(categories, id: \.path) { cat in
                            Button(cat.name) { onMoveToCategory(cat.path) }
                                .disabled(book.folderPath == cat.path)
                        }
                        Divider()
                        Button("新建分类…", action: onNewCategory)
                    }
                }
                Divider()
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([book.url]) }
                Button("移至废纸篓…", role: .destructive, action: onTrash)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(hovered ? Color.primary.opacity(0.055) : Color.primary.opacity(0.025))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovered = $0 }
    }
}

// MARK: - 封面渲染组件（无封面时自动生成素雅纸感封面）

struct BookCoverArt: View {
    let book: LibraryBook
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 8

    @State private var image: NSImage?

    private static let fallbackPalettes: [(bg: String, fg: String)] = [
        ("#EAE3D8", "#4A3F33"),
        ("#DDE7E1", "#2B4035"),
        ("#DEE5EE", "#2A394D"),
        ("#EFE3E2", "#4E3436"),
        ("#E9E5EE", "#3D344C"),
        ("#EBE7D6", "#4A4329"),
    ]

    private var palette: (bg: String, fg: String) {
        let hash = book.displayTitle.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return Self.fallbackPalettes[abs(hash) % Self.fallbackPalettes.count]
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                ZStack {
                    Color(hex: palette.bg)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.displayTitle)
                            .font(.system(size: max(10, width * 0.095), weight: .semibold, design: .serif))
                            .foregroundStyle(Color(hex: palette.fg))
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Text(book.url.pathExtension.uppercased())
                            .font(.system(size: max(8, width * 0.065), weight: .medium))
                            .foregroundStyle(Color(hex: palette.fg).opacity(0.6))
                    }
                    .padding(max(6, width * 0.1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(width: width, height: height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
        .task(id: book.filePath) {
            image = await CoverService.shared.cover(for: book.filePath)
        }
    }
}
