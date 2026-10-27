//
//  MainTabView.swift
//  1PanelClient
//
//  底部三段式结构（对齐 1Panel 官方 App）：
//    1. 首页   - OverviewTab（资源卡片 + 实时监控 + 系统信息，顶栏进入服务器管理）
//    2. 管理   - ManageTab（应用/网站/容器/计划任务等列表式入口）
//    3. 设置   - SettingsTab（常规 / 安全 / 关于）
//
//  双形态导航（iPad 适配，自绘侧栏方案）：
//    - tabContent 恒为 ZStack 首子视图（三 Tab 保活切换），regular 时侧栏以兄弟
//      图层叠加、内容 leading padding 收窄；尺寸类翻转不换分支、不重建导航树
//    - 窗口三段式：≥800 完整侧栏 / 600-800 图标栏 / <600 底部 Tab 栏
//      （iPhone Max 横屏 regular 同样走侧栏，内容收窄逻辑与 iPad 一致）
//

import SwiftUI
import Combine

/// 键盘快捷键（Cmd+1/2/3）请求切换 Tab；由 _PanelClientApp 的 .commands 发出
extension Notification.Name {
    static let selectAppTab = Notification.Name("selectAppTab")
}

struct MainTabView: View {
    @StateObject private var manager = ServerManager.shared
    /// 设置 Tab 图标红点（有新版本）：三形态（底部栏/侧栏/图标栏）共用一个判定
    @ObservedObject private var updater = AppUpdateChecker.shared
    @State private var selectedTab: AppTab = .overview
    /// OverviewTab 卡片点击待跳转的 ManageItem；ManageTab 监听此值并自动 push
    @State private var pendingManageItem: ManageItem?
    /// 三个 Tab 的导航路径都由这里持有（path 驱动，底部栏可见性由计数直接推导）：
    /// ① iPad 窗口缩放跨尺寸类时双形态分支互换会重建整棵导航树，路径留在子视图
    ///    @State 里会丢栈跳回根页；② 子视图用 isPresented 绑定导航时，iOS 26 上
    ///    back 返回后绑定写回延迟甚至丢失，栏位状态会卡死（见 showTabBar 注释）。
    ///    首页栈用类型化数组：切换服务器时需检视栈内容保留服务器管理页
    @State private var manageNavPath = NavigationPath()
    @State private var overviewNavPath: [OverviewRoute] = []
    @State private var settingsNavPath = NavigationPath()
    /// regular 侧栏折叠开关（收起为图标栏），跨启动持久化；compact 下无侧栏不生效
    @AppStorage("main.sidebarCollapsed") private var sidebarCollapsed = false
    /// 窗口宽度（Stage Manager 缩放实时更新）：三段式形态——
    /// ≥800 完整侧栏 / 600-800 自动收为图标栏 / <600 无侧栏走底部 Tab 栏。
    /// 侧栏固定宽度是系统惯例（内容区吸收缩放），加图标栏中间档让缩放有过渡
    @State private var windowWidth: CGFloat = 1024
    /// 窄窗口下用户在图标栏显式点「展开」：临时覆盖自动收起，回到宽窗口即清除
    @State private var narrowExpandRequested = false

    @Environment(\.horizontalSizeClass) private var hSize
    /// 「减弱动态效果」：Tab 栏滑入/侧栏收展动画退化为淡入淡出或直接布局
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 底部栏可见性 = 当前 Tab 的导航栈在根页面，直接由路径计数计算（不镜像成
    /// @State、无需对账 Timer）。此前首页/设置沿用 navigationDestination
    /// (isPresented:) + onChange 同步 atRoot：iOS 26 上 back 返回后绑定写回
    /// 延迟甚至丢失，onChange 收不到 pop，atRoot 卡在 false → 首页/设置底部栏
    /// 丢失（与 eefa651 管理 Tab 修复同源的 bug）。路径计数是唯一真源，写回
    /// 延迟抵达时 @State 变更自然触发重算，栏位随之回归
    private var showTabBar: Bool {
        switch selectedTab {
        case .overview: return overviewNavPath.count == 0
        case .manage:   return manageNavPath.count == 0
        case .settings: return settingsNavPath.count == 0
        }
    }

    var body: some View {
        rootContent
            // 切换/移除当前服务器时收拢导航栈：栈内页面（升级日志等）的 VM 与
            // path 里存的值（网站等模型，ID 按服务器自增）都绑旧服务器，带着新
            // VM 操作旧 id 会误伤新服务器上的数据。但服务器管理页按 manager
            // 实时列表渲染、切换/编辑服务器正是它的核心操作，保留在栈内，
            // 否则每切一台就被弹回首页无法连续操作
            .onChange(of: manager.currentServerID) { _, _ in
                manageNavPath = NavigationPath()
                if manager.currentServerID == nil {
                    // 全部移除（回到欢迎页）：整栈清空
                    overviewNavPath = []
                } else {
                    overviewNavPath = overviewNavPath.filter {
                        if case .servers = $0 { return true }
                        return false
                    }
                }
            }
            // App 更新静默检查（与服务器无关，欢迎页也检查）：24h 节流在
            // checker 内判定，失败静默——角标由缓存或本次结果驱动
            .task { await AppUpdateChecker.shared.autoCheckIfDue() }
    }

    /// 双形态统一结构：tabContent 是 ZStack 的恒定首子视图，尺寸类翻转时不换分支、
    /// 不重建导航树——isPresented 推入、表单草稿、滚动位置全部保留，规避
    /// NavigationSplitView 分支互换的一整类重建 bug。
    /// regular 时侧栏以 ZStack 兄弟图层叠加，内容用 leading padding 真实收窄
    /// （不能用 safeAreaInset(edge: .leading)：UIKit 只传播纵向安全区，
    /// NavigationStack 里的 List/Form 会无视横向内缩、被侧栏盖住）
    @ViewBuilder
    private var rootContent: some View {
        if manager.current == nil {
            WelcomeView(manager: manager)
        } else {
            ZStack(alignment: .leading) {
                tabContent
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !sidebarVisible && showTabBar {
                            BottomTabBar(selectedTab: $selectedTab,
                                         settingsBadge: updater.updateAvailable)
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(Motion.standard, value: showTabBar)
                    .padding(.leading, sidebarVisible ? currentSidebarWidth : 0)

                if sidebarVisible {
                    if useRail {
                        sidebarRail
                            .transition(.opacity)
                    } else {
                        sidebar
                            .transition(.opacity)
                    }
                }
            }
            // 「减弱动态效果」开启时侧栏收展/Tab 栏滑入退化为纯布局变化，不动画
            .animation(reduceMotion ? nil : Motion.standard, value: hSize)
            .animation(reduceMotion ? nil : Motion.standard, value: sidebarVisible)
            .animation(reduceMotion ? nil : Motion.standard, value: useRail)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                windowWidth = width
                if width >= 800 {
                    narrowExpandRequested = false
                }
            }
        }
    }

    /// 三个 Tab 的保活容器（双形态共用）：ZStack + opacity 切换，切回时状态不丢
    private var tabContent: some View {
        ZStack {
            OverviewTab(
                manager: manager,
                selectedTab: $selectedTab,
                navPath: $overviewNavPath,
                onSelectManageItem: { item in
                    // 先提交 Tab 切换这一帧，下一拍再投递跳转目标——与切 Tab
                    // 同帧发生多次导航更新会触发 NavigationRequestObserver 警告
                    selectedTab = .manage
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        // 0.1s 窗口内用户已切走管理 Tab：放弃投递，
                        // 避免静默改写其导航栈、丢弃当前浏览位置
                        guard selectedTab == .manage else { return }
                        pendingManageItem = item
                    }
                }
            )
            .opacity(selectedTab == .overview ? 1 : 0)
            .allowsHitTesting(selectedTab == .overview)

            ManageTab(
                manager: manager,
                navPath: $manageNavPath,
                initialItem: $pendingManageItem
            )
            .opacity(selectedTab == .manage ? 1 : 0)
            .allowsHitTesting(selectedTab == .manage)

            SettingsTab(navPath: $settingsNavPath)
                .opacity(selectedTab == .settings ? 1 : 0)
                .allowsHitTesting(selectedTab == .settings)
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectAppTab)) { note in
            if let tab = note.object as? AppTab {
                withAnimation(Motion.fast) {
                    selectedTab = tab
                }
            }
        }
    }

    /// regular 下侧栏当前是否显示（尺寸类为 regular 且窗口宽度放得下）
    private var sidebarVisible: Bool {
        hSize == .regular && windowWidth >= 600
    }

    /// 窗口偏窄时自动收为图标栏（用户显式展开可临时覆盖）
    private var autoRail: Bool { windowWidth < 800 }

    private var useRail: Bool {
        if sidebarCollapsed { return true }
        return autoRail && !narrowExpandRequested
    }

    /// regular 侧栏：手绘平铺行（不用系统 List——iOS 26 sidebar 样式会带
    /// 分组容器包裹感与行间分隔线，旧 NavigationSplitView 侧栏没有这些）。
    /// 顶部 44pt 标题栏与 Stage Manager 窗口控制胶囊同行（胶囊覆盖左端空白），
    /// 「1Panel」居中，选中行仅轻着色，底部带折叠开关，收起后切换为
    /// sidebarRail 图标栏，背景上下出血铺满全高
    private var sidebar: some View {
        VStack(spacing: 0) {
            Text(L10n.t("1Panel"))
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 44)

            sidebarRow(.overview, title: L10n.t("首页"), icon: "house")
            sidebarRow(.manage, title: L10n.t("管理"), icon: "list.bullet.rectangle.portrait")
            sidebarRow(.settings, title: L10n.t("设置"), icon: "gearshape",
                       badge: updater.updateAvailable)

            Spacer()

            Divider()
            Button {
                Haptic.selection()
                sidebarCollapsed = true
                narrowExpandRequested = false
            } label: {
                Label(L10n.t("收起侧栏"), systemImage: "sidebar.leading")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.bottom, 4)
        }
        .frame(width: Self.sidebarWidth)
        .background {
            Rectangle()
                .fill(.bar)
                // leading 一并出血：iPhone Max 横屏 regular 下刘海侧有 ~62pt 安全区，
                // 只纵向出血会在侧栏左缘露出一条窗口底色竖带
                .ignoresSafeArea(.container, edges: [.top, .bottom, .leading])
        }
    }

    /// 侧栏平铺行：图标 + 标题，选中态整行轻着色（无容器包裹、无分隔线）
    private func sidebarRow(_ tab: AppTab, title: String, icon: String,
                            badge: Bool = false) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            Haptic.selection()
            selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(.callout))
                    .symbolRenderingMode(.hierarchical)
                    .tabBadgeDot(badge)
                    .frame(width: 24)
                Text(title)
                    .font(.body)
                Spacer()
            }
            .foregroundStyle(isSelected ? Color.accentColor : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: Radius.small)
                        .fill(Color.accentColor.opacity(0.12))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityValue(badge ? L10n.t("新版本") : "")
        .padding(.horizontal, 8)
    }

    /// 收起态的图标栏：仅保留三个 Tab 图标（可切换）+ 底部展开开关
    private var sidebarRail: some View {
        VStack(spacing: 4) {
            railButton(.overview, title: L10n.t("首页"), icon: "house")
            railButton(.manage, title: L10n.t("管理"), icon: "list.bullet.rectangle.portrait")
            railButton(.settings, title: L10n.t("设置"), icon: "gearshape",
                       badge: updater.updateAvailable)

            Spacer()

            Button {
                Haptic.selection()
                sidebarCollapsed = false
                // 窗口还窄时显式展开属于临时覆盖，回到宽窗口自动恢复正常逻辑
                if autoRail { narrowExpandRequested = true }
            } label: {
                Image(systemName: "sidebar.trailing")
                    .font(.system(.callout).weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("展开侧栏"))
            .padding(.bottom, 8)
        }
        // 顶部让出与侧栏标题栏等高的区域（Stage Manager 胶囊同行区）
        .padding(.top, 44)
        .frame(width: Self.railWidth)
        .background {
            Rectangle()
                .fill(.bar)
                // leading 一并出血：iPhone Max 横屏 regular 下刘海侧有 ~62pt 安全区，
                // 只纵向出血会在侧栏左缘露出一条窗口底色竖带
                .ignoresSafeArea(.container, edges: [.top, .bottom, .leading])
        }
    }

    private func railButton(_ tab: AppTab, title: String, icon: String,
                            badge: Bool = false) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            Haptic.selection()
            selectedTab = tab
        } label: {
            Image(systemName: icon)
                .font(.system(.body))
                .symbolRenderingMode(.hierarchical)
                .tabBadgeDot(badge)
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .frame(width: 40, height: 40)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Radius.small)
                            .fill(Color.accentColor.opacity(0.12))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityValue(badge ? L10n.t("新版本") : "")
        .padding(.vertical, 2)
    }

    /// regular 下侧栏当前占用的宽度（展开 320 / 图标栏 64）；compact 无侧栏
    private var currentSidebarWidth: CGFloat {
        useRail ? Self.railWidth : Self.sidebarWidth
    }

    private static let sidebarWidth: CGFloat = 320
    private static let railWidth: CGFloat = 64
}

// MARK: - 自定义底部 Tab 栏

private struct BottomTabBar: View {
    @Binding var selectedTab: AppTab
    /// 设置 Tab 图标红点（有新版本）
    var settingsBadge: Bool = false

    var body: some View {
        HStack(spacing: 0) {
            tabItem(.overview, title: L10n.t("首页"), icon: "house")
            tabItem(.manage, title: L10n.t("管理"), icon: "list.bullet.rectangle.portrait")
            tabItem(.settings, title: L10n.t("设置"), icon: "gearshape", badge: settingsBadge)
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(.bar)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private func tabItem(_ tab: AppTab, title: String, icon: String,
                         badge: Bool = false) -> some View {
        let isSelected = selectedTab == tab
        Button {
            Haptic.selection()
            withAnimation(Motion.fast) {
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(.title3))
                    .symbolRenderingMode(.hierarchical)
                    .tabBadgeDot(badge)
                Text(title)
                    .font(.system(.caption2))
            }
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityValue(badge ? L10n.t("新版本") : "")
    }
}

// MARK: - Tab 图标红点

private extension View {
    /// 图标右上角 8pt 红点（设置 Tab 有新版本时显示）。只负责视觉，无障碍播报由
    /// 调用方在 Button 层用 accessibilityValue 补——Button 合并子元素时会丢弃内层 value
    func tabBadgeDot(_ show: Bool) -> some View {
        overlay(alignment: .topTrailing) {
            if show {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .offset(x: 3, y: -3)
            }
        }
    }
}

enum AppTab: Hashable {
    case overview
    case manage
    case settings
}

/// 首次启动欢迎页（无服务器时显示）
struct WelcomeView: View {
    @ObservedObject var manager: ServerManager
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()

                Image(systemName: "server.rack")
                    .font(.panelScaled(80))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text(L10n.t("1Panel Client"))
                        .font(.largeTitle.bold())
                    Text(L10n.t("管理你的 1Panel 服务器"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    showAdd = true
                } label: {
                    Label(L10n.t("添加服务器"), systemImage: "plus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 40)
                .padding(.bottom, 40)
            }
            .contentWidthLimit(420)
            .navigationTitle(L10n.t(""))
            .sheet(isPresented: $showAdd) {
                ServerEditView(manager: manager)
            }
        }
    }
}
