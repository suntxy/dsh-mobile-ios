import SwiftUI

/// 定时任务 → 结果：历史投递记录（host `schedule.history` 聚合）。每条记录对应宿主
/// 实际投递 prompt 的目标会话；点按即打开该会话，查看那次运行的完整对话与结果。
struct ScheduleResultsView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if app.scheduleResultsAvailable == false {
                    unsupportedCard
                } else if app.loadingScheduleResults && app.scheduleResults.isEmpty {
                    loadingHint
                } else if let err = app.scheduleResultsError, app.scheduleResults.isEmpty {
                    ErrorBanner(text: err) { Task { await app.refreshScheduleResults() } }
                } else if app.scheduleResults.isEmpty {
                    EmptyHint(icon: "clock.arrow.circlepath",
                              title: L10n.t("还没有历史运行结果"),
                              detail: L10n.t("定时任务触发或立即运行后，历史结果会出现在这里；点按记录可查看当时运行的会话"))
                } else {
                    if let err = app.scheduleResultsError {
                        ErrorBanner(text: err) { Task { await app.refreshScheduleResults() } }
                    }
                    HStack(spacing: 6) {
                        Text(L10n.t("最近运行"))
                            .font(Font.dshScaled(size: 12, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Palette.faint)
                        Text("\(app.scheduleResultsTotal)")
                            .font(Font.dshScaled(size: 10.5, weight: .bold))
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.surface2))
                        Spacer(minLength: 4)
                        Text(L10n.t("点按记录查看运行会话"))
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                    }
                    .padding(.horizontal, 4)
                    ForEach(Array(app.scheduleResults.enumerated()), id: \.element.id) { idx, item in
                        resultRow(item, index: idx)
                    }
                    if app.scheduleResultsTotal > app.scheduleResults.count {
                        Text(L10n.f("仅显示最近 %@ 条，共 %@ 条", "\(app.scheduleResults.count)", "\(app.scheduleResultsTotal)"))
                            .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
                            .frame(maxWidth: .infinity).padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await app.refreshScheduleResults() }
    }

    private var loadingHint: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.accentInk)
            Text(L10n.t("正在加载历史运行结果…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    private var unsupportedCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(Font.dshScaled(size: 26, weight: .light)).foregroundStyle(Palette.faint)
            Text(app.scheduleResultsError ?? L10n.t("当前网关不支持查看定时任务结果"))
                .font(Font.dshScaled(size: 13, weight: .medium)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            Text(L10n.t("请更新 dsh-mobile-gateway 插件到 0.4.15 或更高版本"))
                .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).multilineTextAlignment(.center)
            Button(L10n.t("重新加载")) { Task { await app.refreshScheduleResults() } }
                .font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                .accessibilityIdentifier("schedule.results.retry")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 12)
    }

    private func resultRow(_ item: ScheduleResultItem, index: Int) -> some View {
        let session = app.sessions.first(where: { $0.sessionId == item.targetSessionId })
        let running = session?.running == true
        let title = item.displayTitle
        let delivered = Self.displayTime(item.deliveredAt)
        let prompt = (item.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionTitle = (session?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            guard let sid = item.targetSessionId, !sid.isEmpty else {
                app.toast(L10n.t("这条运行记录没有关联会话"), tone: .amber)
                return
            }
            Task { await app.openSession(sid) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill((running ? Palette.amber : Palette.green).opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: running ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill")
                            .font(Font.dshScaled(size: 14, weight: .semibold))
                            .foregroundStyle(running ? Palette.amber : Palette.green)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(Font.dshScaled(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.text)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Pill(text: running ? L10n.t("运行中") : L10n.t("已触发"), tone: running ? .amber : .green)
                        }
                        HStack(spacing: 5) {
                            Image(systemName: "calendar.badge.clock").font(Font.dshScaled(size: 9.5))
                            Text(item.kindLabel)
                            Text("·")
                            Text(delivered.isEmpty ? "—" : delivered)
                        }
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 10.5, weight: .bold))
                        .foregroundStyle(Palette.faint)
                        .padding(.top, 6)
                }
                if !prompt.isEmpty {
                    Text(prompt)
                        .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.muted)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.bubble.right.fill").font(Font.dshScaled(size: 9.5))
                    Text(sessionTitle.isEmpty ? L10n.t("查看运行会话") : L10n.f("运行会话：%@", sessionTitle))
                    Spacer(minLength: 4)
                    Text(L10n.t("查看结果"))
                        .font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk)
                }
                .font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("schedule.result.\(index)")
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let out: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MM-dd HH:mm"; return f
    }()

    private static func displayTime(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        guard let d = isoFrac.date(from: raw) ?? iso.date(from: raw) else { return raw }
        if Calendar.current.isDateInToday(d) {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
            return L10n.f("今天 %@", f.string(from: d))
        }
        if Calendar.current.isDateInYesterday(d) {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
            return L10n.f("昨天 %@", f.string(from: d))
        }
        return out.string(from: d)
    }
}
