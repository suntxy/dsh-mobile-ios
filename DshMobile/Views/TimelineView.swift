import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

private struct BottomMarkerKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 03 / 04 / 05 · 会话时间线：流式输出、工具卡、内联审批、结果 chips、命令面板、上滑待确认浮条。
struct TimelineView: View {
    @EnvironmentObject var app: AppState
    @State private var draft = ""
    @State private var atBottom = true
    @State private var hasNewBelow = false
    @State private var lastSeenCount = 0
    @State private var followOnce = false
    @State private var paletteDismissed = false
    @State private var showRename = false
    @State private var showShare = false
    @State private var showPanel = false
    @State private var shareText = ""
    @State private var exporting = false
    @StateObject private var speech = SpeechInputController()
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @FocusState private var inputFocused: Bool

    // MARK: - derived

    private var running: Bool { (app.session?.isRunning ?? false) || app.streamActive }

    private var readOnlyInput: Bool {
        guard let m = app.me else { return false }
        return m.isReadOnly || !(m.permissions?.allowInput ?? true)
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { (!trimmedDraft.isEmpty || !pendingAttachments.isEmpty) && !app.sending && !readOnlyInput }
    private var attachmentDemoMode: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-attachment-demo") }
    private var pendingAttachmentBytes: Int { pendingAttachments.reduce(0) { $0 + $1.data.count } }

    private var paletteActive: Bool {
        !paletteDismissed && draft.hasPrefix("/") && !draft.contains(" ") && !draft.contains("\n")
    }

    private var titleText: String {
        let t = app.session?.title ?? ""
        return t.isEmpty ? L10n.t("会话") : t
    }

    private var workspaceLabel: String? {
        guard let s = app.session else { return nil }
        if let wid = s.workspaceId, let w = app.workspaces.first(where: { $0.workspaceId == wid }) { return w.displayTitle }
        if let cwd = s.cwd, !cwd.isEmpty { return PathUtil.baseName(cwd) }
        return nil
    }

    private var dotTone: Tone {
        if !app.pendingApprovals.isEmpty { return .amber }
        if app.currentQuestion != nil { return .amber }
        if running { return .accent }
        return .green
    }

    private var statusText: String {
        if !app.pendingApprovals.isEmpty { return L10n.f("等待确认 · %@ 项", "\(app.pendingApprovals.count)") }
        if app.currentQuestion != nil { return L10n.t("等待回答") }
        if running { return L10n.t("运行中") }
        if app.events.isEmpty && app.streamingText.isEmpty { return L10n.t("空闲") }
        return L10n.t("已完成")
    }

    private var isArchived: Bool { app.session?.isArchived ?? false }

    // MARK: - body

    var body: some View {
        GeometryReader { outer in
            VStack(spacing: 0) {
                topBar
                GeometryReader { geo in
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        ScrollView {
                            // Plain VStack (not LazyVStack): opening a keyboard while appending
                            // streamed rows repeatedly hit a LazyStack placement loop in SwiftUI.
                            VStack(alignment: .leading, spacing: 14) {
                                historyHeader
                                timelineContent
                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom")
                                    .background(
                                        GeometryReader { g in
                                            Color.clear.preference(key: BottomMarkerKey.self, value: g.frame(in: .named("timelineScroll")).minY)
                                        }
                                    )
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                            .padding(.bottom, 24)
                        }
                        .coordinateSpace(name: "timelineScroll")
                        .scrollDismissesKeyboard(.interactively)
                        // Tapping the transcript dismisses the keyboard without blocking buttons/cards.
                        .simultaneousGesture(TapGesture().onEnded { if inputFocused { inputFocused = false } })
                        .onPreferenceChange(BottomMarkerKey.self) { y in
                            let threshold = geo.size.height + (inputFocused ? 340 : 56)
                            let near = y <= threshold
                            if near != atBottom { atBottom = near }
                        }
                        .onChange(of: app.timeline) { _, items in
                            let grew = items.count > lastSeenCount
                            if atBottom || followOnce {
                                followOnce = false
                                scrollToBottom(proxy, animated: grew && !app.streamActive)
                            } else if grew {
                                hasNewBelow = true
                            }
                            lastSeenCount = items.count
                        }
                        .onChange(of: app.streamingText) { _, _ in
                            if atBottom { scrollToBottom(proxy, animated: false) }
                        }
                        .onChange(of: atBottom) { _, near in
                            if near { hasNewBelow = false }
                        }
                        .onAppear {
                            lastSeenCount = app.timeline.count
                            DispatchQueue.main.async {
                                proxy.scrollTo("bottom", anchor: .bottom)
                            }
                        }

                        floatingPill(proxy: proxy)
                    }
                }
                }
                composerArea
            }
            // iPad: use the full window width (the previous 820pt centered column left
            // dead gutters in both orientations). Top bar / transcript / composer keep
            // their own horizontal padding, so edge spacing stays consistent.
            .frame(width: outer.size.width)
            .padding(.bottom, keyboardOverlap(containerBottom: outer.frame(in: .global).maxY))
            .frame(width: outer.size.width, height: outer.size.height, alignment: .top)
        }
        .background(Palette.bg.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            handleKeyboardFrame(note)
        }
        // The candidate bar / IME panel (e.g. Chinese pinyin grid) can resize the keyboard
        // without a will-change notification, so track explicit frame changes as well.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { note in
            handleKeyboardFrame(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            if app.keyboardVisible { app.keyboardVisible = false }
            app.keyboardTop = UIScreen.main.bounds.height
        }
        .onDisappear {
            if app.keyboardVisible { app.keyboardVisible = false }
            app.keyboardTop = UIScreen.main.bounds.height
        }
        .onChange(of: draft) { _, v in
            if !v.hasPrefix("/") || v.count <= 1 { paletteDismissed = false }
        }
        // An ask_user_question / plan-review card needs the space above the composer.
        // Dismiss the keyboard when it arrives (the draft was just sent/cleared), so
        // the card's options stay visible instead of being squeezed by an expanded field.
        .onChange(of: app.currentQuestion?.qid) { _, qid in
            if qid != nil { inputFocused = false }
        }
        .task {
            if app.models == nil || app.workspaces.isEmpty { await app.refreshMeta() }
        }
        .sheet(isPresented: $showRename) {
            if let sid = app.sessionId {
                TimelineRenameSheet(sid: sid, initial: app.session?.title ?? "").environmentObject(app)
            }
        }
        .sheet(isPresented: $showShare) {
            ActivityView(items: [shareText])
        }
        .sheet(isPresented: $showPanel) {
            SessionPanelSheet().environmentObject(app)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 3, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await loadPhotoItems(items) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                var rejected = 0
                for url in urls.prefix(8) {
                    if let a = PendingAttachment.fromFile(url: url), addPendingAttachment(a) {
                    } else { rejected += 1 }
                }
                if rejected > 0 { app.toast(L10n.t("文件过大或无法读取（单个上限 6 MB，最多 8 个）"), tone: .amber) }
            case .failure(let error):
                app.toast(L10n.f("选择文件失败：%@", error.localizedDescription), tone: .red)
            }
        }
        .onAppear {
            speech.onTranscript = { text in
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draft = clean
                } else if !draft.hasSuffix(clean) {
                    draft += clean
                }
                inputFocused = true
            }
        }
        .onChange(of: speech.errorText) { _, message in
            if let message, !message.isEmpty {
                app.toast(message, tone: .red)
                speech.errorText = nil
            }
        }
        .onDisappear { speech.stop() }
    }

    private func handleKeyboardFrame(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let screenH = UIScreen.main.bounds.height
        let visible = frame.minY < screenH - 1
        let top = visible ? frame.minY : screenH
        if top != app.keyboardTop { app.keyboardTop = top }
        if visible != app.keyboardVisible { app.keyboardVisible = visible }
    }

    /// SwiftUI's keyboard avoidance follows will-change frames, which are not sent every time the
    /// keyboard resizes (e.g. the pinyin candidate bar swapping to the taller emoji suggestion
    /// bar). The container is already lifted by the system inset; whatever part of its bottom
    /// still sits under the keyboard becomes extra bottom padding so the composer stays tappable.
    private func keyboardOverlap(containerBottom: CGFloat) -> CGFloat {
        guard app.keyboardVisible else { return 0 }
        return max(0, containerBottom - app.keyboardTop)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            if !PadLayout.isPad {
                Button {
                    inputFocused = false
                    app.showGroups = true
                } label: {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(Font.dshScaled(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Palette.floating))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                        .shadow(color: Palette.shadow.opacity(0.9), radius: 9, y: 2)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.t("分组与会话"))
                .accessibilityIdentifier("groups.open")
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(titleText)
                        .font(Font.dshScaled(size: 17, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if app.session?.isPinned == true {
                        Image(systemName: "pin.fill")
                            .font(Font.dshScaled(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.amber)
                            .accessibilityLabel(L10n.t("已置顶"))
                            .accessibilityIdentifier("timeline.pinnedBadge")
                    }
                }
                HStack(spacing: 4) {
                    StatusDot(color: dotTone.color, pulsing: running && app.pendingApprovals.isEmpty && app.currentQuestion == nil)
                    Text(statusText)
                        .font(Font.dshScaled(size: 11.5, weight: .regular))
                        .foregroundStyle(dotTone == .amber || dotTone == .accent ? dotTone.color : Palette.muted)
                        .lineLimit(1)
                    if let ws = workspaceLabel {
                        Text("· \(ws)").font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            // One quiet floating pill for the two top-right actions: new session (plus) and
            // session settings (gear). Keeps the title area dominant like WorkBuddy's header.
            HStack(spacing: 0) {
                if !PadLayout.isPad {
                    Button {
                        inputFocused = false
                        Haptics.soft()
                        app.closeSession()
                    } label: {
                        Image(systemName: "plus")
                            .font(Font.dshScaled(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(L10n.t("新建会话"))
                    .accessibilityIdentifier("timeline.newSession")
                }
                sessionMenu
            }
            .padding(2)
            .background(Capsule().fill(Palette.floating))
            .overlay(Capsule().stroke(Palette.line, lineWidth: 0.6))
            .shadow(color: Palette.shadow.opacity(0.9), radius: 10, y: 3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var sessionMenu: some View {
        Menu {
            Button {
                inputFocused = false
                showPanel = true
            } label: { Label(L10n.t("运行环境"), systemImage: "sidebar.right") }
            Button {
                inputFocused = false
                app.openRoute(.results)
            } label: { Label(L10n.t("结果文件（全部产物）"), systemImage: "doc.on.doc") }
            Divider()
            Button { showRename = true } label: { Label(L10n.t("重命名"), systemImage: "pencil") }
            Button { exportShare() } label: { Label(exporting ? L10n.t("正在导出…") : L10n.t("导出 Markdown"), systemImage: "square.and.arrow.up") }
            if let sid = app.sessionId, !isArchived {
                let pinned = app.session?.isPinned ?? false
                Button {
                    Task { await app.setSessionPinned(sid, pinned: !pinned) }
                } label: {
                    Label(pinned ? L10n.t("取消置顶") : L10n.t("置顶会话"),
                          systemImage: pinned ? "pin.slash" : "pin")
                }
            }
            if let sid = app.sessionId {
                Divider()
                Button(role: .destructive) {
                    Task {
                        await app.archiveSession(sid, archived: true)
                        app.closeSession()
                    }
                } label: { Label(L10n.t("归档并返回"), systemImage: "archivebox") }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(Font.dshScaled(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.t("会话设置"))
        .accessibilityIdentifier("timeline.sessionSettings")
    }

    private func exportShare() {
        guard let sid = app.sessionId, !exporting else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let md = try await app.api.exportMarkdown(sid)
                shareText = md.isEmpty ? L10n.t("(空会话)") : md
                showShare = true
            } catch {
                if !app.handleUnauthorizedIfNeeded(error) {
                    app.toast(L10n.f("导出失败 · %@", "\(app.errorText(error, action: L10n.t("导出")))"), tone: .red)
                }
            }
        }
    }

    // MARK: - timeline content

    @ViewBuilder
    private var historyHeader: some View {
        if app.hasMoreEvents {
            Button {
                Task { await app.loadOlderEvents() }
            } label: {
                HStack(spacing: 6) {
                    if app.loadingOlder { ProgressView().controlSize(.mini).tint(Palette.accentInk) }
                    Text(app.loadingOlder ? L10n.t("正在加载更早的消息…") : L10n.t("加载更早的消息"))
                        .font(Font.dshScaled(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .disabled(app.loadingOlder)
            .accessibilityIdentifier("timeline.loadOlder")
        }
        if isArchived {
            HStack(spacing: 6) {
                Image(systemName: "archivebox").font(Font.dshScaled(size: 11, weight: .semibold))
                Text(L10n.t("已归档 · 只读查看，发送消息会自动恢复")).font(Font.dshScaled(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Palette.amber)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.amber.opacity(0.1)))
        }
    }

    @ViewBuilder
    private var timelineContent: some View {
        if app.loadingEvents && app.events.isEmpty && app.timeline.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Palette.accentInk)
                Text(L10n.t("正在加载时间线…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
        } else if let err = app.timelineError, app.events.isEmpty, app.timeline.isEmpty {
            ErrorBanner(text: err) {
                Task { await app.loadSession(mode: .replace) }
            }
            .padding(.top, 8)
        } else if app.timeline.isEmpty {
            EmptyHint(icon: "text.bubble", title: L10n.t("还没有消息"), detail: L10n.t("在下方输入第一条指令开始对话"))
        } else {
            ForEach(app.timeline) { item in
                TimelineRow(item: item)
            }
        }
    }

    // MARK: - floating pill

    @ViewBuilder
    private func floatingPill(proxy: ScrollViewProxy) -> some View {
        if !atBottom && !app.timeline.isEmpty {
            let pending = app.pendingApprovals.count + (app.currentQuestion == nil ? 0 : 1)
            Button {
                followOnce = false
                hasNewBelow = false
                scrollToBottom(proxy, animated: true)
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "arrow.down")
                        .font(Font.dshScaled(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Palette.floating))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.6))
                        .shadow(color: Palette.shadow, radius: 12, y: 4)
                    if pending > 0 {
                        Text("\(pending)")
                            .font(Font.dshScaled(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(Circle().fill(Palette.amber))
                            .overlay(Circle().stroke(Palette.floating, lineWidth: 1.5))
                            .offset(x: 3, y: -3)
                    } else if app.streamActive || hasNewBelow {
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Palette.floating, lineWidth: 1.2))
                            .offset(x: 2, y: -1)
                    }
                }
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(app.currentQuestion != nil
                                ? L10n.t("等待你的回答 · 点此查看")
                                : (pending > 0 ? L10n.f("%@ 项待确认 · 点此查看", "\(pending)") : ((app.streamActive || hasNewBelow) ? L10n.t("有新内容 · 回到底部") : L10n.t("回到底部"))))
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("timeline.floatingPill")
        }
    }

    // MARK: - composer

    @ViewBuilder
    private var composerArea: some View {
        VStack(spacing: 0) {
            if paletteActive {
                CommandPalette(
                    query: draft,
                    onPick: { pick in pickPalette(pick) },
                    onClose: {
                        paletteDismissed = true
                        inputFocused = false
                    }
                )
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            composerContextBar
            if !pendingAttachments.isEmpty {
                attachmentStrip
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            if let question = app.currentQuestion {
                QuestionCard(pending: question)
                    .environmentObject(app)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .id(question.qid)
            }
            composerRow
        }
        .background(Palette.bg)
        .animation(.easeOut(duration: 0.15), value: paletteActive)
    }

    private func isCurrentModel(provider: String, model: String) -> Bool {
        guard let cur = app.currentModel else { return false }
        return cur.provider == provider && cur.model == model
    }

    private func pickModel(provider: String, model: String) {
        Task { await app.setModel(provider: provider, model: model) }
    }

    @ViewBuilder
    private var modelMenu: some View {
        if let d = app.models?.default {
            Button {
                pickModel(provider: d.provider, model: d.model)
            } label: {
                Label(L10n.f("默认 · %@", app.modelDisplayName(provider: d.provider, model: d.model)), systemImage: isCurrentModel(provider: d.provider, model: d.model) ? "checkmark.circle.fill" : "sparkles")
            }
        }
        ForEach(app.models?.groups ?? []) { g in
            Section(g.name ?? g.id) {
                ForEach(g.models ?? []) { m in
                    Button {
                        pickModel(provider: g.id, model: m.id)
                    } label: {
                        Label(m.displayName, systemImage: isCurrentModel(provider: g.id, model: m.id) ? "checkmark.circle.fill" : "cpu")
                    }
                }
            }
        }
        if (app.models?.groups ?? []).isEmpty {
            Text(L10n.t("暂无可用模型"))
        }
    }

    private var composerContextBar: some View {
        HStack(spacing: 6) {
            Menu {
                modelMenu
            } label: {
                HStack(spacing: 4) {
                    if app.modelBusy {
                        ProgressView().controlSize(.mini).tint(Palette.accentInk)
                    } else {
                        Image(systemName: "cpu").font(Font.dshScaled(size: 9, weight: .medium))
                    }
                    Text(app.currentModelLabel).font(Font.dshScaled(size: 11.5, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(Font.dshScaled(size: 7.5, weight: .semibold)).opacity(0.5)
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .disabled(app.modelBusy || readOnlyInput)
            .accessibilityLabel(L10n.t("切换模型"))
            .accessibilityValue(app.currentModelLabel)
            .accessibilityIdentifier("composer.modelMenu")

            ModeCapsule(compact: true)

            if running {
                Text(AppSettings.shared.busyEnter == .steer
                     ? L10n.t("运行中 · 发送即插话")
                     : L10n.t("运行中 · 发送将排队"))
                    .font(Font.dshScaled(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if readOnlyInput {
                Pill(text: L10n.t("只读"), tone: .amber, icon: "lock.fill")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    /// Tapping the field grows it from one compact line to a ~3-line editor (growing up
    /// to 9 lines as text is added), so long drafts stay readable. Actions live in a
    /// toolbar below the field instead of a left column: with multi-line input there is
    /// no tall empty gutter above the palette / attachment / voice buttons.
    private var composerExpanded: Bool {
        inputFocused || !trimmedDraft.isEmpty || !pendingAttachments.isEmpty
    }

    private var composerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $draft, prompt: Text(placeholder).foregroundStyle(Palette.faint), axis: .vertical)
                .lineLimit(composerExpanded ? 3...9 : 1...1)
                .font(Font.dshScaled(size: 16))
                .foregroundStyle(Palette.text)
                .focused($inputFocused)
                .disabled(readOnlyInput)
                .frame(minHeight: composerExpanded ? 76 : 32, alignment: composerExpanded ? .topLeading : .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .accessibilityIdentifier("composer.input")

            HStack(spacing: 8) {
                paletteButton
                attachButton
                voiceButton
                Spacer(minLength: 4)
                if running { stopButton }
                sendButton
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Palette.floating))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(inputFocused ? Palette.accent.opacity(0.32) : Palette.line, lineWidth: inputFocused ? 1 : 0.6)
        )
        .shadow(color: Palette.shadow, radius: 16, y: 5)
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .animation(.easeOut(duration: 0.24), value: composerExpanded)
    }

    private var paletteButton: some View {
        Button {
            togglePalette()
        } label: {
            Image(systemName: paletteActive ? "xmark" : "plus")
                .font(Font.dshScaled(size: 14, weight: .semibold))
                .foregroundStyle(paletteActive ? Palette.muted : Palette.accentInk)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Palette.surface2))
        }
        .buttonStyle(PressableStyle())
        .disabled(readOnlyInput)
        .accessibilityLabel(L10n.t("命令面板"))
        .accessibilityIdentifier("composer.paletteButton")
    }

    private var stopButton: some View {
        Button {
            Task { await app.stopTurn() }
        } label: {
            Image(systemName: "stop.fill")
                .font(Font.dshScaled(size: 12, weight: .bold))
                .foregroundStyle(Palette.red)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Palette.red.opacity(0.16)))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(L10n.t("停止任务"))
        .accessibilityIdentifier("composer.stop")
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingAttachments.enumerated()), id: \.element.id) { idx, a in
                    HStack(spacing: 6) {
                        Image(systemName: a.isImage ? "photo.fill" : "doc.text.fill")
                            .font(Font.dshScaled(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.accentInk)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(a.name).font(Font.dshScaled(size: 11.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                            Text(a.sizeLabel).font(Font.dshScaled(size: 9.5)).foregroundStyle(Palette.faint)
                        }
                        Button {
                            if pendingAttachments.indices.contains(idx) { pendingAttachments.remove(at: idx) }
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(Font.dshScaled(size: 13)).foregroundStyle(Palette.faint)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel(L10n.t("移除附件"))
                        .accessibilityIdentifier("composer.attachment.remove.\(idx)")
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 0.8))
                    .accessibilityIdentifier("composer.attachment.\(idx)")
                }
            }
        }
    }

    @ViewBuilder
    private var attachButton: some View {
        if attachmentDemoMode {
            Button { addDemoAttachment() } label: { attachIcon }
                .buttonStyle(PressableStyle())
                .disabled(readOnlyInput)
                .accessibilityLabel(L10n.t("添加附件"))
                .accessibilityIdentifier("composer.attach")
        } else {
            Menu {
                Button { showPhotoPicker = true } label: { Label(L10n.t("照片或图片"), systemImage: "photo.on.rectangle") }
                Button { showFileImporter = true } label: { Label(L10n.t("文件"), systemImage: "folder") }
            } label: { attachIcon }
            .disabled(readOnlyInput)
            .accessibilityLabel(L10n.t("添加附件"))
            .accessibilityIdentifier("composer.attach")
        }
    }

    private var attachIcon: some View {
        Image(systemName: "paperclip")
            .font(Font.dshScaled(size: 13, weight: .semibold))
            .foregroundStyle(readOnlyInput ? Palette.faint : Palette.muted)
            .frame(width: 32, height: 34)
            .background(Circle().fill(Palette.surface2))
    }

    private var voiceButton: some View {
        Button { speech.toggle() } label: {
            Image(systemName: speech.isRecording ? "waveform" : "mic.fill")
                .font(Font.dshScaled(size: 13, weight: .semibold))
                .foregroundStyle(speech.isRecording ? Palette.red : (readOnlyInput ? Palette.faint : Palette.muted))
                .frame(width: 32, height: 34)
                .background(Circle().fill(speech.isRecording ? Palette.red.opacity(0.16) : Palette.surface2))
        }
        .buttonStyle(PressableStyle())
        .disabled(readOnlyInput)
        .accessibilityLabel(speech.isRecording ? L10n.t("停止语音输入") : L10n.t("语音输入"))
        .accessibilityIdentifier("composer.voice")
    }

    private func addDemoAttachment() {
        guard pendingAttachments.count < 8 else { return }
        let size = CGSize(width: 160, height: 100)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor(red: 0.10, green: 0.45, blue: 0.42, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: UIColor.white]
            ("截图示例" as NSString).draw(at: CGPoint(x: 24, y: 34), withAttributes: attrs)
        }
        if let png = image.pngData(), let att = PendingAttachment.fromImageData(png, name: "示例截图") {
            _ = addPendingAttachment(att)
        }
    }

    @discardableResult
    private func addPendingAttachment(_ a: PendingAttachment) -> Bool {
        guard pendingAttachments.count < 8 else {
            app.toast(L10n.t("一次最多附带 8 个附件"), tone: .amber)
            return false
        }
        guard pendingAttachmentBytes + a.data.count <= 20 * 1024 * 1024 else {
            app.toast(L10n.t("本次附件总大小不能超过 20 MB"), tone: .amber)
            return false
        }
        pendingAttachments.append(a)
        return true
    }

    private func loadPhotoItems(_ items: [PhotosPickerItem]) async {
        for (idx, item) in items.enumerated() {
            guard pendingAttachments.count < 8 else {
                app.toast(L10n.t("一次最多附带 8 个附件"), tone: .amber)
                break
            }
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    let name = "照片-\(Int(Date().timeIntervalSince1970))-\(idx)"
                    if let att = PendingAttachment.fromImageData(data, name: name) {
                        if !addPendingAttachment(att) { break }
                    } else {
                        app.toast(L10n.t("图片过大，无法添加（压缩后上限 6 MB）"), tone: .amber)
                    }
                }
            } catch {
                app.toast(L10n.f("读取照片失败：%@", error.localizedDescription), tone: .red)
            }
        }
    }

    private var placeholder: String {
        if readOnlyInput { return L10n.t("只读模式 · 仅可查看") }
        return running ? L10n.t("插话，或输入新指令…") : L10n.t("输入指令，/ 唤起命令…")
    }

    @ViewBuilder
    private var sendButton: some View {
        if running {
            Button {
                sendFromComposer()
            } label: {
                HStack(spacing: 4) {
                    if app.sending {
                        ProgressView().controlSize(.mini).tint(Palette.onAccent)
                    } else {
                        Image(systemName: "arrow.up").font(Font.dshScaled(size: 12, weight: .bold))
                    }
                    Text(L10n.t("插话")).font(Font.dshScaled(size: 13, weight: .semibold))
                }
                .foregroundStyle(canSend ? Palette.onAccent : Palette.faint)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Capsule().fill(canSend ? Palette.accent : Palette.surface3))
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSend)
            .accessibilityIdentifier("composer.send")
        } else {
            Button {
                sendFromComposer()
            } label: {
                ZStack {
                    Circle().fill(canSend ? Palette.accent : Palette.surface3)
                    if app.sending {
                        ProgressView().controlSize(.mini).tint(Palette.onAccent)
                    } else {
                        Image(systemName: readOnlyInput ? "lock.fill" : "arrow.up")
                            .font(Font.dshScaled(size: 14, weight: .bold))
                            .foregroundStyle(canSend ? Palette.onAccent : Palette.faint)
                    }
                }
                .frame(width: 34, height: 34)
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSend && !readOnlyInput)
            .accessibilityLabel(L10n.t("发送"))
            .accessibilityIdentifier("composer.send")
        }
    }

    private func togglePalette() {
        guard !readOnlyInput else {
            app.toast(L10n.t("只读模式 · 仅可查看"), tone: .amber)
            return
        }
        if paletteActive {
            paletteDismissed = true
            inputFocused = false
        } else {
            paletteDismissed = false
            if !draft.hasPrefix("/") {
                draft = "/"
            }
            inputFocused = true
        }
    }

    private func pickPalette(_ pick: PalettePick) {
        switch pick {
        case .command(let c):
            let hint = c.argHint ?? ""
            if !hint.isEmpty {
                draft = "/" + c.name + " "
                paletteDismissed = false
                inputFocused = true
            } else {
                draft = "/" + c.name
                paletteDismissed = true
                inputFocused = true
            }
        case .skill(let s):
            draft = "/" + s.name + " "
            paletteDismissed = false
            inputFocused = true
        }
    }

    private func sendFromComposer() {
        guard !app.sending else { return }
        guard !readOnlyInput else {
            app.toast(L10n.t("只读模式 · 仅可查看"), tone: .amber)
            return
        }
        let text = trimmedDraft
        let attachments = pendingAttachments
        guard !text.isEmpty || !attachments.isEmpty else { return }
        draft = ""
        pendingAttachments = []
        speech.stop()
        paletteDismissed = false
        followOnce = true
        Task { await app.send(text: text, attachments: attachments) }
    }
}

// MARK: - Timeline row

struct TimelineRow: View {
    let item: TimelineItem

    var body: some View {
        switch item {
        case .user(_, let text):
            UserBubble(text: text)
        case .assistant(_, let text, let streaming):
            AssistantBlock(text: text, streaming: streaming)
        case .thinking:
            // Builders always consume thinking into a compact `.process` record; never render a
            // wall of chain-of-thought in the transcript if a stray flat item ever appears.
            EmptyView()
        case .tool(let t):
            ToolCard(item: t)
        case .retry:
            EmptyView()
        case .approval(let a):
            InlineApprovalCard(approval: a)
        case .divider(_, let text, let tone):
            TurnDivider(text: text, tone: tone)
        case .files(_, let chips):
            ResultsChipsCard(chips: chips)
        case .turnChanges(_, _, let summary):
            TurnChangesCard(summary: summary)
        case .process(_, let run):
            ProcessStripView(run: run)
        }
    }
}

struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 42)
            Text(text)
                .font(Font.dshScaled(size: 16))
                .foregroundStyle(Palette.text)
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 7, topTrailingRadius: 20, style: .continuous).fill(Palette.bubble))
        }
        .accessibilityIdentifier("timeline.userBubble")
    }
}

struct AssistantBlock: View {
    let text: String
    let streaming: Bool

    var body: some View {
        // Plain full-width Markdown: no avatar/sparkles gutter, so the answer starts at the
        // same left edge as the compact process strip and uses the whole transcript width.
        VStack(alignment: .leading, spacing: 4) {
            if text.isEmpty && streaming {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle().fill(Palette.muted).frame(width: 5, height: 5).opacity(0.6)
                    }
                    Text(L10n.t("正在生成…")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                }
                .padding(.vertical, 4)
            } else if !text.isEmpty {
                MarkdownText(text: text, baseSize: 16)
                if streaming {
                    BlinkingCursor()
                } else {
                    AnswerActionsView(text: text)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
        .accessibilityIdentifier(streaming ? "timeline.assistant.live" : "timeline.assistant")
    }
}

struct TurnDivider: View {
    let text: String
    let tone: Tone

    private var icon: String {
        switch tone {
        case .amber: return "stop.fill"
        case .red: return "exclamationmark.triangle.fill"
        default: return "checkmark"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 4) {
                Image(systemName: icon).font(Font.dshScaled(size: 8.5, weight: .bold))
                Text(text).font(Font.dshScaled(size: 11, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(tone == .neutral ? Palette.faint : tone.color)
            .fixedSize()
            Rectangle().fill(Palette.line).frame(height: 1)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Rename sheet for a session id (used from timeline menu)

struct TimelineRenameSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let sid: String
    @State private var title: String
    @State private var saving = false

    init(sid: String, initial: String) {
        self.sid = sid
        _title = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Palette.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    TextField("", text: $title, prompt: Text(L10n.t("会话标题")).foregroundStyle(Palette.faint))
                        .font(Font.dshScaled(size: 15))
                        .foregroundStyle(Palette.text)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.line2, lineWidth: 0.8))
                        .submitLabel(.done)
                        .onSubmit { save() }
                        .accessibilityIdentifier("timeline.rename.field")
                    Text(L10n.t("仅修改标题，不会影响会话内容")).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
                    PrimaryButton(title: L10n.t("保存"), icon: "checkmark", enabled: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, loading: saving) {
                        save()
                    }
                    .accessibilityIdentifier("timeline.rename.save")
                    Spacer(minLength: 0)
                }
                .padding(18)
            }
            .navigationTitle(L10n.t("重命名会话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }.foregroundStyle(Palette.muted)
                }
            }
            .toolbarBackground(Palette.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .presentationDetents([.height(230)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let t = title
        let id = sid
        Task {
            let ok = await app.renameSession(id, title: t)
            saving = false
            if ok { dismiss() }
        }
    }
}
