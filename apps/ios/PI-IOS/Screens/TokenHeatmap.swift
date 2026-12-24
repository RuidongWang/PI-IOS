import SwiftUI

/// 一列一周，从周一排到周日。保留方格的可读尺寸，打开时定位最近有记录的日期。
struct TokenHeatmap: View {
    let days: [TokenActivity.Period]
    let calendar: Calendar
    let selection: Int
    let select: (Int) -> Void

    @ScaledMetric(relativeTo: .caption) private var unit: CGFloat = 16
    private var pitch: CGFloat { min(unit, 26) }
    private var leading: Int { (calendar.component(.weekday, from: days[0].start) + 5) % 7 }
    private var columns: Int { (leading + days.count + 6) / 7 }

    var body: some View {
        let peak = days.map(\.amount).max() ?? 0
        HStack(alignment: .top, spacing: PISpacing.s8) {
            VStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { weekday in
                    Text(weekday).frame(height: pitch)
                }
            }
            .accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<columns, id: \.self) { column in
                            let first = column * 7 - leading
                            VStack(alignment: .leading, spacing: PISpacing.s8) {
                                VStack(spacing: 0) {
                                    ForEach(first..<(first + 7), id: \.self) { index in
                                        cell(index, peak: peak)
                                    }
                                }
                                monthLabel(first: first)
                            }
                            .id(column)
                        }
                    }
                    .padding(.trailing, trailingInset)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.trailing)
                .onAppear { proxy.scrollTo((selection + leading) / 7) }
                .onChange(of: selection) { _, position in proxy.scrollTo((position + leading) / 7) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("tokens.heatmap")
        .accessibilityLabel("每日 Token 热力图")
        .accessibilityValue(days[selection].start.formatted(date: .abbreviated, time: .omitted) + "，" + days[selection].usage.total.formatted())
        .accessibilityAdjustableAction { adjustment in
            let index = selection + (adjustment == .increment ? 1 : -1)
            if days.indices.contains(index) { select(index) }
        }
        .font(PIFont.metaSmall).foregroundStyle(PIColor.text3)
        HStack(spacing: PISpacing.s4) {
            Spacer()
            Text("少")
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3).fill(shade(level)).frame(width: 11, height: 11)
            }
            Text("多")
        }
        .font(PIFont.metaSmall).foregroundStyle(PIColor.text3).accessibilityHidden(true)
    }

    @ViewBuilder private func cell(_ index: Int, peak: Double) -> some View {
        if days.indices.contains(index) {
            let value = days[index].amount
            let level = value > 0 && peak > 0 ? Int(ceil(sqrt(value / peak) * 4)) : 0
            let shape = RoundedRectangle(cornerRadius: pitch * 0.22, style: .continuous)
            shape.fill(shade(level))
                .overlay {
                    if index == selection { shape.strokeBorder(PIColor.text, lineWidth: 1.5) }
                }
                .padding(1.5).frame(width: pitch, height: pitch)
                .contentShape(Rectangle())
                .onTapGesture { select(index) }
        } else {
            Color.clear.frame(width: pitch, height: pitch)
        }
    }

    private func shade(_ level: Int) -> Color {
        level == 0 ? PIColor.surface2 : PIColor.accent.opacity(Double(level) * 0.25)
    }

    private var trailingInset: CGFloat {
        let lastDay = calendar.component(.day, from: days[days.count - 1].start)
        return lastDay < 14 ? 2 * pitch : PISpacing.s4
    }

    private func monthLabel(first: Int) -> some View {
        let start = max(first, 0)
        let end = min(first + 7, days.count)
        let month = days[start..<end].first { calendar.component(.day, from: $0.start) == 1 }
        return Color.clear.frame(width: pitch, height: pitch)
            .overlay(alignment: .leading) {
                if let month {
                    Text("\(calendar.component(.month, from: month.start))月").fixedSize()
                }
            }
    }
}
