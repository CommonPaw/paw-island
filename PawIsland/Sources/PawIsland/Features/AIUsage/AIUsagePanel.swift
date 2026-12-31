import SwiftUI

struct AIUsagePanel: View {
    let model: AppModel
    @State private var error = ""
    @State private var first: AITool?

    private var tools: [AITool] { AITool.allCases.filter(model.prefs.aiTools.contains) }

    var body: some View {
        let tools = tools
        if tools.isEmpty {
            EmptyState(symbol: "gauge.with.dots.needle.50percent", title: "No AI tools are on", detail: "Choose them in Settings, under AI Usage.")
        } else {
            let paged = tools.count > 2
            let start = tools.firstIndex(of: first ?? tools[0]) ?? 0
            HStack(spacing: 2) {
                if paged { arrow("chevron.left", "Previous tools", enabled: start > 0) { first = tools[max(0, start - 2)] } }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(tools, id: \.self) { tool in
                            card(tool)
                                .containerRelativeFrame(.horizontal, count: min(2, tools.count), spacing: 8)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $first)
                .scrollIndicators(.never)
                if paged { arrow("chevron.right", "More tools", enabled: start + 2 < tools.count) { first = tools[min(tools.count - 2, start + 2)] } }
            }
            .padding(.horizontal, paged ? 4 : 18).padding(.top, 6).padding(.bottom, 13)
        }
    }

    private func arrow(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.smooth(duration: 0.3)) { action() } } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                .frame(width: 14).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 0.8 : 0.2)
        .accessibilityLabel(label)
        .help(label)
    }

    @ViewBuilder private func card(_ tool: AITool) -> some View {
        let ai = model.ai
        switch tool {
        case .claude:
            frame(tool, ai.claudeHasLimits ? ai.claude : UsageSnapshot(plan: ai.claude.plan, updated: ai.claude.updated)) {
                if !ai.claudeHasLimits { claudeTokens(ai) }
            }
        case .codex:
            frame(tool, ai.codex) {
                if ai.codex.windows.isEmpty { note(ai.loading ? "Reading…" : "No Codex usage found yet.") }
            }
        default:
            frame(tool, UsageSnapshot()) {
                if let usage = ai.others[tool] { counted(tool, usage) } else { note("Reading…") }
            }
        }
    }

    private func frame<Extra: View>(_ tool: AITool, _ snapshot: UsageSnapshot, @ViewBuilder extra: () -> Extra) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: tool.symbol).font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tool == .claude ? Color(hex: 0xE0916C) : .white)
                Text(tool.title).font(.system(size: 12, weight: .semibold))
                if let plan = snapshot.plan {
                    Text(plan).font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(.white.opacity(0.13)))
                }
                Spacer()
                if let updated = snapshot.updated { Text(Format.ago(updated)).font(.system(size: 10)).foregroundStyle(Color.dim) }
            }
            .padding(.bottom, 2)
            ForEach(snapshot.windows.prefix(2), id: \.label) { window in bar(window) }
            extra()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tool.title)
    }

    private func bar(_ window: UsageWindow) -> some View {
        let high = (window.percent ?? 0) >= 80
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.label).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(window.percent.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(high ? Color.islandOrange : .white)
            }
            LevelBar(fraction: (window.percent ?? 0) / 100, tint: high ? .islandOrange : .white)
            Text(window.resetText()).font(.system(size: 9.5)).foregroundStyle(Color.dim)
        }
    }

    @ViewBuilder private func counted(_ tool: AITool, _ usage: TokenUsage) -> some View {
        switch usage.status {
        case .noSessions:
            note(tool.detected ? "No \(tool.title) sessions found on this Mac." : "\(tool.title) was not found on this Mac.")
        case .noUsage:
            note("\(tool.title) has sessions here, but they store no usage numbers.")
        case .unreadable:
            note("The \(tool.title) usage data could not be read.")
        case .ok:
            HStack(spacing: 18) {
                count("Tokens, last 5 hours", usage.five, usage.costFive)
                count("Tokens, last 7 days", usage.seven, usage.costSeven)
            }
            Spacer(minLength: 0)
            if usage.seven == 0, let last = usage.last {
                note("Last used \(last.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))).")
            } else {
                note("\(tool.title) stores no limits, so only what it used is shown.")
            }
        }
    }

    @ViewBuilder private func claudeTokens(_ ai: AIUsageService) -> some View {
        if let five = ai.claudeTokens5h, let seven = ai.claudeTokens7d {
            HStack(spacing: 18) {
                count("Tokens, last 5 hours", five)
                count("Tokens, last 7 days", seven)
            }
        } else {
            note(ai.loading ? "Counting tokens…" : "No recent Claude Code sessions.")
        }
        Spacer(minLength: 0)
        claudeLimitsRow(ai)
    }

    /// Why there are no percentages, and what to do about it.
    @ViewBuilder private func claudeLimitsRow(_ ai: AIUsageService) -> some View {
        switch ai.claudeReader.state {
        case .unknown: note("Asking Claude Code for your limits…")
        case .ok: EmptyView()
        case .signedOut:
            row("Sign in once to see limit percentages.", "Sign In", "Opens Claude Code’s sign-in in your browser") { ai.claudeReader.signIn() }
        case .signingIn:
            row("Finish signing in in your browser.", "Cancel", "Stops waiting for the sign-in") { ai.claudeReader.cancelSignIn() }
        case .failed:
            row("Claude Code did not give its limits.", "Try Again", "Asks Claude Code again") { ai.claudeReader.read(force: true) }
        case .missing:
            if ai.claudeConnected {
                note("Limit percentages come from Claude Code in a terminal, after its next reply there.")
            } else {
                row(error.isEmpty ? "Connect to see limit percentages." : error, "Connect Claude Code",
                    "Adds a status line script to ~/.claude/settings.json (a backup is made)") {
                    do { try ClaudeConnector.standard.connect(); model.ai.refresh(model.prefs.aiTools) }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func row(_ text: String, _ button: String, _ help: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text).lineLimit(3).font(.system(size: 9.5)).foregroundStyle(Color.dim)
            Spacer()
            PillButton(title: button, fill: .islandBlue, help: help, action: action)
        }
    }

    private func count(_ label: String, _ value: Int, _ cost: Double = 0) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(UsageParsing.tokenText(value)).font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(label).font(.system(size: 10)).foregroundStyle(Color.dim)
            if cost > 0 { Text(String(format: "$%.2f", cost)).font(.system(size: 10, weight: .semibold).monospacedDigit()) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Color.dim)
    }
}
