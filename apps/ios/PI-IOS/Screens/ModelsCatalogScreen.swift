import SwiftUI
import PIiOSCore
import PIiOSNet

/// 设置 → 服务器 → 模型服务 → 模型元数据。
///
/// 目录数据来自 `https://models.dev/api.json`。App 内置一份快照；
/// 这里允许用户手动重新下载并写入本机缓存，下次启动继续使用。
struct ModelsCatalogScreen: View {
    @EnvironmentObject private var catalogStore: ModelsDevCatalogStore

    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                overviewSection
                sourceSection
                actionSection
                if let statusMessage {
                    PIInlineMessage(kind: .success, text: statusMessage)
                        .accessibilityIdentifier("modelsCatalog.status")
                }
                if let errorMessage {
                    PIInlineMessage(kind: .danger, text: errorMessage)
                        .accessibilityIdentifier("modelsCatalog.error")
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s8)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("模型元数据")
        .task {
            await catalogStore.loadIfNeeded()
        }
    }

    private var overviewSection: some View {
        PIGroup("目录状态") {
            PIListRow(
                title: "来源",
                value: sourceText,
                icon: "shippingbox",
                isReadOnly: true,
                showsDivider: true
            )
            .accessibilityIdentifier("modelsCatalog.source")
            PIListRow(
                title: "覆盖范围",
                value: coverageText,
                icon: "square.stack.3d.up",
                isReadOnly: true,
                showsDivider: true
            )
            .accessibilityIdentifier("modelsCatalog.coverage")
            PIListRow(
                title: "更新时间",
                value: updatedText,
                icon: "clock",
                isReadOnly: true,
                showsDivider: false
            )
            .accessibilityIdentifier("modelsCatalog.updatedAt")
        }
    }

    private var sourceSection: some View {
        PIGroup("数据来源") {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                Text(ModelsDevCatalogStore.remoteURL.absoluteString)
                    .font(PIFont.metaMono)
                    .foregroundStyle(PIColor.text2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("modelsCatalog.sourceURL")
                Text("更新只影响之后获取或导入模型时的默认参数，不会改写已经保存的模型配置。")
                    .font(PIFont.caption)
                    .foregroundStyle(PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning = catalogStore.snapshot.warning {
                    PIInlineMessage(kind: .warning, text: warning)
                        .accessibilityIdentifier("modelsCatalog.warning")
                }
            }
            .padding(PISpacing.s16)
        }
    }

    private var actionSection: some View {
        PIGroup {
            VStack(spacing: PISpacing.s12) {
                PIPrimaryButton(
                    title: isWorking ? "正在更新…" : "立即更新",
                    isEnabled: !isWorking
                ) {
                    Task { await update() }
                }
                .accessibilityIdentifier("modelsCatalog.update")
                PISecondaryButton(
                    title: "恢复内置快照",
                    isEnabled: !isWorking && catalogStore.snapshot.source == .downloaded
                ) {
                    Task { await resetToBundled() }
                }
                .accessibilityIdentifier("modelsCatalog.reset")
            }
            .padding(PISpacing.s16)
        }
    }

    private var sourceText: String {
        switch catalogStore.snapshot.source {
        case .bundled:
            return "App 内置快照"
        case .downloaded:
            return "已下载"
        }
    }

    private var coverageText: String {
        guard let providers = catalogStore.snapshot.providerCount,
              let models = catalogStore.snapshot.modelCount
        else { return "载入中…" }
        return "\(providers) 个服务 · \(models) 个模型"
    }

    private var updatedText: String {
        guard let date = catalogStore.snapshot.updatedAt else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func update() async {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        defer { isWorking = false }

        do {
            try await catalogStore.refresh()
            statusMessage = "已更新到 models.dev 最新目录。"
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    private func resetToBundled() async {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        defer { isWorking = false }

        do {
            try await catalogStore.resetToBundled()
            statusMessage = "已恢复 App 内置快照。"
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}
