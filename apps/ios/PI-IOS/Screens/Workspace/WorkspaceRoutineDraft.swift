import SwiftUI
import PIiOSCore

/// A draft holds the original schedule independently from board refreshes and timer ticks.
struct WorkspaceRoutineDraft {
    let original: WorkspaceBoard.Routine?
    var name: String
    var fire: Date
    var timeZoneID: String
    var schedule: WorkspaceSchedule
    var interval: Int
    var notifyOnResult: Bool
    private var initialFire: Date

    init(goal: String = "", routine: WorkspaceBoard.Routine? = nil, now: Date = .now) {
        original = routine
        name = routine?.name ?? String(goal.prefix(24)).components(separatedBy: .newlines).first ?? ""
        let date = routine.map { Date(timeIntervalSince1970: Double($0.nextAt) / 1000) }
            ?? Date(timeIntervalSince1970: ceil(now.addingTimeInterval(3600).timeIntervalSince1970 / 60) * 60)
        fire = date
        initialFire = date
        timeZoneID = routine?.timeZone ?? TimeZone.current.identifier
        schedule = routine.map { $0.schedule ?? .interval } ?? .daily
        interval = routine?.intervalMinutes ?? 1440
        notifyOnResult = routine?.notifyOnResult ?? true
    }

    var zone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    var timeChanged: Bool { original == nil || fire != initialFire || timeZoneID != original?.timeZone }
    var effectiveInterval: Int {
        switch schedule {
        case .interval: interval
        case .daily, .weekdays: 1440
        case .weekly: 10080
        }
    }

    var summary: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = zone
        formatter.dateFormat = schedule == .weekly ? "yyyy-MM-dd EEEE HH:mm" : "yyyy-MM-dd HH:mm"
        let rule = schedule == .interval ? "每 \(interval) 分钟" : schedule.title
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date: Date
        if schedule == .weekdays, [1, 7].contains(calendar.component(.weekday, from: fire)) {
            date = calendar.date(byAdding: .day, value: calendar.component(.weekday, from: fire) == 7 ? 2 : 1, to: fire) ?? fire
        } else { date = fire }
        let label = original?.enabled == false && date <= .now ? "原定时间" : ""
        return "\(rule) · \(label)\(formatter.string(from: date))\n\(timeZoneID)"
    }

    /// Preserve the hour the user sees when changing the time zone.
    mutating func changeTimeZone(to id: String) {
        guard id != timeZoneID, let next = TimeZone(identifier: id) else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let local = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        calendar.timeZone = next
        guard let changed = calendar.date(from: local) else { return }
        fire = changed
        timeZoneID = id
    }

    mutating func followNextFire(_ nextAt: Int?) {
        guard let nextAt, original != nil, !timeChanged else { return }
        initialFire = Date(timeIntervalSince1970: Double(nextAt) / 1000)
        fire = initialFire
    }

    func issue(board: WorkspaceBoard, now: Date = .now) -> String? {
        if name.workspaceTrimmed.isEmpty || name.utf16.count > 64 { return "填写任务名称，最多 64 个字符。" }
        if let original {
            guard let latest = board.routines.first(where: { $0.id == original.id }) else { return "例行任务已移除。" }
            // Advancing nextAt alone is normal. A change to the plan, switch or authorization needs review.
            guard latest.editRevision == original.editRevision, latest.name == original.name, latest.plan == original.plan,
                  latest.intervalMinutes == original.intervalMinutes, latest.schedule == original.schedule,
                  latest.timeZone == original.timeZone, latest.enabled == original.enabled, latest.issue == original.issue,
                  latest.notifyOnResult == original.notifyOnResult, latest.needsAuthorization == original.needsAuthorization else {
                return "此计划已在别处更改，请返回后重新打开，核对最新设置。"
            }
        }
        if timeChanged && fire <= now { return "请选择一个未来的执行时间。" }
        if timeChanged && fire.timeIntervalSince(now) > 366 * 86400 { return "下次执行时间须在一年内。" }
        if schedule == .interval && !(15...525600).contains(interval) { return "固定间隔须为 15 至 525600 分钟。" }
        return nil
    }

    /// Omit untouched fields, especially nextAt. A save must never replay an occurrence or change its anchor.
    func editCommand(for draft: WorkspaceTaskDraft) -> WorkspaceCommand? {
        guard let original else { return nil }
        let plan = original.plan
        var command = WorkspaceCommand(.editRoutine, id: original.id)
        if name.workspaceTrimmed != original.name { command.name = name.workspaceTrimmed }
        if draft.goal.workspaceTrimmed != plan.goal { command.goal = draft.goal.workspaceTrimmed }
        if draft.rules != plan.criteria { command.criteria = draft.rules }
        if timeChanged { command.nextAt = Int((fire.timeIntervalSince1970 * 1000).rounded()) }
        if timeZoneID != original.timeZone { command.timeZone = timeZoneID }
        if schedule != (original.schedule ?? .interval) { command.schedule = schedule }
        if effectiveInterval != original.intervalMinutes { command.intervalMinutes = effectiveInterval }
        if plan.isSolo && notifyOnResult != (original.notifyOnResult ?? true) { command.notifyOnResult = notifyOnResult }
        if draft.toolPolicy != (plan.toolPolicy ?? .readOnly) { command.toolPolicy = draft.toolPolicy }
        if draft.approvalMode != (plan.approvalMode ?? .ask) { command.approvalMode = draft.approvalMode }
        if draft.deliveryMode != (plan.deliveryMode ?? .direct) { command.deliveryMode = draft.deliveryMode }
        if draft.budget != plan.routineBudget { command.setBudget(draft.budget) }
        let empty = WorkspaceCommand(.editRoutine, id: original.id, key: command.key)
        return command == empty ? nil : command
    }
}

struct WorkspaceTimeZonePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let selection: String
    let onSelect: (String) -> Void

    private var options: [String] {
        let preferred = [selection, TimeZone.current.identifier, "UTC"]
        let ids = Array(Set(preferred)).sorted() + TimeZone.knownTimeZoneIdentifiers.filter { !preferred.contains($0) }
        guard !search.workspaceTrimmed.isEmpty else { return ids }
        return ids.filter { $0.localizedCaseInsensitiveContains(search.workspaceTrimmed) }
    }

    var body: some View {
        NavigationStack {
            List(options, id: \.self) { id in
                Button {
                    onSelect(id)
                    dismiss()
                } label: {
                    HStack {
                        Text(id).foregroundStyle(PIColor.text)
                        Spacer()
                        if id == selection { Image(systemName: "checkmark").foregroundStyle(PIColor.accent) }
                    }
                }
                .listRowBackground(PIColor.surface)
            }
            .scrollContentBackground(.hidden)
            .piPageBackground()
            .searchable(text: $search, prompt: "搜索时区，如 Asia/Shanghai")
            .navigationTitle("执行时区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
