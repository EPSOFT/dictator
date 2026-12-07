import AppKit
import HarnessCore
import TGUIKit

final class MemoryPageState {
    var learned = false
    var question = ""
    var showAll = false
    var kind = MemoryItem.Kind.fact
}

enum MemorySettingsPage {
    private static func kindTitle(_ kind: MemoryItem.Kind) -> String {
        switch kind {
        case .profile: return L10n.tr("memory.kind.profile")
        case .preference: return L10n.tr("memory.kind.preference")
        case .person: return L10n.tr("memory.kind.person")
        case .project: return L10n.tr("memory.kind.project")
        case .routine: return L10n.tr("memory.kind.routine")
        case .fact: return L10n.tr("memory.kind.fact")
        }
    }

    private static let shownSaved = 8
    private static let shownLearned = 20

    @MainActor
    static func build(_ entries: inout SettingsEntries, _ controller: HarnessController, _ state: MemoryPageState, _ invalidate: @escaping () -> Void) {
        entries.header(L10n.tr("computerPage.memory"), L10n.tr("memoryPage.what.the.agent.knows.about.you.every.chat"))
        entries.row("deep", [deepSubtitle(controller), deepAccessoryKey(controller)], icon: ("brain", SettingsColors.violet), title: L10n.tr("memoryPage.deep.memory"), subtitle: deepSubtitle(controller), accessory: deepAccessory(controller), position: .first)
        entries.row("usage", [controller.learnUsage, controller.usageEvents] as [AnyHashable], icon: ("hand.tap", SettingsColors.accent), title: L10n.tr("memoryPage.learn.from.how.i.use.telegram"), subtitle: usageSubtitle(controller), accessory: .toggle(controller.learnUsage, enabled: true, { controller.setLearnUsage($0) }), position: .inner)
        entries.row("review", [controller.reviewingMemory, controller.phase == .ready, reviewSubtitle(controller)] as [AnyHashable], icon: ("arrow.triangle.2.circlepath", SettingsColors.mint), title: L10n.tr("memoryPage.daily.review"), subtitle: reviewSubtitle(controller), accessory: .button(controller.reviewingMemory ? L10n.tr("memoryPage.reviewing") : L10n.tr("memoryPage.review.now"), destructive: false, enabled: !controller.reviewingMemory && controller.phase == .ready, { controller.reviewMemoryNow() }), position: .last)
        entries.note("deepNote", L10n.tr("memoryPage.everything.stays.on.this.mac.say.remember.or"))

        entries.gap("listGap", 10)
        entries.tabs("tabs", [L10n.tr("memoryPage.saved", L10n.argument(controller.memories.count)), L10n.tr("memoryPage.learned", L10n.argument(controller.learnedFacts.count))], selected: state.learned ? 1 : 0) { index in
            state.learned = index == 1
            state.showAll = false
            invalidate()
        }
        if state.learned {
            learned(&entries, controller, state, invalidate)
        } else {
            saved(&entries, controller, state, invalidate)
        }

        entries.caption("forgetCaption", " ")
        let empty = controller.memories.isEmpty && controller.learnedFacts.isEmpty && controller.usageEvents == 0
        entries.row("forget", empty, title: L10n.tr("memoryPage.forget.everything"), subtitle: L10n.tr("memoryPage.removes.saved.memories.everything.deep.memory.learned.and"), accessory: .button(L10n.tr("memoryPage.forget.everything.565"), destructive: true, enabled: !empty, {
            SettingsAlert.confirm(L10n.tr("memoryPage.forget.everything.the.agent.knows.about.you"), L10n.tr("memoryPage.saved.memories.everything.deep.memory.learned.and.the"), ok: L10n.tr("memoryPage.forget.everything.565"), destructive: true) {
                controller.clearMemory()
            }
        }), position: .single)
    }

    static func groups(_ memories: [MemoryItem], limit: Int?) -> [(kind: MemoryItem.Kind, total: Int, items: [MemoryItem])] {
        var left = limit ?? memories.count
        var result: [(kind: MemoryItem.Kind, total: Int, items: [MemoryItem])] = []
        for kind in MemoryItem.Kind.allCases {
            let all = memories.filter { $0.kind == kind }
            let items = Array(all.prefix(left))
            guard !items.isEmpty else { continue }
            left -= items.count
            result.append((kind, all.count, items))
        }
        return result
    }

    @MainActor
    private static func saved(_ entries: inout SettingsEntries, _ controller: HarnessController, _ state: MemoryPageState, _ invalidate: @escaping () -> Void) {
        let limited = state.showAll ? nil : shownSaved
        for (kind, total, items) in groups(controller.memories, limit: limited) {
            entries.caption("kind.\(kind.rawValue)", "\(kindTitle(kind)) · \(total)")
            for (index, item) in items.enumerated() {
                let detail = "\(item.shownSource) · \(item.updated.formatted(.relative(presentation: .named)))"
                entries.row("memory.\(item.id)", [item.text, detail], title: item.text, subtitle: detail, titleLines: 0, accessory: .button(L10n.tr("memoryPage.forget"), destructive: true, enabled: true, {
                    SettingsAlert.confirm(L10n.tr("memoryPage.forget.this.memory"), item.text.count > 160 ? String(item.text.prefix(160)) + "…" : item.text, ok: L10n.tr("memoryPage.forget"), destructive: true) { SettingsDust.arm(); controller.forgetMemory(item.id) }
                }), position: .of(index, in: items.count))
            }
        }
        if limited != nil, controller.memories.count > shownSaved {
            entries.caption("showAllCaption", " ")
            entries.row("showAll", controller.memories.count, title: L10n.tr("memoryPage.more", controller.memories.count - shownSaved), accessory: .button(L10n.tr("memoryPage.show.all"), destructive: false, enabled: true, {
                state.showAll = true
                invalidate()
            }), position: .single)
        }
        entries.caption("addCaption", controller.memories.isEmpty ? L10n.tr("memoryPage.nothing.saved.yet") : L10n.tr("memoryPage.add"))
        entries.row("addKind", state.kind.rawValue, title: L10n.tr("memoryPage.kind"), accessory: .menu(MemoryItem.Kind.allCases.map { kindTitle($0) }, selected: MemoryItem.Kind.allCases.firstIndex(of: state.kind) ?? 0, { index in
            state.kind = MemoryItem.Kind.allCases[index]
            invalidate()
        }), position: .first)
        entries.row("addText", "add", title: "", accessory: .input([SettingsField(placeholder: L10n.tr("memoryPage.e.g.prefers.answers.in.russian"))], [SettingsInputButton(title: L10n.tr("memoryPage.add")) { values in
            guard let text = values.first, !text.isEmpty else { return false }
            return controller.addMemory(text, kind: state.kind)
        }]), position: .last)
    }

    @MainActor
    private static func learned(_ entries: inout SettingsEntries, _ controller: HarnessController, _ state: MemoryPageState, _ invalidate: @escaping () -> Void) {
        guard controller.deepMemoryInstalled, !controller.deepPaused else {
            entries.note("learnedOff", controller.deepMemoryInstalled ? L10n.tr("memoryPage.deep.memory.is.off.turn.it.on.above") : L10n.tr("memoryPage.install.deep.memory.above.it.turns.conversations.into"))
            return
        }
        entries.caption("askCaption", L10n.tr("memoryPage.ask.your.memory"))
        let canAsk = !controller.askingMemory && !controller.clearingMemory && controller.deepStatus?.running == true
        entries.row("ask", canAsk, title: "", accessory: .input([SettingsField(placeholder: L10n.tr("memoryPage.e.g.what.do.i.usually.do.on"), text: state.question, change: { state.question = $0 })], [SettingsInputButton(title: controller.askingMemory ? L10n.tr("memoryPage.thinking") : L10n.tr("memoryPage.ask")) { values in
            guard canAsk, let question = values.first, !question.isEmpty else { return false }
            controller.askMemory(question)
            return false
        }]), position: controller.memoryAnswer == nil ? .single : .first)
        if let answer = controller.memoryAnswer {
            entries.row("answer", answer, title: answer, titleLines: 0, position: .last)
        }

        let all = controller.learnedFacts
        let facts = state.showAll ? all : Array(all.prefix(shownLearned))
        entries.caption("patternsCaption", L10n.tr("memoryPage.patterns", L10n.argument(all.count)))
        let running = controller.deepStatus?.running == true
        let more = facts.count < all.count
        let total = facts.count + 1 + (more ? 1 : 0)
        entries.row("update", running, title: facts.isEmpty ? (controller.learnedError ?? (running ? L10n.tr("memoryPage.nothing.learned.yet.patterns.appear.after.a.few") : L10n.tr("memoryPage.shows.up.once.the.agent.is.running"))) : L10n.tr("memoryPage.patterns.the.agent.learned"), titleLines: 0, accessory: .button(L10n.tr("memoryPage.update.now"), destructive: false, enabled: running, { controller.syncDeepMemoryNow() }), position: .of(0, in: total))
        for (index, fact) in facts.enumerated() {
            let detail = ([fact.date.map { $0.formatted(date: .abbreviated, time: .omitted) }] + [fact.entities.isEmpty ? nil : fact.entities.prefix(4).joined(separator: ", ")]).compactMap { $0 }.joined(separator: " · ")
            entries.row("fact.\(index)", [fact.text, detail], title: fact.text, subtitle: detail.isEmpty ? nil : detail, titleLines: 0, position: .of(index + 1, in: total))
        }
        if more {
            entries.row("showAllFacts", all.count, title: L10n.tr("memoryPage.more", L10n.argument(all.count - facts.count)), accessory: .button(L10n.tr("memoryPage.show.all"), destructive: false, enabled: true, {
                state.showAll = true
                invalidate()
            }), position: .last)
        }
    }

    @MainActor
    private static func deepBackgroundInstall(_ controller: HarnessController) -> BackgroundInstall? {
        guard !controller.deepMemoryInstalled else { return nil }
        return controller.backgroundInstalls.first { $0.id == HarnessPlugins.memoryId }
    }

    @MainActor
    private static func deepAccessoryKey(_ controller: HarnessController) -> String {
        if controller.installingPlugin == HarnessPlugins.memoryId || controller.waitingToInstall == HarnessPlugins.memoryId || deepBackgroundInstall(controller)?.isActive == true { return "spinner" }
        if deepBackgroundInstall(controller)?.failure != nil { return "retry" }
        if !controller.deepMemoryInstalled { return "install.\(controller.installingPlugin == nil && controller.isProvisioned)" }
        return "toggle.\(!controller.deepPaused)"
    }

    @MainActor
    private static func deepAccessory(_ controller: HarnessController) -> SettingsAccessory {
        if controller.installingPlugin == HarnessPlugins.memoryId || controller.waitingToInstall == HarnessPlugins.memoryId || deepBackgroundInstall(controller)?.isActive == true {
            return .spinner
        }
        if deepBackgroundInstall(controller)?.failure != nil {
            return .button(L10n.tr("homePage.try.again"), destructive: false, enabled: true, { controller.retryBackgroundInstalls() })
        }
        if !controller.deepMemoryInstalled {
            return .button(L10n.tr("computerPage.install"), destructive: false, enabled: controller.installingPlugin == nil && controller.isProvisioned, { controller.setDeepMemory(true) })
        }
        return .toggle(!controller.deepPaused, enabled: true, { controller.setDeepMemory($0) })
    }

    @MainActor
    private static func deepSubtitle(_ controller: HarnessController) -> String {
        if controller.installingPlugin == HarnessPlugins.memoryId {
            return L10n.tr("memoryPage.installing", L10n.argument(controller.detail))
        }
        if controller.waitingToInstall == HarnessPlugins.memoryId {
            return L10n.tr("memoryPage.installs.as.soon.as.the.agent.finishes.what")
        }
        if let install = deepBackgroundInstall(controller) {
            if let failure = install.failure {
                let reason = CoreL10n.diagnostic(failure)
                return reason.prefix(1).uppercased() + reason.dropFirst()
            }
            return L10n.tr("memoryPage.installing", L10n.argument(install.detail))
        }
        guard controller.deepMemoryInstalled else {
            return L10n.tr("memoryPage.not.installed.a.memory.engine.hindsight.in.the")
        }
        if controller.deepPaused {
            return L10n.tr("memoryPage.off.new.conversations.aren.t.sent.to.it")
        }
        guard controller.isRunning else {
            return L10n.tr("memoryPage.starts.with.the.agent")
        }
        guard let status = controller.deepStatus else {
            return L10n.tr("dictationOnboardingView.checking")
        }
        guard status.running else {
            return L10n.tr("memoryPage.starting.or.not.responding.it.restarts.on.its") + (status.lastError.map { L10n.tr("memoryPage.last.error", L10n.argument($0)) } ?? "")
        }
        var parts = [L10n.tr("memory.facts.count", status.facts), L10n.tr("memory.patterns.count", status.observations)]
        if status.pendingTurns + status.pendingOperations > 0 {
            parts.append(L10n.tr("memoryPage.waiting", L10n.argument(status.pendingTurns + status.pendingOperations)))
        }
        if let date = status.lastSync {
            parts.append(L10n.tr("memory.updated", L10n.argument(date.formatted(.relative(presentation: .named)))))
        }
        return L10n.tr("memoryPage.learning.from.your.conversations") + parts.joined(separator: " · ") + (status.lastError.map { L10n.tr("memoryPage.last.error.600", L10n.argument($0)) } ?? "")
    }

    @MainActor
    private static func usageSubtitle(_ controller: HarnessController) -> String {
        let base = L10n.tr("memoryPage.which.chats.and.features.you.open.and.when")
        return controller.learnUsage ? base + L10n.tr("memoryPage.events.in.the.last.30.days", controller.usageEvents) : base
    }

    @MainActor
    private static func reviewSubtitle(_ controller: HarnessController) -> String {
        let base = L10n.tr("memoryPage.once.a.day.the.agent.rereads.recent.conversations")
        return controller.lastMemoryReview.map { base + L10n.tr("memoryPage.last", L10n.argument($0.formatted(.relative(presentation: .named)))) } ?? base
    }
}
