import SwiftUI

private enum TodoFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case done
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All"
        case .active: return "Active"
        case .done: return "Done"
        }
    }
}

struct NotchOverlayView: View {
    @ObservedObject var viewState: NotchViewState
    @ObservedObject var usageMonitor: UsageMonitor
    @ObservedObject var nowPlaying: NowPlayingService
    @ObservedObject var captions: CaptionAndLyricsService
    @ObservedObject var terminal: QuickTerminalService
    @ObservedObject var todoStore: TodoStore
    let onOpenSettings: () -> Void
    let onRequestKeyFocus: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var terminalFieldFocused: Bool
    @FocusState private var todoFieldFocused: Bool
    @FocusState private var accountEmailFieldFocused: Bool
    @State private var pulseActive = false
    @State private var showFullCaptions = false
    @State private var showAccountDrawer = false
    @State private var showAddAccountForm = false
    @State private var newAccountEmail = ""
    @State private var newAccountLabel = ""
    @State private var newTodoTitle = ""
    @State private var todoFilter: TodoFilter = .all

    private var activeSnapshot: ProviderSnapshot {
        usageMonitor.snapshots[usageMonitor.activeProvider]
            ?? ProviderSnapshot(provider: usageMonitor.activeProvider)
    }

    private var selectedProviderSnapshot: ProviderSnapshot {
        let kind = viewState.selectedTab.providerKind ?? usageMonitor.activeProvider
        return usageMonitor.snapshots[kind] ?? ProviderSnapshot(provider: kind)
    }

    private var isLowAntigravityQuota: Bool {
        guard let minRemaining = usageMonitor.snapshots[.antigravity]?.minimumRemainingQuotaPercent else {
            return false
        }
        return minRemaining <= 15.0
    }

    private var heroAccentColor: Color {
        if nowPlaying.state.hasActiveMedia {
            return nowPlaying.state.dominantColor
        }
        return activeSnapshot.provider.accentColor
    }

    private var allRecentSessions: [SessionSnapshot] {
        var collected: [SessionSnapshot] = []
        for kind in [AIProviderKind.antigravity, .claude, .codex] {
            if let sessions = usageMonitor.snapshots[kind]?.sessions {
                collected.append(contentsOf: sessions)
            }
        }
        return collected.sorted { lhs, rhs in
            if lhs.activityState.isActive != rhs.activityState.isActive {
                return lhs.activityState.isActive
            }
            if lhs.isLive != rhs.isLive {
                return lhs.isLive
            }
            return (lhs.lastUpdated ?? .distantPast) > (rhs.lastUpdated ?? .distantPast)
        }
    }

    var body: some View {
        let flush = viewState.isFlushTop
        let expanded = viewState.isExpanded
        let autoHide = viewState.autoHideNotch
        let mediaActive = nowPlaying.state.hasActiveMedia
        let baseCompactWidth = mediaActive
            ? NotchGeometry.compactMediaPillSize.width
            : NotchGeometry.compactPillSize.width
        let peekWidthDelta: CGFloat = (!autoHide && !expanded && viewState.isHovering) ? 16 : 0
        let peekHeightDelta: CGFloat = (!autoHide && !expanded && viewState.isHovering) ? 3 : 0
        let compactWidth = baseCompactWidth + peekWidthDelta
        let compactHeight = NotchGeometry.compactPillSize.height + peekHeightDelta

        let targetWidth: CGFloat = expanded
            ? NotchGeometry.expandedCardSize.width
            : (autoHide ? 240 : compactWidth)
        let targetHeight: CGFloat = expanded
            ? NotchGeometry.expandedCardSize.height
            : (autoHide ? 2 : compactHeight)

        let morphProgress: CGFloat = expanded ? 1.0 : 0.0
        let fillShape = MorphingNotchShape(progress: morphProgress, isFlush: flush)
        let borderShape = MorphingNotchBorderShape(progress: morphProgress, isFlush: flush)
        let expandSpring: Animation = reduceMotion
            ? .easeInOut(duration: 0.16)
            : (expanded
               ? .spring(response: 0.36, dampingFraction: 0.88)
               : .spring(response: 0.28, dampingFraction: 0.96))
        let hoverSpring: Animation = reduceMotion
            ? .easeInOut(duration: 0.10)
            : .spring(response: 0.20, dampingFraction: 0.88)

        let notchBodyOpacity: Double = (autoHide && !expanded) ? 0.0 : 1.0
        let topBezelOpacity: Double = (viewState.showTopBezelCap && flush)
            ? (expanded ? 1.0 : (autoHide ? 0.0 : 0.85))
            : 0.0

        ZStack(alignment: .top) {
            // Full-width thin black top bezel cap + curved screen corners (non-blocking)
            TopBezelFrameShape(barThickness: 3.0, cornerRadius: 14.0)
                .fill(Color.black)
                .frame(maxWidth: .infinity, maxHeight: 24)
                .opacity(topBezelOpacity)
                .allowsHitTesting(false)
                .animation(expandSpring, value: expanded)

            // Center solid-obsidian morphing notch (all controls unified inside)
            VStack(spacing: 0) {
                Spacer().frame(height: viewState.topOffset)

                ZStack(alignment: .top) {
                    Color.black
                        .overlay(
                            RadialGradient(
                                colors: [
                                    heroAccentColor.opacity(expanded ? 0.14 : 0.10),
                                    Color.clear
                                ],
                                center: .top,
                                startRadius: 4,
                                endRadius: expanded ? 320 : 140
                            )
                        )

                    if !autoHide {
                        compactContent(horizontalPadding: flush ? 24 : 14)
                            .frame(width: compactWidth, height: compactHeight)
                            .opacity(expanded ? 0 : 1)
                            .allowsHitTesting(!expanded)
                    }

                    expandedUnifiedContent(horizontalPadding: flush ? 30 : 18)
                        .frame(
                            width: NotchGeometry.expandedCardSize.width,
                            height: NotchGeometry.expandedCardSize.height
                        )
                        .offset(y: (!reduceMotion && !expanded) ? -12 : 0)
                        .opacity(expanded ? 1 : 0)
                        .allowsHitTesting(expanded)
                }
                .frame(width: targetWidth, height: targetHeight, alignment: .top)
                .clipShape(fillShape)
                .overlay(
                    borderShape.stroke(
                        LinearGradient(
                            colors: [
                                flush ? Color.white.opacity(0.03) : heroAccentColor.opacity(expanded ? 0.35 : 0.22),
                                Color.white.opacity(expanded ? 0.14 : 0.10),
                                Color.white.opacity(expanded ? 0.20 : 0.14)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round)
                    )
                )
                .shadow(
                    color: Color.black.opacity(expanded ? 0.50 : 0.26),
                    radius: expanded ? 18 : 7,
                    y: expanded ? 6 : 3
                )
                .opacity(notchBodyOpacity)
                .contentShape(fillShape)
                .allowsHitTesting(expanded || !autoHide)
                .onTapGesture {
                    guard !autoHide || expanded else { return }
                    guard viewState.selectedTab != .terminal && viewState.selectedTab != .todo else { return }
                    withAnimation(expandSpring) {
                        if viewState.isExpanded {
                            viewState.isPinned.toggle()
                            if !viewState.isPinned {
                                viewState.isExpanded = false
                            }
                        } else {
                            viewState.isExpanded = true
                            viewState.isPinned = true
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(expandSpring, value: expanded)
            .animation(hoverSpring, value: viewState.isHovering)
            .animation(.spring(response: 0.30, dampingFraction: 0.88), value: mediaActive)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.all)
        .onChange(of: terminalFieldFocused) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: todoFieldFocused) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: newTodoTitle) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: terminal.commandInput) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: terminal.isRunning) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: accountEmailFieldFocused) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: newAccountEmail) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: newAccountLabel) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: showAddAccountForm) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: showAccountDrawer) { _, _ in
            syncAutoCollapseLock()
        }
        .onChange(of: viewState.selectedTab) { _, newTab in
            if newTab != .todo {
                todoFieldFocused = false
            }
            if newTab != .terminal {
                terminalFieldFocused = false
            }
            if newTab != .antigravity {
                accountEmailFieldFocused = false
                showAddAccountForm = false
                showAccountDrawer = false
            }
            if newTab != .todo && newTab != .terminal && newTab != .antigravity {
                onRequestKeyFocus(false)
            }
            syncAutoCollapseLock()
        }
        .onChange(of: expanded) { _, isNowExpanded in
            if !isNowExpanded {
                terminalFieldFocused = false
                todoFieldFocused = false
                accountEmailFieldFocused = false
                showAddAccountForm = false
                showAccountDrawer = false
                viewState.isTerminalInputFocused = false
                onRequestKeyFocus(false)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulseActive = true
            }
        }
    }

    // MARK: - Compact Pill (Non-AutoHide Mode)

    @ViewBuilder
    private func compactContent(horizontalPadding: CGFloat) -> some View {
        let media = nowPlaying.state
        let sessionCount = activeSnapshot.sessions.count

        HStack(spacing: 8) {
            if media.hasActiveMedia {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let artwork = media.artwork {
                            Image(nsImage: artwork)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(media.dominantColor.opacity(0.28))
                                .overlay(
                                    Image(systemName: "music.note")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(media.dominantColor)
                                )
                        }
                    }
                    .frame(width: 21, height: 21)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                    if let sourceIcon = media.sourceAppIcon {
                        Image(nsImage: sourceIcon)
                            .resizable()
                            .frame(width: 10, height: 10)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                            .offset(x: 2, y: 2)
                    }
                }
            } else {
                ZStack {
                    Circle()
                        .fill(activeSnapshot.provider.accentColor.opacity(0.22))
                        .frame(width: 20, height: 20)
                    Image(systemName: activeSnapshot.provider.symbolName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(activeSnapshot.provider.accentColor)
                }
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor(for: activeSnapshot))
                    .frame(width: 6, height: 6)
                    .scaleEffect(activeSnapshot.activityState.isActive && pulseActive ? 1.35 : 1.0)

                Text("\(activeSnapshot.provider.shortName) · \(activeSnapshot.shortModelLabel)")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)

                if sessionCount > 1 {
                    Text("+\(sessionCount - 1)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(activeSnapshot.provider.accentColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(activeSnapshot.provider.accentColor.opacity(0.20), in: Capsule())
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if isLowAntigravityQuota {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.amberWarning)
                }

                if media.hasActiveMedia {
                    if nowPlaying.items.count > 1 {
                        Text("×\(nowPlaying.items.count)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(media.dominantColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(media.dominantColor.opacity(0.20), in: Capsule())
                    }
                    AnimatedEqualizerBars(isPlaying: media.isPlaying, color: media.dominantColor)
                }

                if let pct = activeSnapshot.primaryDisplayGaugePercent {
                    CompactRingGauge(
                        percent: pct,
                        color: isLowAntigravityQuota && activeSnapshot.provider == .antigravity
                            ? .amberWarning
                            : activeSnapshot.provider.accentColor,
                        showLabel: !media.hasActiveMedia
                    )
                } else if !media.hasActiveMedia {
                    Text(activeSnapshot.activityState.displayLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxHeight: .infinity)
    }

    // MARK: - Unified Expanded Content (Single Integrated Header + Body + Footer)

    @ViewBuilder
    private func expandedUnifiedContent(horizontalPadding: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Integrated single top header bar
            HStack(spacing: 4) {
                ForEach(NotchTab.allCases) { tab in
                    headerTabButton(tab)
                }

                Spacer(minLength: 4)

                Button {
                    usageMonitor.refreshNow()
                    nowPlaying.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .help("Refresh telemetry")

                Button {
                    viewState.isPinned.toggle()
                } label: {
                    Image(systemName: viewState.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(viewState.isPinned ? heroAccentColor : .white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(
                            viewState.isPinned ? heroAccentColor.opacity(0.22) : Color.white.opacity(0.08),
                            in: Circle()
                        )
                }
                .buttonStyle(TactileButtonStyle())
                .help(viewState.isPinned ? "Unpin notch" : "Pin notch open")

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .help("Open macdown settings")
            }

            Divider().overlay(Color.white.opacity(0.09))

            // Active Tab Body
            Group {
                switch viewState.selectedTab {
                case .nook:
                    nookUnifiedContent
                case .todo:
                    todoTabContent
                case .terminal:
                    terminalTabContent
                case .apps:
                    appsTabContent
                case .antigravity, .claude, .codex:
                    providerDetailContent(selectedProviderSnapshot)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footerStrip
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, viewState.hasHardwareNotch ? 28 : 14)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func headerTabButton(_ tab: NotchTab) -> some View {
        let isSelected = viewState.selectedTab == tab
        let kind = tab.providerKind
        let snap = kind.flatMap { usageMonitor.snapshots[$0] }
        let agyCount = tab == .antigravity ? (usageMonitor.snapshots[.antigravity]?.sessions.count ?? 0) : 0
        let mediaCount = tab == .nook ? nowPlaying.items.count : 0
        let todoCount = tab == .todo ? todoStore.activeCount : 0

        let titleText: String = {
            if tab == .nook && nowPlaying.state.hasActiveMedia && !nowPlaying.state.sourceAppName.isEmpty {
                return mediaCount > 1
                    ? "\(nowPlaying.state.sourceAppName)·\(mediaCount)"
                    : nowPlaying.state.sourceAppName
            }
            if agyCount > 1 {
                return "\(tab.title)·\(agyCount)"
            }
            if todoCount > 0 {
                return "\(tab.title)·\(todoCount)"
            }
            return tab.title
        }()

        let accent: Color = {
            if tab == .nook { return heroAccentColor }
            if tab == .todo { return Color(red: 1.0, green: 0.76, blue: 0.28) }
            if tab == .terminal { return Color(red: 0.25, green: 0.88, blue: 0.58) }
            return kind?.accentColor ?? .purple
        }()

        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                viewState.selectedTab = tab
            }
            if tab == .terminal {
                onRequestKeyFocus(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    terminalFieldFocused = true
                }
            } else if tab == .todo {
                onRequestKeyFocus(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    todoFieldFocused = true
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let snap {
                    Circle()
                        .fill(statusDotColor(for: snap))
                        .frame(width: 5, height: 5)
                } else {
                    Image(systemName: tab == .nook && !nowPlaying.state.hasActiveMedia ? "rectangle.topthird.inset.filled" : tab.symbolName)
                        .font(.system(size: 9.5, weight: .semibold))
                }

                Text(titleText)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .rounded).monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(isSelected ? accent.opacity(0.24) : Color.white.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? accent.opacity(0.55) : .clear, lineWidth: 0.8)
            )
        }
        .buttonStyle(TactileButtonStyle())
    }

    // MARK: - Nook Unified Tab (Media Left | Usage Limits + Sessions Right, or Full-Stage Lyrics)

    @ViewBuilder
    private var nookUnifiedContent: some View {
        if showFullCaptions && nowPlaying.state.hasActiveMedia {
            fullStageLyricsView(media: nowPlaying.state)
                .transition(.opacity)
        } else {
            HStack(alignment: .top, spacing: 10) {
                mediaPlayerCard
                    .frame(width: 262)

                VStack(spacing: 8) {
                    limitsOverviewCard
                    sessionsGlanceCard
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var limitsOverviewCard: some View {
        let agy = usageMonitor.snapshots[.antigravity]
        let claude = usageMonitor.snapshots[.claude]
        let codex = usageMonitor.snapshots[.codex]
        let agyGeminiQuotas = (agy?.quotas ?? []).filter { $0.family == .gemini || $0.family == .other }
        let agyClaudeQuotas = (agy?.quotas ?? []).filter { $0.family == .claude }
        let claudeCodeQuotas = claude?.quotas ?? []
        let codexQuotas = codex?.quotas ?? []
        let hasAnyLimits = !agyGeminiQuotas.isEmpty || !agyClaudeQuotas.isEmpty || !claudeCodeQuotas.isEmpty || !codexQuotas.isEmpty

        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("AI Limits")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                if let email = agy?.accountEmail, !email.isEmpty {
                    Text(email)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }

            if hasAnyLimits {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(agyGeminiQuotas) { b in
                            compactLimitRow(prefix: "AGY", bucket: b, isRemainingStyle: true)
                        }
                        ForEach(agyClaudeQuotas) { b in
                            compactLimitRow(prefix: "AGY", bucket: b, isRemainingStyle: true)
                        }
                        ForEach(claudeCodeQuotas) { b in
                            compactLimitRow(prefix: "Claude", bucket: b, isRemainingStyle: false)
                        }
                        ForEach(codexQuotas) { b in
                            compactLimitRow(prefix: "Codex", bucket: b, isRemainingStyle: false)
                        }
                    }
                }
                .frame(maxHeight: 118)
                .clipped()
            } else {
                HStack(spacing: 6) {
                    Text(usageMonitor.agyHookInstalled
                         ? "Send a prompt in agy or claude to stream live 5h & weekly limits."
                         : "Enable Live Hook to stream Gemini & Claude limits.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(2)
                    Spacer()
                    if !usageMonitor.agyHookInstalled {
                        Button("Enable") {
                            usageMonitor.installAntigravityHook()
                        }
                        .buttonStyle(TactileButtonStyle())
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(AIProviderKind.antigravity.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AIProviderKind.antigravity.accentColor.opacity(0.18), in: Capsule())
                    }
                }
            }
        }
        .padding(9)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func compactLimitRow(prefix: String, bucket: QuotaBucket, isRemainingStyle: Bool) -> some View {
        let pct = isRemainingStyle ? bucket.remainingPercent : bucket.usedPercent
        let reset = bucket.formattedResetCountdown().map { " · \($0)" } ?? ""
        let valueLabel: String = {
            if isRemainingStyle, let rem = bucket.remainingPercent {
                return "\(Int(round(rem)))% left\(reset)"
            } else if let used = bucket.usedPercent {
                return "\(Int(round(used)))% used\(reset)"
            }
            return "—"
        }()
        let tint: Color = {
            if isRemainingStyle, let rem = bucket.remainingPercent, rem <= 15 { return .amberWarning }
            if !isRemainingStyle, let used = bucket.usedPercent, used >= 85 { return .amberWarning }
            return bucket.family.accentColor
        }()

        UsageBarRow(
            title: "\(prefix) · \(bucket.label)",
            valueLabel: valueLabel,
            percent: pct,
            tint: tint
        )
    }

    @ViewBuilder
    private var sessionsGlanceCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Active Sessions")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text("\(allRecentSessions.count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }

            if allRecentSessions.isEmpty {
                Text("No active AI sessions yet.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.vertical, 4)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(allRecentSessions.prefix(6)) { session in
                            Button {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                    viewState.selectedTab = NotchTab.from(provider: session.provider)
                                }
                            } label: {
                                compactSessionRow(session)
                            }
                            .buttonStyle(TactileButtonStyle())
                        }
                    }
                }
                .clipped()
            }
        }
        .padding(9)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func compactSessionRow(_ session: SessionSnapshot) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(session.activityState.isActive ? session.modelAccentColor : (session.isLive ? Color.green : Color.white.opacity(0.35)))
                .frame(width: 6, height: 6)

            Text(session.provider.shortName)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.62))

            Text(session.shortModelBadge)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(session.modelAccentColor)
                .lineLimit(1)

            if let ws = session.workspaceName, !ws.isEmpty {
                Text("· \(ws)")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            if let ctx = session.tokens.contextUsedPercent {
                Text("\(Int(round(ctx)))%")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.78))
            } else {
                Text(TokenUsage.formatCompact(session.tokens.totalTokens))
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - Media Player Card (with Live Synced Captions & Lyrics)

    @ViewBuilder
    private var mediaPlayerCard: some View {
        let media = nowPlaying.state

        VStack(alignment: .leading, spacing: 7) {
            if nowPlaying.items.count > 1 {
                mediaSourceSwitcherStrip
            }

            if media.hasActiveMedia {
                HStack(spacing: 10) {
                        Button {
                            nowPlaying.focusSourceApp()
                        } label: {
                            ZStack {
                                if let artwork = media.artwork {
                                    Image(nsImage: artwork)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(media.dominantColor.opacity(0.22))
                                        .overlay(
                                            Image(systemName: "music.note")
                                                .font(.system(size: 20, weight: .semibold))
                                                .foregroundStyle(media.dominantColor)
                                        )
                                }
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: media.dominantColor.opacity(0.25), radius: 6, y: 2)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .help("Open \(media.sourceAppName.isEmpty ? "media app" : media.sourceAppName) tab")

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                Button {
                                    nowPlaying.focusSourceApp()
                                } label: {
                                    HStack(spacing: 4) {
                                        if let icon = media.sourceAppIcon {
                                            Image(nsImage: icon)
                                                .resizable()
                                                .frame(width: 11, height: 11)
                                                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                                        } else {
                                            Image(systemName: "play.tv.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(media.dominantColor)
                                        }
                                        Text(media.sourceAppName.isEmpty ? "Now Playing" : media.sourceAppName)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.86))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.09), in: Capsule())
                                }
                                .buttonStyle(TactileButtonStyle())
                                .help("Focus \(media.sourceAppName)")

                                Spacer(minLength: 2)

                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                        showFullCaptions.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: captions.currentTrack?.hasLines == true ? "captions.bubble.fill" : "captions.bubble")
                                            .font(.system(size: 9))
                                        Text("CC")
                                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    }
                                    .foregroundStyle(captions.currentTrack?.hasLines == true ? media.dominantColor : .white.opacity(0.55))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        (captions.currentTrack?.hasLines == true ? media.dominantColor.opacity(0.18) : Color.white.opacity(0.07)),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(TactileButtonStyle())
                                .help("Open full synced captions / lyrics")
                            }

                            Text(media.title)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            Text(media.subtitleText)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }

                    // Live inline synced caption / lyric strip
                    inlineCaptionStrip(media: media)

                    InteractiveMediaScrubber(
                        state: media,
                        accentColor: media.dominantColor,
                        onSeek: { seconds in
                            nowPlaying.seek(to: seconds)
                        }
                    )

                    Spacer(minLength: 0)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        mediaTransportButton(
                            symbol: "backward.end.fill",
                            size: 12,
                            help: media.canPreviousTrack ? "Previous track" : "Restart from 0:00"
                        ) {
                            nowPlaying.previousTrack()
                        }
                        Spacer(minLength: 6)
                        mediaTransportButton(symbol: "gobackward.10", size: 13, help: "Rewind 10 seconds") {
                            nowPlaying.rewind(seconds: 10)
                        }
                        Spacer(minLength: 8)
                        Button {
                            nowPlaying.togglePlayPause()
                        } label: {
                            Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 34, height: 34)
                                .background(Color.white, in: Circle())
                        }
                        .buttonStyle(TactileButtonStyle())
                        .help(media.isPlaying ? "Pause" : "Play")
                        Spacer(minLength: 8)
                        mediaTransportButton(symbol: "goforward.10", size: 13, help: "Forward 10 seconds") {
                            nowPlaying.fastForward(seconds: 10)
                        }
                        Spacer(minLength: 6)
                        mediaTransportButton(
                            symbol: "forward.end.fill",
                            size: 12,
                            help: media.canNextTrack ? "Next track" : "Next track (requires playlist or music app)"
                        ) {
                            nowPlaying.nextTrack()
                        }
                        .opacity(media.canNextTrack ? 1.0 : 0.35)
                        Spacer(minLength: 0)
                    }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Image(systemName: "waveform")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.48))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nothing Playing")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.9))
                            Text("Play audio or video in Music, Spotify, Dia, Arc, Chrome, or Safari.")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 4)

                    Button {
                        nowPlaying.togglePlayPause()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10))
                            Text("Resume Last Media")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(TactileButtonStyle())
                }
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func inlineCaptionStrip(media: NowPlayingState) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let elapsed = media.liveElapsedTime(at: context.date)
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                    showFullCaptions = true
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    if let track = captions.currentTrack, track.hasLines {
                        if let activeIdx = track.activeLineIndex(at: elapsed) {
                            Text(track.lines[activeIdx].text)
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(activeIdx)
                                .transition(.opacity)

                            if activeIdx + 1 < track.lines.count {
                                Text(track.lines[activeIdx + 1].text)
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else if let first = track.lines.first {
                            Text(first.text)
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.78))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if captions.isLoading {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("Finding captions / lyrics…")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("No captions or lyrics available for this item")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Click for full-width lyrics & captions")
        }
    }

    @ViewBuilder
    private func fullStageLyricsView(media: NowPlayingState) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // Left compact media column
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            showFullCaptions = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Back")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(TactileButtonStyle())

                    Spacer()

                    if let track = captions.currentTrack {
                        Text(track.source.badgeLabel)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(media.dominantColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(media.dominantColor.opacity(0.18), in: Capsule())
                    }
                }

                Button {
                    nowPlaying.focusSourceApp()
                } label: {
                    ZStack {
                        if let artwork = media.artwork {
                            Image(nsImage: artwork)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(media.dominantColor.opacity(0.22))
                                .overlay(
                                    Image(systemName: "music.note")
                                        .font(.system(size: 26, weight: .semibold))
                                        .foregroundStyle(media.dominantColor)
                                )
                        }
                    }
                    .frame(width: 78, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: media.dominantColor.opacity(0.32), radius: 10, y: 3)
                }
                .buttonStyle(TactileButtonStyle())
                .help("Open \(media.sourceAppName.isEmpty ? "media app" : media.sourceAppName) tab")

                VStack(alignment: .leading, spacing: 2) {
                    Text(media.title)
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(media.subtitleText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                InteractiveMediaScrubber(
                    state: media,
                    accentColor: media.dominantColor,
                    onSeek: { seconds in nowPlaying.seek(to: seconds) }
                )

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    mediaTransportButton(symbol: "gobackward.10", size: 12, help: "Rewind 10s") {
                        nowPlaying.rewind(seconds: 10)
                    }
                    Button {
                        nowPlaying.togglePlayPause()
                    } label: {
                        Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 32, height: 32)
                            .background(Color.white, in: Circle())
                    }
                    .buttonStyle(TactileButtonStyle())
                    mediaTransportButton(symbol: "goforward.10", size: 12, help: "Forward 10s") {
                        nowPlaying.fastForward(seconds: 10)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: 162)
            .padding(10)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Right wide Apple-Music-style lyrics / captions stage
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let elapsed = media.liveElapsedTime(at: context.date)
                if let track = captions.currentTrack, track.hasLines {
                    let activeIdx = track.activeLineIndex(at: elapsed)
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 12) {
                                Spacer().frame(height: 18)
                                ForEach(Array(track.lines.enumerated()), id: \.element.id) { idx, line in
                                    let isCurrent = (idx == activeIdx)
                                    let isPast = activeIdx.map { idx < $0 } ?? false
                                    Button {
                                        if track.isSynced {
                                            nowPlaying.seek(to: line.startTime)
                                        }
                                    } label: {
                                        Text(line.text)
                                            .font(.system(size: isCurrent ? 17.5 : 13.5, weight: isCurrent ? .bold : .semibold, design: .rounded))
                                            .foregroundStyle(
                                                isCurrent
                                                ? Color.white
                                                : Color.white.opacity(isPast ? 0.28 : 0.44)
                                            )
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .multilineTextAlignment(.leading)
                                            .animation(.easeOut(duration: 0.2), value: isCurrent)
                                    }
                                    .buttonStyle(.plain)
                                    .id(line.id)
                                }
                                Spacer().frame(height: 36)
                            }
                            .padding(.horizontal, 14)
                        }
                        .onChange(of: activeIdx) { _, newIdx in
                            if let newIdx, newIdx < track.lines.count {
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                                    proxy.scrollTo(track.lines[newIdx].id, anchor: .center)
                                }
                            }
                        }
                        .onAppear {
                            if let activeIdx, activeIdx < track.lines.count {
                                proxy.scrollTo(track.lines[activeIdx].id, anchor: .center)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                    )
                    .clipped()
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 24))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(captions.isLoading ? "Searching captions & lyrics…" : (captions.statusNote ?? "No captions or lyrics found"))
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.65))
                        Button("Retry Lookup") {
                            captions.retry(for: media, enabled: true)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(media.dominantColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(media.dominantColor.opacity(0.18), in: Capsule())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private var mediaSourceSwitcherStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(nowPlaying.items) { item in
                    let isSelected = item.id == nowPlaying.state.id
                    HStack(spacing: 4) {
                        Button {
                            if isSelected {
                                nowPlaying.focusSourceApp(itemID: item.id)
                            } else {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                    nowPlaying.selectItem(id: item.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(item.isPlaying ? item.dominantColor : Color.white.opacity(0.32))
                                    .frame(width: 5, height: 5)

                                if let icon = item.sourceAppIcon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 11, height: 11)
                                        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                                }

                                Text(item.sourceAppName.isEmpty ? "Media" : item.sourceAppName)
                                    .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.68))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(TactileButtonStyle())

                        if !isSelected {
                            Button {
                                nowPlaying.togglePlayPause(itemID: item.id)
                            } label: {
                                Image(systemName: item.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .frame(width: 14, height: 14)
                                    .background(Color.white.opacity(0.10), in: Circle())
                            }
                            .buttonStyle(TactileButtonStyle())
                            .help("\(item.isPlaying ? "Pause" : "Play") \(item.sourceAppName)")
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(isSelected ? item.dominantColor.opacity(0.24) : Color.white.opacity(0.06))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isSelected ? item.dominantColor.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func mediaTransportButton(symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(TactileButtonStyle())
        .help(help)
    }

    // MARK: - Provider Detail Tab (Split Gemini/Claude Quotas + Sessions + Remembered Accounts)

    @ViewBuilder
    private func providerDetailContent(_ snap: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: snap.provider.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(snap.provider.accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text(snap.sessions.count > 1 ? "\(snap.provider.displayName) · \(snap.sessions.count) sessions" : (snap.modelName ?? snap.provider.displayName))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if let email = snap.accountEmail, !email.isEmpty {
                            Text(email).lineLimit(1)
                        } else if snap.provider == .antigravity, let topAcc = usageMonitor.rememberedAccounts.first {
                            Text(topAcc.email).lineLimit(1)
                        }
                        if let tier = snap.planTier, !tier.isEmpty {
                            Text("· \(tier)")
                        }
                        if snap.sessions.count <= 1, let workspace = snap.workspaceName, !workspace.isEmpty {
                            Text("· \(workspace)").lineLimit(1)
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.60))
                }

                Spacer()

                Text(snap.isRunning ? snap.activityState.displayLabel : "Idle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(snap.isRunning ? statusDotColor(for: snap) : .white.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            // Quotas Section (AGY separates Gemini vs Claude buckets side-by-side)
            if snap.provider == .antigravity {
                antigravityQuotasSection(snap)
            } else if !snap.quotas.isEmpty {
                HStack(spacing: 8) {
                    ForEach(snap.quotas) { bucket in
                        let resetSuffix = bucket.formattedResetCountdown().map { " · resets \($0)" } ?? ""
                        let valueText = bucket.usedPercent.map { "\(Int(round($0)))% used\(resetSuffix)" } ?? "—"
                        let tint: Color = (bucket.usedPercent ?? 0) >= 85 ? .amberWarning : snap.provider.accentColor
                        UsageBarRow(title: bucket.label, valueLabel: valueText, percent: bucket.usedPercent, tint: tint)
                            .padding(8)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            // Sessions or Inline Account Drawer (cleanly bounded so nothing clips or auto-hides)
            if snap.provider == .antigravity && showAccountDrawer {
                antigravityAccountDrawer(activeEmail: snap.accountEmail)
            } else if snap.sessions.isEmpty {
                UsageBarRow(
                    title: "Context & Tokens",
                    valueLabel: tokenSummaryLabel(snap.tokens),
                    percent: snap.tokens.contextUsedPercent,
                    tint: snap.provider.accentColor
                )
                .padding(8)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(snap.sessions) { session in
                            detailedSessionCard(session)
                        }
                    }
                }
                .frame(height: snap.provider == .antigravity ? 114 : 158)
                .clipped()
            }

            if snap.provider == .antigravity {
                antigravityActionsRow(activeEmail: snap.accountEmail)
            } else if snap.provider == .claude && !usageMonitor.claudeHookInstalled {
                HStack {
                    Spacer()
                    Button("Enable Claude Live 5h/7d Hook") {
                        usageMonitor.installClaudeHook()
                    }
                    .buttonStyle(TactileButtonStyle())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(AIProviderKind.claude.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AIProviderKind.claude.accentColor.opacity(0.18), in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private func antigravityQuotasSection(_ snap: ProviderSnapshot) -> some View {
        let geminiBuckets = snap.quotas.filter { $0.family == .gemini || $0.family == .other }
        let claudeBuckets = snap.quotas.filter { $0.family == .claude }

        if snap.quotas.isEmpty {
            HStack(spacing: 8) {
                Text(usageMonitor.agyHookInstalled
                     ? "Live hook ready — send a prompt in agy to display separate Gemini & Claude limits."
                     : "Enable Live Multi-Session Hook to stream separate Gemini & Claude limits.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.60))
                    .lineLimit(2)
                Spacer()
                if !usageMonitor.agyHookInstalled {
                    Button("Enable Hook") {
                        usageMonitor.installAntigravityHook()
                    }
                    .buttonStyle(TactileButtonStyle())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AIProviderKind.antigravity.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AIProviderKind.antigravity.accentColor.opacity(0.18), in: Capsule())
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            HStack(alignment: .top, spacing: 8) {
                if !geminiBuckets.isEmpty {
                    quotaFamilyCard(title: "Gemini Quotas", buckets: geminiBuckets, tint: QuotaFamily.gemini.accentColor)
                }
                if !claudeBuckets.isEmpty {
                    quotaFamilyCard(title: "Claude Quotas", buckets: claudeBuckets, tint: QuotaFamily.claude.accentColor)
                }
            }
        }
    }

    @ViewBuilder
    private func quotaFamilyCard(title: String, buckets: [QuotaBucket], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tint)

            ForEach(buckets) { bucket in
                let reset = bucket.formattedResetCountdown().map { " · \($0)" } ?? ""
                let valueText: String = {
                    if let rem = bucket.remainingPercent {
                        return "\(Int(round(rem)))% left\(reset)"
                    } else if let amt = bucket.remainingAmount {
                        return "\(Int(round(amt))) left\(reset)"
                    }
                    return "—"
                }()
                let barColor = (bucket.remainingPercent ?? 100) <= 15 ? Color.amberWarning : tint
                UsageBarRow(
                    title: bucket.windowLabel.isEmpty ? bucket.label : bucket.windowLabel,
                    valueLabel: valueText,
                    percent: bucket.remainingPercent,
                    tint: barColor
                )
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func detailedSessionCard(_ session: SessionSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.activityState.isActive ? session.modelAccentColor : (session.isLive ? Color.green : Color.white.opacity(0.35)))
                    .frame(width: 6, height: 6)

                Text(session.shortModelBadge)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(session.modelAccentColor)

                if let effort = session.effortLevel, !effort.isEmpty {
                    Text(effort.uppercased())
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }

                if let ws = session.workspaceName, !ws.isEmpty {
                    Text(ws)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                } else if let title = session.conversationTitle, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer()

                Text(tokenSummaryLabel(session.tokens))
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
            }

            if let ctx = session.tokens.contextUsedPercent {
                GeometryReader { geo in
                    let frac = min(max(ctx / 100.0, 0), 1)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(session.modelAccentColor)
                            .frame(width: max(3, geo.size.width * frac))
                    }
                }
                .frame(height: 3.5)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder
    private func antigravityAccountDrawer(activeEmail: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Accounts")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Button(showAddAccountForm ? "Back" : "+ Remember Account") {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        showAddAccountForm.toggle()
                    }
                    if showAddAccountForm {
                        onRequestKeyFocus(true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            accountEmailFieldFocused = true
                        }
                    }
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(AIProviderKind.antigravity.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(AIProviderKind.antigravity.accentColor.opacity(0.18), in: Capsule())

                Button("Done") {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        showAddAccountForm = false
                        showAccountDrawer = false
                    }
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            }

            if showAddAccountForm {
                addAccountInlineRow
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        if usageMonitor.rememberedAccounts.isEmpty {
                            Text("No remembered accounts yet. Click '+ Remember Account' to save one.")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.5))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(usageMonitor.rememberedAccounts) { account in
                                let isCurrent = activeEmail?.caseInsensitiveCompare(account.email) == .orderedSame
                                HStack(spacing: 6) {
                                    Button {
                                        usageMonitor.switchToAccount(account)
                                        showAccountDrawer = false
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: isCurrent ? "checkmark.circle.fill" : "person.circle")
                                                .font(.system(size: 11))
                                                .foregroundStyle(isCurrent ? Color.green : .white.opacity(0.65))
                                            Text(account.displayTitle)
                                                .font(.system(size: 10.5, weight: isCurrent ? .semibold : .regular))
                                                .foregroundStyle(.white.opacity(0.92))
                                                .lineLimit(1)
                                            Text(account.authKind.badgeText)
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(.white.opacity(0.7))
                                                .padding(.horizontal, 4.5)
                                                .padding(.vertical, 1)
                                                .background(Color.white.opacity(0.10), in: Capsule())
                                            Spacer()
                                            Text("Switch")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(AIProviderKind.antigravity.accentColor)
                                        }
                                    }
                                    .buttonStyle(TactileButtonStyle())

                                    if account.authKind == .googleOAuth {
                                        Button {
                                            usageMonitor.removeRememberedAccount(id: account.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(.white.opacity(0.45))
                                        }
                                        .buttonStyle(TactileButtonStyle())
                                        .help("Remove remembered account")
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                        }

                        HStack(spacing: 6) {
                            Button("Open Antigravity.app") {
                                usageMonitor.triggerGuidedAccountSwitch(mode: .antigravityApp)
                            }
                            .buttonStyle(TactileButtonStyle())
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.09), in: Capsule())

                            Button("CLI /logout in Terminal") {
                                usageMonitor.triggerGuidedAccountSwitch(mode: .cliTerminal)
                            }
                            .buttonStyle(TactileButtonStyle())
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.09), in: Capsule())

                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                }
                .clipped()
            }
        }
        .padding(8)
        .frame(height: 114, alignment: .top)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AIProviderKind.antigravity.accentColor.opacity(0.32), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var addAccountInlineRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Email (e.g. me@gmail.com)", text: $newAccountEmail)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .focused($accountEmailFieldFocused)
                    .onSubmit { saveNewAccount() }
                    .onTapGesture {
                        onRequestKeyFocus(true)
                        accountEmailFieldFocused = true
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                TextField("Label (optional)", text: $newAccountLabel)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .frame(width: 115)
                    .onSubmit { saveNewAccount() }
                    .onTapGesture {
                        onRequestKeyFocus(true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button("Save") {
                    saveNewAccount()
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white, in: Capsule())
            }
            Text("Saved locally (email & label only — no passwords or tokens stored).")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))
        }
        .padding(.top, 4)
    }

    private func saveNewAccount() {
        let trimmed = newAccountEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        usageMonitor.addRememberedAccount(email: trimmed, label: newAccountLabel)
        newAccountEmail = ""
        newAccountLabel = ""
        showAddAccountForm = false
    }

    private func syncAutoCollapseLock() {
        let hasTodoDraft = todoFieldFocused && !newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTerminalDraft = terminalFieldFocused && (!terminal.commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || terminal.isRunning)
        let hasAccountDraft = showAddAccountForm && (!newAccountEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !newAccountLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        viewState.isTerminalInputFocused = hasTodoDraft || hasTerminalDraft || hasAccountDraft
    }

    // MARK: - Todo List Utility Tab

    private var filteredTodos: [TodoItem] {
        switch todoFilter {
        case .all:
            return todoStore.sortedItems
        case .active:
            return todoStore.sortedItems.filter { !$0.isCompleted }
        case .done:
            return todoStore.sortedItems.filter { $0.isCompleted }
        }
    }

    @ViewBuilder
    private var todoTabContent: some View {
        let todoAccent = Color(red: 1.0, green: 0.76, blue: 0.28)
        VStack(alignment: .leading, spacing: 8) {
            // Quick Add Bar
            HStack(spacing: 7) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(todoAccent)

                TextField("Add a quick todo…", text: $newTodoTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white)
                    .focused($todoFieldFocused)
                    .onSubmit { addNewTodo() }
                    .onTapGesture {
                        onRequestKeyFocus(true)
                        todoFieldFocused = true
                    }

                Button("Add") {
                    addNewTodo()
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(todoAccent, in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(todoFieldFocused ? todoAccent.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1)
            )

            // Filter Pills + Clear Done
            HStack(spacing: 6) {
                ForEach(TodoFilter.allCases) { filter in
                    let isSelected = todoFilter == filter
                    let countText: String = {
                        switch filter {
                        case .all: return "\(todoStore.items.count)"
                        case .active: return "\(todoStore.activeCount)"
                        case .done: return "\(todoStore.completedCount)"
                        }
                    }()
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                            todoFilter = filter
                        }
                    } label: {
                        Text("\(filter.label) (\(countText))")
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.58))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(isSelected ? todoAccent.opacity(0.24) : Color.white.opacity(0.05))
                            )
                    }
                    .buttonStyle(TactileButtonStyle())
                }

                Spacer()

                if todoStore.completedCount > 0 {
                    Button("Clear Done") {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            todoStore.clearCompleted()
                        }
                    }
                    .buttonStyle(TactileButtonStyle())
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
            }

            // Todo Items Scroll List
            if filteredTodos.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "checklist")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(todoFilter == .done ? "No completed items yet." : "All clear! Type above to add a todo.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(filteredTodos) { item in
                            HStack(spacing: 8) {
                                Button {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                        todoStore.toggleCompleted(id: item.id)
                                    }
                                } label: {
                                    Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(item.isCompleted ? Color.green : .white.opacity(0.55))
                                }
                                .buttonStyle(TactileButtonStyle())

                                Text(item.title)
                                    .font(.system(size: 12, weight: item.isStarred && !item.isCompleted ? .semibold : .regular, design: .rounded))
                                    .foregroundStyle(item.isCompleted ? .white.opacity(0.40) : .white.opacity(0.94))
                                    .strikethrough(item.isCompleted, color: .white.opacity(0.4))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                        todoStore.toggleStarred(id: item.id)
                                    }
                                } label: {
                                    Image(systemName: item.isStarred ? "star.fill" : "star")
                                        .font(.system(size: 11))
                                        .foregroundStyle(item.isStarred ? todoAccent : .white.opacity(0.32))
                                }
                                .buttonStyle(TactileButtonStyle())
                                .help(item.isStarred ? "Unstar" : "Prioritize")

                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                        todoStore.delete(id: item.id)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.35))
                                }
                                .buttonStyle(TactileButtonStyle())
                                .help("Delete todo")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                    .padding(4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .clipped()
            }
        }
    }

    private func addNewTodo() {
        let trimmed = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            todoStore.add(trimmed)
        }
        newTodoTitle = ""
    }

    @ViewBuilder
    private func antigravityActionsRow(activeEmail: String?) -> some View {
        HStack(spacing: 8) {
            Button {
                usageMonitor.toggleUseG1Credits(!usageMonitor.useG1Credits)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: usageMonitor.useG1Credits ? "bolt.fill" : "bolt")
                        .font(.system(size: 10))
                    Text(usageMonitor.useG1Credits ? "AI Credits: ON" : "AI Credits: OFF")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(usageMonitor.useG1Credits ? Color.green : .white.opacity(0.86))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    (usageMonitor.useG1Credits ? Color.green.opacity(0.20) : Color.white.opacity(0.09)),
                    in: Capsule()
                )
            }
            .buttonStyle(TactileButtonStyle())
            .help("Toggle useG1Credits fallback in ~/.gemini/antigravity-cli/settings.json")

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    showAccountDrawer.toggle()
                    if !showAccountDrawer {
                        showAddAccountForm = false
                    }
                }
                if showAccountDrawer {
                    onRequestKeyFocus(true)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.2.badge.gearshape")
                        .font(.system(size: 10))
                    let count = usageMonitor.rememberedAccounts.count
                    Text(showAccountDrawer ? "Close Accounts" : (count > 0 ? "Switch Account (\(count))" : "Switch Account"))
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(showAccountDrawer ? AIProviderKind.antigravity.accentColor : .white.opacity(0.92))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    (showAccountDrawer ? AIProviderKind.antigravity.accentColor.opacity(0.20) : Color.white.opacity(0.11)),
                    in: Capsule()
                )
            }
            .buttonStyle(TactileButtonStyle())

            Spacer()

            if !usageMonitor.agyHookInstalled {
                Button {
                    usageMonitor.installAntigravityHook()
                } label: {
                    Text("Enable Multi-Session Hook")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AIProviderKind.antigravity.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(AIProviderKind.antigravity.accentColor.opacity(0.18), in: Capsule())
                }
                .buttonStyle(TactileButtonStyle())
            }
        }
    }

    // MARK: - Quick Terminal Tab

    @ViewBuilder
    private var terminalTabContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Top bar: pwd + actions
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(red: 0.25, green: 0.88, blue: 0.58))
                    Text(terminal.shortDirectoryName)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.07), in: Capsule())

                Spacer()

                if terminal.isRunning {
                    Button("Stop") {
                        terminal.stopRunningCommand()
                    }
                    .buttonStyle(TactileButtonStyle())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.18), in: Capsule())
                }

                Button("Copy") {
                    terminal.copyAllOutput()
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.07), in: Capsule())

                Button("Clear") {
                    terminal.clear()
                }
                .buttonStyle(TactileButtonStyle())
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.07), in: Capsule())
            }

            // Output log
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        if terminal.entries.isEmpty {
                            Text("Quick shell ready (zsh). Type any command below, including `cd`, `git`, `agy`, or scripts.")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .padding(.top, 6)
                        } else {
                            ForEach(terminal.entries) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text("$ \(entry.command)")
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Color(red: 0.35, green: 0.92, blue: 0.64))
                                        Spacer()
                                        if entry.isRunning {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else if let code = entry.exitCode {
                                            Text("\(code)")
                                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                .foregroundStyle(code == 0 ? Color.green : Color.red)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background((code == 0 ? Color.green : Color.red).opacity(0.18), in: Capsule())
                                        }
                                    }

                                    if !entry.output.isEmpty {
                                        Text(entry.output)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.86))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .id(entry.id)
                            }
                        }
                        Color.clear.frame(height: 1).id("terminal-bottom")
                    }
                    .padding(8)
                }
                .onChange(of: terminal.entries) { _, _ in
                    proxy.scrollTo("terminal-bottom", anchor: .bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .clipped()

            // Command prompt input bar
            HStack(spacing: 6) {
                Text("$")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.25, green: 0.88, blue: 0.58))

                TextField("Run shell command…", text: $terminal.commandInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white)
                    .focused($terminalFieldFocused)
                    .onSubmit {
                        terminal.runCurrentCommand()
                    }
                    .onKeyPress(.upArrow) {
                        terminal.navigateHistory(up: true)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        terminal.navigateHistory(up: false)
                        return .handled
                    }
                    .onTapGesture {
                        onRequestKeyFocus(true)
                        terminalFieldFocused = true
                    }

                Button {
                    terminal.runCurrentCommand()
                } label: {
                    Image(systemName: "return")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(TactileButtonStyle())
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(terminalFieldFocused ? Color(red: 0.25, green: 0.88, blue: 0.58).opacity(0.55) : Color.white.opacity(0.09), lineWidth: 1)
            )
        }
    }

    // MARK: - Apps Tab

    @ViewBuilder
    private var appsTabContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Desktop AI Apps")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))

            ForEach(usageMonitor.workspaceMonitor.desktopApps) { app in
                HStack(spacing: 8) {
                    Circle()
                        .fill(app.isFrontmost ? app.provider.accentColor : (app.isRunning ? Color.green : Color.white.opacity(0.25)))
                        .frame(width: 7, height: 7)

                    Text(app.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)

                    if app.isFrontmost {
                        Text("FRONT")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(app.provider.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(app.provider.accentColor.opacity(0.18), in: Capsule())
                    } else if app.isRunning {
                        Text("RUNNING")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text("Closed")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                    }

                    Spacer()

                    Button(app.isRunning ? "Focus" : "Launch") {
                        usageMonitor.workspaceMonitor.focusApp(bundleID: app.bundleID)
                    }
                    .buttonStyle(TactileButtonStyle())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.11), in: Capsule())
                }
            }

            Divider().overlay(Color.white.opacity(0.08))

            HStack(spacing: 8) {
                Text("CLI Processes:")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.6))
                ForEach([AIProviderKind.antigravity, .claude, .codex], id: \.self) { kind in
                    let running = usageMonitor.workspaceMonitor.runningCLIs.contains(kind)
                    Text(kind.shortName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(running ? kind.accentColor : .white.opacity(0.45))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (running ? kind.accentColor.opacity(0.18) : Color.white.opacity(0.05)),
                            in: Capsule()
                        )
                }
            }
        }
    }

    @ViewBuilder
    private var footerStrip: some View {
        HStack(spacing: 8) {
            if let banner = usageMonitor.statusBannerMessage {
                Text(banner)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.amberWarning)
                    .lineLimit(1)
            } else {
                Text(activeSnapshot.sourceDescription)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer()

            if let updated = activeSnapshot.lastUpdated {
                Text(updated, style: .relative)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    // MARK: - Helpers

    private func tokenSummaryLabel(_ tokens: TokenUsage) -> String {
        let inOut = "\(TokenUsage.formatCompact(tokens.inputTokens)) in · \(TokenUsage.formatCompact(tokens.outputTokens)) out"
        if let pct = tokens.contextUsedPercent {
            return "\(Int(round(pct)))% ctx · \(inOut)"
        }
        return inOut
    }

    private func statusDotColor(for snapshot: ProviderSnapshot) -> Color {
        if snapshot.provider == .antigravity,
           let rem = snapshot.minimumRemainingQuotaPercent,
           rem <= 15.0 {
            return .amberWarning
        }
        switch snapshot.activityState {
        case .working, .toolUse, .reviewing:
            return snapshot.provider.accentColor
        case .idle:
            return snapshot.isRunning ? .green : .white.opacity(0.35)
        case .authenticating, .initializing:
            return .amberWarning
        case .error:
            return .red
        case .offline:
            return .white.opacity(0.25)
        }
    }
}

// MARK: - Fluid Subcomponents

private struct TactileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.spring(response: 0.16, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

private struct AnimatedEqualizerBars: View {
    let isPlaying: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    let phase = Double(index) * 1.15
                    let raw = isPlaying ? (0.35 + 0.65 * abs(sin(t * 4.4 + phase))) : 0.25
                    Capsule()
                        .fill(color)
                        .frame(width: 2.2, height: CGFloat(4.0 + raw * 10.0))
                }
            }
            .frame(height: 15)
        }
    }
}

private struct InteractiveMediaScrubber: View {
    let state: NowPlayingState
    let accentColor: Color
    let onSeek: (TimeInterval) -> Void

    @State private var isDragging = false
    @State private var dragFraction: Double = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(state.duration, 0)
            let liveElapsed = state.liveElapsedTime(at: context.date)
            let currentFraction = isDragging
                ? dragFraction
                : (duration > 0 ? min(max(liveElapsed / duration, 0), 1) : 0)
            let displayedElapsed = isDragging ? (dragFraction * duration) : liveElapsed
            let remaining = max(0, duration - displayedElapsed)

            VStack(spacing: 4) {
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let fillWidth = max(4, width * CGFloat(currentFraction))

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .frame(height: isDragging ? 6 : 4)

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [accentColor.opacity(0.85), accentColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: fillWidth, height: isDragging ? 6 : 4)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard duration > 0 else { return }
                                isDragging = true
                                dragFraction = min(max(Double(value.location.x / width), 0), 1)
                            }
                            .onEnded { value in
                                guard duration > 0 else {
                                    isDragging = false
                                    return
                                }
                                let finalFrac = min(max(Double(value.location.x / width), 0), 1)
                                isDragging = false
                                onSeek(finalFrac * duration)
                            }
                    )
                }
                .frame(height: 14)

                HStack {
                    Text(NowPlayingState.formatTime(displayedElapsed))
                    Spacer()
                    Text(duration > 0 ? "-\(NowPlayingState.formatTime(remaining))" : "--:--")
                }
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.62))
            }
        }
    }
}

private struct CompactRingGauge: View {
    let percent: Double
    let color: Color
    var showLabel: Bool = true

    var body: some View {
        let clamped = min(max(percent / 100.0, 0.0), 1.0)
        HStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.16), lineWidth: 2.2)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)

            if showLabel {
                Text("\(Int(round(percent)))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.86))
            }
        }
    }
}

private struct UsageBarRow: View {
    let title: String
    let valueLabel: String
    let percent: Double?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                Spacer()
                Text(valueLabel)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }

            GeometryReader { geo in
                let fraction = min(max((percent ?? 0) / 100.0, 0.0), 1.0)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                    if percent != nil {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.85), tint],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, geo.size.width * fraction))
                            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: fraction)
                    }
                }
            }
            .frame(height: 5)
        }
    }
}

private extension Color {
    static let amberWarning = Color(red: 1.0, green: 0.72, blue: 0.24)
}
