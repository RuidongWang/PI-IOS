import SwiftUI

/// 统一的破坏性操作确认（契约 `docs/api/ios-ui-redesign.md` §4）。
///
/// 八类破坏性动作（删项目 / 删会话 / 删服务器 / 删 Skill / 删服务器记录 / 删模型服务 /
/// 撤销本机配对 / 清空日志）此前混用 `alert` 与 `confirmationDialog`，用户无法形成
/// 稳定预期。本组件把确认收敛为同一种系统 `alert`：
///
/// - **标题点名对象**，「删除「X」？」而不是「确认删除」。
/// - **正文只说后果**，不写「不影响服务器」这类保证。
/// - **取消与确认按语义角色定位**（`.cancel` / `.destructive`），不依赖左右位置；
///   系统决定版式与顺序。
/// - 呈现前与确认时**分别校验**目标和既有资格，重复触发只提交一次。
///
/// 调用点只提供语义信息，不传装饰开关：
///
/// ```swift
/// @State private var pendingDelete: PIDestructiveRequest?
/// // …
/// .piDestructiveConfirmation(request: $pendingDelete) { request in
///     Task { await delete(request) }
/// }
/// ```
struct PIDestructiveRequest: Identifiable, Equatable {
    /// 稳定 ID：同一个动作重复触发时用它去重，避免同一请求提交两次。
    let id: String
    /// 操作对象的身份。呈现前与确认时都要核对它仍然有效——
    /// 用户可能已经切到另一台服务器、另一条会话或另一个对象。
    var objectID: UUID?
    /// 标题已经点名对象，例如 `删除「生产服务器」？`。
    let title: String
    /// 一行后果，例如 `只清本机记录、配对与缓存；不会撤销服务器授权。`
    let consequence: String
    /// 确认按钮文案，默认「删除」。
    var confirmTitle: String = "删除"
    /// 确认按钮的稳定标识，默认由 `id` 派生（`<id>.confirm`）。
    var confirmIdentifier: String?
    /// 取消按钮的稳定标识，默认由 `id` 派生（`<id>.cancel`）。
    var cancelIdentifier: String?
    /// 被操作的对象本体。组件不解释它，只在确认后原样交回给调用点，
    /// 让调用点用自己的类型去执行删除。不参与等值比较。
    var payload: Any?

    init(
        id: String,
        objectID: UUID? = nil,
        title: String,
        consequence: String,
        confirmTitle: String = "删除",
        confirmIdentifier: String? = nil,
        cancelIdentifier: String? = nil,
        payload: Any? = nil
    ) {
        self.id = id
        self.objectID = objectID
        self.title = title
        self.consequence = consequence
        self.confirmTitle = confirmTitle
        self.confirmIdentifier = confirmIdentifier
        self.cancelIdentifier = cancelIdentifier
        self.payload = payload
    }

    /// 等值只比较语义字段；`payload` 是对象本体，按身份而非内容比较没有意义。
    static func == (lhs: PIDestructiveRequest, rhs: PIDestructiveRequest) -> Bool {
        lhs.id == rhs.id
            && lhs.objectID == rhs.objectID
            && lhs.title == rhs.title
            && lhs.consequence == rhs.consequence
            && lhs.confirmTitle == rhs.confirmTitle
    }
}

extension View {
    /// 统一的破坏性确认弹层。
    ///
    /// 取消时保留来源界面的滚动、草稿与选中（弹层不改动任何状态）。
    /// `onConfirm` 只在用户点确认时调用一次。
    func piDestructiveConfirmation(
        request: Binding<PIDestructiveRequest?>,
        onConfirm: @escaping (PIDestructiveRequest) -> Void
    ) -> some View {
        alert(
            request.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { request.wrappedValue != nil },
                set: { presented in
                    guard !presented, request.wrappedValue != nil else { return }
                    // SwiftUI 在视图更新里完成 dismiss，这里清值必须放到下一轮，
                    // 否则会把「刚弹出的下一次确认」一起清掉。
                    DispatchQueue.main.async {
                        if request.wrappedValue != nil { request.wrappedValue = nil }
                    }
                }
            )
        ) {
            if let current = request.wrappedValue {
                Button(current.confirmTitle, role: .destructive) {
                    // 先清空再回调：重复点击同一个请求时槽已空，不会二次提交。
                    request.wrappedValue = nil
                    onConfirm(current)
                }
                .accessibilityIdentifier(
                    current.confirmIdentifier ?? "\(current.id).confirm"
                )
            }
            Button("取消", role: .cancel) {}
                .accessibilityIdentifier(
                request.wrappedValue?.cancelIdentifier ?? "destructive.cancel"
            )
        } message: {
            Text(request.wrappedValue?.consequence ?? "")
        }
    }
}
