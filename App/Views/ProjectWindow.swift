import SwiftUI

extension FocusedValues {
    /// The project of the key window, for the menu commands.
    @Entry var projectSession: ProjectSession?
}

/// A project window's root: resolves the session for its URL (one per project) and
/// registers its NSWindow so a second window for the same project never stays open.
struct ProjectWindowRoot: View {
    let url: URL?
    @Environment(Workspace.self) private var workspace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .opening

    enum Phase {
        case opening
        case open(ProjectSession)
        case failed(String)
    }

    var body: some View {
        Group {
            switch phase {
            case .opening:
                ProgressView("Opening project…").frame(minWidth: 900, minHeight: 560)
            case .open(let session):
                ProjectWindow(session: session)
            case .failed(let message):
                ContentUnavailableView("Project unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
                    .frame(minWidth: 600, minHeight: 400)
            }
        }
        .background(WindowReader { window in
            guard let url else { return }
            workspace.attach(window, to: url)
        })
        .onAppear { if workspace.openWindow == nil { workspace.openWindow = openWindow } }
        .task(id: url) {
            guard let url else { phase = .failed("No project."); return }
            do {
                // The window may close while the project is still opening; then the
                // session is closed rather than left running without a window.
                if let session = try await workspace.session(forWindow: url, stillWanted: { !Task.isCancelled }) {
                    phase = .open(session)
                }
            } catch {
                phase = .failed(Workspace.openFailureMessage(error))
            }
        }
    }
}

struct ProjectWindow: View {
    @Bindable var session: ProjectSession
    @Environment(Workspace.self) private var workspace
    @State private var showParameters = false
    @State private var columns: NavigationSplitViewVisibility = .all
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ProjectSidebar(session: session)
                .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
        } content: {
            ContentColumn(session: session)
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            DetailColumn(session: session)
                // Zero minimums: the page scrolls inside; it must never make the window
                // content taller or wider than the window (a banner adds height above it).
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .background {
                    // Under the Result hero the glow continues beneath sidebar and inspector (26).
                    if session.section == .results { AmbientBackdrop().extendedBackground() } else { AmbientBackdrop() }
                }
                .safeAreaInset(edge: .top, spacing: 0) { StatusArea(session: session) }
                // Brief 008: what an agent is doing or waiting for. An overlay, never part of the
                // inset's layout: a banner there re-measured its text against the detail column's
                // width while the inspector animated, and that feedback stalled layout (brief 009).
                .overlay(alignment: .bottom) { AgentBanner(project: session.url) }
                
        }
        // The Evaluate inspector belongs to Recordings only; the preference is kept. Brief 009:
        // the live view does NOT collapse it. Collapsing the inspector as the stream started
        // ran a layout storm in AppKit's split-view animation and left the main actor wedged
        // (the 2026-11-26 crash); the column now stays and shows a note while live.
        .inspector(isPresented: Binding(get: { session.showInspector && session.section == .recordings },
                                        set: { shown in if session.section == .recordings { session.showInspector = shown } })) {
            Group {
                if showsLive { LiveInspectorNote() } else { EvaluateInspector(session: session) }
            }
            .inspectorColumnWidth(min: 250, ideal: 280, max: 400)
        }
        .navigationTitle(session.name)
        .navigationSubtitle(subtitle)
        .toolbar { ProjectToolbar(session: session, showParameters: $showParameters, showsLive: showsLive) }
        // Brief 011 item 13: the title never shows through the toolbar over scrolled content.
        .hardTopScrollEdge()
        // Decision #68: below 1200 pt the inspector starts hidden, never animated, never while live.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in adaptInspector(to: width) }
        .focusedSceneValue(\.projectSession, session)
        // Brief 007: "Show me" rings the control a step's anchor names, sheets included.
        .environment(session.spotlight)
        // Brief 004: New Recording… / Connect hardware. Escape and Close go through the
        // controller, so a board that never streamed is released.
        .sheet(isPresented: $session.showsConnectSheet, onDismiss: { session.connectSheetClosed() }) {
            if let live = session.live {
                ConnectSheet(model: live) { session.showsConnectSheet = false }
            }
        }
        // Brief 005: "New version…" of a protocol.
        .sheet(item: $session.protocolEditor) { editor in
            ProtocolEditorSheet(editor: editor, save: { await session.saveProtocolEditor() }, cancel: { session.protocolEditor = nil })
        }
        // Brief 006: Freeze for live use… and Replay…, through one sheet.
        .sheet(item: Bindable(session.frozen).sheet, onDismiss: { session.frozen.sheetClosed(); session.replaySheetClosed() }) { kind in
            switch kind {
            case .freeze:
                if let draft = session.frozen.freezeDraft {
                    FreezeSheet(session: session, draft: Binding(get: { session.frozen.freezeDraft ?? draft }, set: { session.frozen.updateFreezeDraft($0) }))
                }
            case .replay:
                if let draft = session.frozen.replayDraft {
                    ReplaySheet(session: session, draft: Binding(get: { session.frozen.replayDraft ?? draft }, set: { session.frozen.updateReplayDraft($0) }))
                }
            }
        }
        // Brief 007: the goal picker, once per project, never over the first-run intro or
        // another sheet, and not in Debug runs that drive the app (unless they ask).
        .sheet(isPresented: $session.showsGuidePicker, onDismiss: { if !session.guide.askedOnce { session.guideNotNow() } }) {
            GuidePickerSheet(current: session.guide.goal, choose: session.chooseGuideGoal, notNow: session.guideNotNow)
        }
        // Only the key window asks, and only once the intro has gone.
        .task(id: [workspace.welcomeFlow.isIntro, activeState == .key]) {
            guard !workspace.welcomeFlow.isIntro, activeState == .key, !LaunchArguments.suppressesGuidePicker else { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, !session.showsConnectSheet, session.protocolEditor == nil, session.frozen.sheet == nil else { return }
            session.askForGuideGoalIfNeeded()
        }
        .frame(minWidth: 1100, minHeight: 640)
    }

    private var showsLive: Bool { session.section == .recordings && session.liveShown && session.hasLiveRow }

    /// Below this window width the Evaluate inspector starts hidden (decision #68).
    static let inspectorAutoHideWidth: CGFloat = 1200
    @State private var autoHidInspector = false

    /// Collapses the inspector when the window gets narrow, and reopens it when it widens only
    /// if it was this that hid it. No animation, and never while the live view shows: an
    /// animated collapse during stream start wedged the main actor (brief 009).
    private func adaptInspector(to width: CGFloat) {
        guard !showsLive, width > 0 else { return }
        var t = Transaction()
        t.disablesAnimations = true
        if width < Self.inspectorAutoHideWidth, session.showInspector {
            withTransaction(t) { session.showInspector = false }
            autoHidInspector = true
        } else if width >= Self.inspectorAutoHideWidth, autoHidInspector {
            withTransaction(t) { session.showInspector = true }
            autoHidInspector = false
        }
    }

    private var subtitle: String {
        if showsLive, let live = session.live, let source = live.source {
            return AcquisitionStateModel.statusLine(live.state, source: source, recording: live.isRecording, reconnects: live.reconnects)
        }
        switch session.section {
        case .recordings: return session.selectedRecording.map { RecordingDetailModel.title(for: $0.manifest) } ?? "Recordings"
        case .results:
            if let id = session.selectedResultID, let meta = session.results.first(where: { $0.resultID == id }) {
                return "Result · \(Fmt.relativeDateTime(meta.createdAt))"
            }
            return "Results"
        default: return session.section.title
        }
    }
}

// MARK: Toolbar

/// Decision #65: only what the section can do. Recordings: Evaluate and Parameters…; a
/// selected result: Freeze for live use… and Export…; the inspector toggle on Recordings.
/// The live view's Record and Disconnect live in the live screen itself.
private struct ProjectToolbar: ToolbarContent {
    @Bindable var session: ProjectSession
    @Binding var showParameters: Bool
    let showsLive: Bool
    @Environment(Workspace.self) private var workspace

    var body: some ToolbarContent {
        if session.section == .recordings && !showsLive {
            ToolbarItem(placement: .primaryAction) {
                if session.isRunning {
                    Button { session.cancel() } label: { Label("Cancel", systemImage: "stop.fill") }
                        .labelStyle(.titleAndIcon)
                        .help(WindowCopy.cancelHelp)
                } else {
                    Button { session.evaluate() } label: { Label("Evaluate", systemImage: "play.fill") }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderedProminent)
                        .disabled(!session.canEvaluate)
                        .help(session.evaluateDisabledReason ?? WindowCopy.evaluateHelp)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Parameters…") { showParameters.toggle() }
                    .disabled(session.isRunning)
                    .help(session.isRunning ? WindowCopy.parametersDisabled : WindowCopy.parametersHelp)
                    .popover(isPresented: $showParameters, arrowEdge: .bottom) { ParametersPopover(session: session) }
            }
        }
        if session.section == .results && session.selectedResultID != nil {
            ToolbarItem(placement: .primaryAction) {
                Button(ReplayCopy.freezeButton) { if let stored = session.selectedResult { session.showFreeze(stored) } }
                    .disabled(session.selectedResult == nil)
                    .help(session.selectedResult == nil ? WindowCopy.resultLoading : ReplayCopy.freezeHelp)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { workspace.exportPanel(for: session) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .help(WindowCopy.exportHelp)
            }
        }
        if session.section == .recordings {
            FixedToolbarSpacer()
            ToolbarItem(placement: .primaryAction) {
                Button { session.showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .disabled(showsLive)
                    .help(showsLive ? WindowCopy.inspectorLive : session.showInspector ? WindowCopy.inspectorHide : WindowCopy.inspectorShow)
            }
        }
    }
}

// MARK: Sidebar

private struct ProjectSidebar: View {
    @Bindable var session: ProjectSession

    var body: some View {
        List(selection: Binding(get: { session.section }, set: { if let s = $0 { session.section = s } })) {
            Section("Project") {
                ForEach(SidebarSection.allCases) { section in
                    let n = count(section)
                    HStack(spacing: Theme.Space.s) {
                        Label(section.title, systemImage: section.symbol)
                            .symbolRenderingMode(.hierarchical)
                        Spacer(minLength: Theme.Space.xs)
                        if n > 0 { SidebarCount(count: n, selected: session.section == section) }
                    }
                    .tag(section)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if session.showsGuideCard, let progress = session.guideProgress {
                    GuideCard(progress: progress, disabledReason: progress.current.flatMap { session.guideDisabledReason($0.id) },
                              collapsed: session.guide.collapsed,
                              lastSkipped: session.lastSkippedGuideStep,
                              toggleCollapsed: session.toggleGuideCollapsed, hide: session.hideGuide,
                              changeGoal: session.presentGuidePicker, skip: session.skipGuideStep,
                              unskip: session.unskipGuideStep, showMe: session.showGuideTarget)
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.top, Theme.Space.xs)
                }
                status
            }
        }
        // "Step done: …" for VoiceOver as steps tick off.
        // Not on load or a goal change: only steps that tick off within the same goal.
        .onChange(of: session.showsGuideCard ? session.guideProgress?.doneIDs : nil, initial: true) {
            for step in session.guideStepsNewlyDone() { AccessibilityNotification.Announcement(GuideCopy.stepDone(step)).post() }
        }
    }

    /// Plain text on the sidebar: no glass on glass.
    private var status: some View {
        let status = statusLines
        return HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: status.symbol)
                .font(.callout)
                .foregroundStyle(status.recording ? Theme.danger : Theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.first).foregroundStyle(status.live ? Theme.textPrimary : Theme.textSecondary)
                Text(status.second).foregroundStyle(Theme.textSecondary)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, session.showsGuideCard ? Theme.Space.s : Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(status.accessibility)
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// The session state in words while a board is connected (brief 004), else replay mode.
    private var statusLines: (symbol: String, first: String, second: String, accessibility: String, live: Bool, recording: Bool) {
        if let live = session.live, let source = live.source, live.session != nil, live.state != .disconnected {
            let reconnects = live.reconnects
            let lines = AcquisitionStateModel.statusLines(live.state, source: source, recording: live.isRecording, reconnects: reconnects)
            return (AcquisitionStateModel.symbol(live.state, recording: live.isRecording), lines.state, lines.source,
                    AcquisitionStateModel.statusLine(live.state, source: source, recording: live.isRecording, reconnects: reconnects),
                    true, live.isRecording)
        }
        return ("cable.connector.slash", "No hardware connected", "Replay mode", SidebarSection.statusLine, false, false)
    }

    private func count(_ section: SidebarSection) -> Int {
        switch section {
        case .recordings: return session.recordings.count
        case .results: return session.results.count
        default: return 0
        }
    }
}

/// A count beside a sidebar row: full-contrast digits on a capsule that reads on the plain
/// sidebar and on the selected row (the system badge was secondary text on both).
private struct SidebarCount: View {
    let count: Int
    let selected: Bool

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(selected ? Color.white.opacity(0.22) : Theme.surface2, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: selected ? 0 : 1))
    }
}

// MARK: Content column

private struct ContentColumn: View {
    @Bindable var session: ProjectSession

    var body: some View {
        switch session.section {
        case .recordings:
            if session.recordings.isEmpty && !session.hasLiveRow {
                ContentUnavailableView {
                    Label("No Recordings", systemImage: "waveform")
                } description: {
                    Text(session.loadError ?? LiveScreenModel.emptyRecordings).foregroundStyle(Theme.textSecondary)
                } actions: {
                    Button(LiveScreenModel.newRecording) { session.showConnectSheet() }
                        .help(LiveScreenModel.newRecordingHelp)
                }
            } else {
                List(selection: recordingSelection) {
                    if session.hasLiveRow, let live = session.live, let source = live.source {
                        Section(LiveScreenModel.rowTitle) {
                            LiveRow(live: live, source: source).tag(LiveScreenModel.rowID)
                        }
                    }
                    Section(SidebarSection.recordings.title) {
                        ForEach(session.recordings, id: \.id) { handle in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RecordingDetailModel.title(for: handle.manifest))
                                Text(RecordingDetailModel.summary(for: handle.manifest)).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.vertical, 2)
                            .tag(handle.id)
                            .contextMenu {
                                Button("Evaluate") { session.selectedRecordingID = handle.id; session.liveShown = false; session.evaluate() }
                                    .disabled(session.isRunning)
                                Button(ReplayCopy.replayButton) { session.showReplay(recording: handle.id) }
                                    .disabled(session.frozen.models.isEmpty || session.frozen.runner.isBusy || session.isLiveRunning)
                            }
                        }
                    }
                }
                .guideAnchor(.recordingList)
            }
        case .protocols:
            ProtocolsList(session: session).guideAnchor(.protocolList)
        case .liveTest:
            LiveRunsList(session: session)
        case .pipelines:
            PipelinesList(session: session)
        case .results:
            if session.results.isEmpty {
                ContentUnavailableView {
                    Label("No Results", systemImage: SidebarSection.results.symbol)
                } description: {
                    Text("Select a recording and choose Evaluate (⌘R).").foregroundStyle(Theme.textSecondary)
                }
            } else {
                // Originals with their reruns as children, expanded unless the user folds
                // them, so a new reproduction is visible as soon as it is selected.
                List(selection: Binding(get: { session.selectedResultID }, set: { session.userSelectedResult($0) })) {
                    ForEach(session.resultTree) { node in
                        if let children = node.children {
                            DisclosureGroup(isExpanded: expanded(node.id)) {
                                ForEach(children) { ResultRow(node: $0, results: session.results, recordingTitle: nil).tag($0.id) }
                            } label: {
                                ResultRow(node: node, results: session.results, recordingTitle: recordingTitle(node)).tag(node.id)
                            }
                        } else {
                            ResultRow(node: node, results: session.results, recordingTitle: recordingTitle(node)).tag(node.id)
                        }
                    }
                }
            }
        }
    }
}

extension ContentColumn {
    /// The Live row (a sentinel tag) and the recordings share one selection.
    var recordingSelection: Binding<UUID?> {
        Binding(get: { session.liveShown && session.hasLiveRow ? LiveScreenModel.rowID : session.selectedRecordingID },
                set: { id in
                    if id == LiveScreenModel.rowID { session.liveShown = true } else { session.liveShown = false; session.selectedRecordingID = id }
                })
    }

    /// An original result names its recording, so results from several recordings tell apart;
    /// reproductions sit under their original and don't repeat it.
    func recordingTitle(_ node: ResultNode) -> String? {
        session.recordings.first { $0.id == node.meta.recordingID }.map { RecordingDetailModel.title(for: $0.manifest) }
    }

    func expanded(_ id: UUID) -> Binding<Bool> {
        Binding(get: { !session.collapsedResults.contains(id) },
                set: { if $0 { session.collapsedResults.remove(id) } else { session.collapsedResults.insert(id) } })
    }
}

/// The Recordings list's Live row: the source and the state in words.
private struct LiveRow: View {
    let live: ConnectController
    let source: ConnectSource

    var body: some View {
        let lines = AcquisitionStateModel.statusLines(live.state, source: source, recording: live.isRecording,
                                                      reconnects: live.reconnects)
        HStack(spacing: Theme.Space.s) {
            Image(systemName: AcquisitionStateModel.symbol(live.state, recording: live.isRecording))
                .foregroundStyle(live.isRecording ? Theme.danger : Theme.accentInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title).lineLimit(1)
                Text(lines.state).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct ResultRow: View {
    let node: ResultNode
    let results: [ResultMeta]
    let recordingTitle: String?

    var body: some View {
        let when = Fmt.relativeDateTime(node.meta.createdAt)
        HStack(spacing: 6) {
            if node.isReproduction {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Theme.textSecondary)
            } else if node.diverged {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            }
            VStack(alignment: .leading, spacing: 1) {
                let original = !node.isReproduction && !node.diverged
                // Two lines for a recording's name, so a Demo's date-time title isn't cut off.
                Text(node.isReproduction ? "Reproduction" : node.diverged ? "Differs from original" : recordingTitle ?? when)
                    .lineLimit(original && recordingTitle != nil ? 2 : 1)
                Text(!original ? when : recordingTitle == nil ? "Seed \(node.meta.seed)" : "\(when) · Seed \(node.meta.seed)")
                    .font(.caption).foregroundStyle(Theme.textSecondary).monospacedDigit().lineLimit(1)
            }
            .padding(.vertical, 2)
        }
        .help(fullDescription)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fullDescription)
    }

    private var fullDescription: String {
        let time = Fmt.relativeDateTime(node.meta.createdAt)
        if node.isReproduction { return "Reproduction of \(originalTime), run \(time)" }
        if node.diverged { return "Differs from the \(originalTime) original, run \(time)" }
        let result = "Result of \(time), seed \(node.meta.seed)"
        return recordingTitle.map { "\($0). \(result)" } ?? result
    }

    private var originalTime: String {
        let id = node.meta.reproductionOf ?? node.meta.divergedFrom
        return results.first { $0.resultID == id }.map { Fmt.relativeDateTime($0.createdAt) } ?? "original"
    }
}

/// Frozen models (brief 006), then the two recipes, read-only, described by the worker.
private struct PipelinesList: View {
    let session: ProjectSession

    var body: some View {
        List(selection: Bindable(session.frozen).selectedModelID) {
            FrozenModelRows(session: session)
            Section(ReplayCopy.recipesSection) {
                switch session.defaults {
                case .loading:
                    ProgressView("Asking the analysis worker…").selectionDisabled()
                case .unavailable(let why):
                    Label("The analysis worker did not describe its recipes. \(why)", systemImage: "exclamationmark.octagon")
                        .foregroundStyle(Theme.textSecondary).selectionDisabled()
                case .loaded:
                    ForEach(session.recipes) { RecipeRow(recipe: $0).selectionDisabled() }
                }
            }
        }
    }
}

private struct RecipeRow: View {
    let recipe: EvaluationDefaults.Recipe

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(recipe.name).font(Theme.Fonts.sectionHeader)
                Text(recipe.role).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            ForEach(recipe.steps, id: \.self) { step in
                Label {
                    Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.vertical, Theme.Space.s)
        // Decision #63: the stored recipe id stays one hover away.
        .help("Recipe id: \(recipe.id)")
        .accessibilityElement(children: .combine)
    }
}

// MARK: Detail column

private struct DetailColumn: View {
    let session: ProjectSession

    var body: some View {
        switch session.section {
        case .recordings:
            if session.liveShown, session.hasLiveRow, let live = session.live {
                AcquisitionView(session: session, live: live)
            } else if let handle = session.selectedRecording {
                RecordingDetailView(model: RecordingDetailModel(manifest: handle.manifest, events: session.eventsByRecording[handle.id] ?? []),
                                    info: ExampleInfo(manifest: handle.manifest), session: session,
                                    tab: Binding(get: { session.recordingTab }, set: { session.recordingTab = $0 }))
                    .id(handle.id)
            } else {
                Placeholder(title: "No Recording Selected", symbol: "waveform", text: nil)
            }
        case .results:
            if let stored = session.selectedResult {
                ResultDetailView(session: session, stored: stored).id(stored.meta.resultID)
            } else if let error = session.selectedResultError {
                Placeholder(title: "Result unreadable", symbol: "exclamationmark.triangle", text: error)
            } else if session.selectedResultID != nil {
                ProgressView()
            } else {
                Placeholder(title: "No Result Selected", symbol: SidebarSection.results.symbol, text: nil)
            }
        case .pipelines:
            // The frozen model's detail by default: the selection, else the newest model.
            if let model = session.frozen.selectedModel ?? session.frozen.models.last {
                FrozenModelDetailView(session: session, model: model).id(model.modelID)
            } else {
                ContentUnavailableView {
                    Label(WindowCopy.noModelsTitle, systemImage: SidebarSection.pipelines.symbol).foregroundStyle(Theme.textSecondary)
                } description: {
                    Text(WindowCopy.noModelsText).foregroundStyle(Theme.textSecondary)
                } actions: {
                    Button(WindowCopy.showResults) { session.section = .results }
                        .disabled(session.results.isEmpty)
                        .help(session.results.isEmpty ? "No results yet. Evaluate a recording first." : "")
                }
            }
        case .protocols:
            if let r = session.selectedProtocol, let list = session.protocolList {
                ProtocolDetailView(model: ProtocolDetailModel(r, list: list, usage: session.protocolUsage, windowEndMs: session.evaluationWindowEndMs)) {
                    session.newProtocolVersion(of: r)
                }
                .id(r.protocolID)
            } else {
                Placeholder(title: ProtocolCopy.noSelection, symbol: SidebarSection.protocols.symbol, text: nil)
            }
        case .liveTest:
            LiveTestDetail(session: session)
        }
    }
}

/// `ContentUnavailableView` with full-opacity secondary text (finding 11).
private struct Placeholder: View {
    let title: String
    let symbol: String
    let text: String?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol).foregroundStyle(Theme.textSecondary)
        } description: {
            if let text { Text(text).foregroundStyle(Theme.textSecondary) }
        }
    }
}

// MARK: Status: error banner > progress > notice

private struct StatusArea: View {
    let session: ProjectSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasContent: Bool {
        session.banner != nil || session.progress != nil || session.notice.map { !Self.shownOnPage($0, session: session) } == true
    }

    /// Decision #66: a reproduction (or a divergence) is named by the result's own chip,
    /// so the toast doesn't repeat it while that result is on screen.
    static func shownOnPage(_ notice: ProjectSession.Notice, session: ProjectSession) -> Bool {
        switch notice {
        case .reproduced, .diverged: return session.section == .results && session.selectedResultID != nil
        default: return false
        }
    }

    var body: some View {
        Group {
            if let banner = session.banner {
                ErrorBanner(banner: banner, retry: { session.retry() })
            } else if let p = session.progress {
                ProgressPanel(progress: p) { session.cancel() }
                    .transition(.opacity.combined(with: .offset(y: -8)))
            } else if let notice = session.notice, !Self.shownOnPage(notice, session: session) {
                NoticeView(notice: notice, text: session.noticeText(notice), dismiss: session.dismissNotice)
                    .transition(.opacity.combined(with: .offset(y: -8)))
            }
        }
        // A modest ideal width (narrower than the detail column at the 1100 pt minimum with
        // the inspector open): the panel never asks the split view for more width, and its
        // text is measured at a real width (an ideal of 0 measured one word per line, and
        // that height pushed the window content past the window).
        .frame(minWidth: 0, idealWidth: 300, maxWidth: 680)
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.m)
        // Its own slot: the page title below starts after a clear gap (brief 011 item 7).
        .padding(.bottom, hasContent ? Theme.Space.s : 0)
        .animation(Theme.motion(reduceMotion: reduceMotion), value: session.progress == nil)
        .animation(Theme.motion(reduceMotion: reduceMotion), value: session.notice)
    }
}

private struct ProgressPanel: View {
    let progress: ProgressDisplay
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            // Every stage is named, done / current / pending told apart by the mark's shape:
            // one row when it fits, otherwise two rows of two.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.m) {
                    ForEach(ProgressDisplay.stages.indices, id: \.self) { stageLabel($0) }
                }
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.xs) {
                    GridRow { stageLabel(0); stageLabel(1) }
                    GridRow { stageLabel(2); stageLabel(3) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(progress.accessibilityValue)
            HStack(spacing: Theme.Space.m) {
                ProgressView(value: progress.fraction, total: 1)
                    .progressViewStyle(TrackProgressStyle())
                    .accessibilityLabel("Evaluation progress")
                    .accessibilityValue(progress.accessibilityValue)
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(".", modifiers: .command)
            }
            Text(progress.detail)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .id(progress.detail)
                .transition(.opacity)
                .animation(Theme.motion(reduceMotion: reduceMotion), value: progress.detail)
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.l)
        .glassSurface(cornerRadius: Theme.Radius.hero)
    }

    private func stageLabel(_ i: Int) -> some View {
        let mark = progress.mark(for: i)
        return HStack(spacing: Theme.Space.xs) {
            Image(systemName: mark.symbol).accessibilityHidden(true)
            Text(ProgressDisplay.stages[i]).fontWeight(mark == .current ? .semibold : .regular).lineLimit(1)
        }
        .font(.callout)
        .foregroundStyle(mark == .pending ? Theme.textSecondary : Theme.textPrimary)
        .fixedSize()
    }
}

/// A 6 pt determinate track in accentInk (§2.5): the system linear style has a fixed
/// thickness and animates toward each value, so a fast run read as nearly empty.
struct TrackProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface2)
                Capsule().fill(Theme.accentInk)
                    .frame(width: geo.size.width * CGFloat(min(max(configuration.fractionCompleted ?? 0, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

/// Solid, never glass, never auto-dismissed (§2.5). Also the Quality tab's failure state.
struct ErrorBanner: View {
    let title: String
    let message: String
    let details: String
    /// Nil hides Retry: a refusal would fail the same way.
    let retry: (() -> Void)?
    @State private var showDetails = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(alignment: .center, spacing: Theme.Space.s) {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(Theme.danger)
                    Text(title).font(.headline).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    if let retry {
                        Button(action: retry) { Label("Retry", systemImage: "arrow.clockwise") }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accentFill)
                            .controlSize(.large)
                            .help("Start a fresh analysis worker and try again")
                    }
                }
                // No fixedSize here or in anything else in this inset: a fixed-size text is
                // measured at its ideal width and its height pushed the window content past
                // the window (the whole window shifted up under an error banner).
                Text(message).font(.callout).foregroundStyle(Theme.textPrimary)
                // A plain toggle: the details exist only while shown, so the collapsed
                // banner is exactly as tall as its text.
                Button {
                    showDetails.toggle()
                } label: {
                    Label(showDetails ? "Hide details" : "Show details", systemImage: showDetails ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless)
                .accessibilityValue(showDetails ? "Expanded" : "Collapsed")
                if showDetails {
                    ScrollView {
                        Text(details)
                            .font(Theme.Fonts.monoCaption)
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Theme.Space.s)
                    }
                    .frame(height: 120)
                    .background(Theme.surface2, in: .rect(cornerRadius: Theme.Radius.control))
                }
        }
        .font(.callout)
        .padding(Theme.Space.l)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Theme.surface1)
                shape.fill(Theme.danger.opacity(0.12))
            }
        }
        // The 4 pt leading danger bar, sized by the banner rather than sizing it.
        .overlay(alignment: .leading) { Rectangle().fill(Theme.danger).frame(width: 4) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.danger, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

}

extension ErrorBanner {
    init(banner: ProjectSession.Banner, retry: @escaping () -> Void) {
        let isUnavailable = if case .analysisUnavailable = banner { true } else { false }
        self.init(title: Self.title(banner), message: Self.message(banner), details: Self.details(banner), retry: isUnavailable ? retry : nil)
    }

    private static func title(_ banner: ProjectSession.Banner) -> String {
        switch banner {
        case .analysisUnavailable: return WindowCopy.analysisUnavailableTitle
        case .failed: return WindowCopy.evaluationFailedTitle
        }
    }

    private static func message(_ banner: ProjectSession.Banner) -> String {
        switch banner {
        case .analysisUnavailable: return WindowCopy.analysisUnavailableMessage
        case .failed: return WindowCopy.evaluationFailedMessage
        }
    }

    private static func details(_ banner: ProjectSession.Banner) -> String {
        switch banner {
        case .analysisUnavailable(let d), .failed(let d): return d
        }
    }
}

private struct NoticeView: View {
    let notice: ProjectSession.Notice
    let text: String
    let dismiss: () -> Void

    var body: some View {
        if notice.isPersistent {
            HStack(spacing: Theme.Space.s) {
                StatusChip(kind: .warning, text: text)
                finderButton
                dismissButton
            }
        } else {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                Text(text).font(.callout).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: Theme.Space.s)
                finderButton
                dismissButton
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.m)
            .glassSurface(cornerRadius: Theme.Radius.hero)
        }
    }

    @ViewBuilder private var finderButton: some View {
        if case .exported(let url, _, _) = notice {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(.bordered)
        }
    }

    private var dismissButton: some View {
        Button { dismiss() } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
    }

    private var symbol: String {
        switch notice {
        case .saved, .exported, .frozen: return "checkmark.circle.fill"
        case .reproduced: return "arrow.triangle.2.circlepath"
        case .diverged, .exportFailed, .liveRunNotSaved: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    private var tint: Color {
        switch notice {
        case .cancelled: return Theme.textSecondary
        case .diverged, .exportFailed, .liveRunNotSaved: return Theme.warning
        default: return Theme.positive
        }
    }
}

// MARK: Parameters

/// Overrides for one evaluation. Empty fields use the worker's defaults, shown beside each
/// field; none of these numbers originate in the app. Values are live (no Apply).
struct ParametersPopover: View {
    @Bindable var session: ProjectSession

    var body: some View {
        let d = session.workerDefaults?.params
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            // No "?" popover inside this popover: a caption, and the topic inline on request.
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(HelpTopic.evaluationParameters.title).font(Theme.Fonts.sectionHeader).accessibilityAddTraits(.isHeader)
                Text(HelpCopy.parametersCaption).font(.caption).foregroundStyle(Theme.textSecondary)
                DisclosureGroup(HelpCopy.aboutTheseSettings) {
                    Text(HelpTopic.evaluationParameters.text).font(.caption).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
            switch session.defaults {
            case .loading:
                StatusChip(kind: .info, text: "Loading defaults from the analysis worker…")
            case .unavailable:
                StatusChip(kind: .warning, text: "The analysis worker is not running, so its defaults are unknown. The values an evaluation uses are always stored with its result.")
            case .loaded: EmptyView()
            }
            field("Seed", help: ParametersCopy.seed, default: d.map { "\($0.seed)" }) {
                TextField("Seed", value: $session.parameters.seed, format: .number.grouping(.never), prompt: Text(d.map { "\($0.seed)" } ?? ""))
            }
            field("CSP components", help: "More components capture more variance patterns but overfit sooner on few trials.", default: d.map { "\($0.csp_components)" }) {
                TextField("CSP components", value: $session.parameters.cspComponents, format: .number.grouping(.never), prompt: Text(d.map { "\($0.csp_components)" } ?? ""))
            }
            field("Window offset (s)", help: "When after the cue the analysis window starts. Earlier risks cue-onset artefacts.", default: d.map { "\($0.window.offset_s)" }) {
                TextField("Window offset", value: $session.parameters.windowOffsetSeconds, format: .number, prompt: Text(d.map { "\($0.window.offset_s)" } ?? ""))
            }
            field("Window length (s)", help: "Longer windows average more noise out but dilute short-lived changes.", default: d.map { "\($0.window.length_s)" }) {
                TextField("Window length", value: $session.parameters.windowLengthSeconds, format: .number, prompt: Text(d.map { "\($0.window.length_s)" } ?? ""))
            }
            HStack {
                Spacer()
                Button("Reset") { session.parameters = .init() }
                    .buttonStyle(.bordered)
                    .disabled(session.parameters == .init())
            }
        }
        .padding(Theme.Space.cardPadding)
        .frame(width: 380)
    }

    private func field<F: View>(_ label: String, help: String, default value: String?, @ViewBuilder input: () -> F) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(label).font(.callout.weight(.semibold))
            HStack(spacing: Theme.Space.s) {
                input().textFieldStyle(.roundedBorder).labelsHidden()
                Text(value.map { "Default \($0)" } ?? "Default unknown")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            Text(help).font(.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum ParametersCopy {
    /// Decision #10.
    static let seed = "Chooses the held-out runs and the bootstrap draws. The same seed gives the same split."
}


/// The inspector's content while the live view is shown (brief 009): Evaluate works on a
/// saved recording, so the column says so instead of collapsing.
private struct LiveInspectorNote: View {
    var body: some View {
        // In a scroll view: the inspector's height must never depend on its text. Measured at a
        // narrow width, wrapping text asked for ~1400 pt; the split view grew past the window and
        // clipped the top of every column (brief 009).
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(LiveScreenModel.inspectorNoteTitle).font(Theme.Fonts.sectionHeader).foregroundStyle(Theme.textPrimary)
                Text(LiveScreenModel.inspectorNote).font(.callout).foregroundStyle(Theme.textSecondary)
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}
