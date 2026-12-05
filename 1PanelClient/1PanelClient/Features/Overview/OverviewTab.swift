//
//  OverviewTab.swift
//  1PanelClient
//

import SwiftUI
import Combine

/// 首页导航路由（path 驱动；不用 isPresented 绑定——iOS 26 上 back 返回后
/// 绑定写回延迟甚至丢失，MainTabView 依路径计数推导底部栏可见性会失步）。
/// internal + 类型化数组（而非 NavigationPath）：MainTabView 需在切换服务器时
/// 检视栈内容以保留服务器管理页（服务器切换正是该页的核心操作），
/// NavigationPath 不暴露元素无法检视
enum OverviewRoute: Hashable {
    case servers
    case upgradeLog
}

struct OverviewTab: View {
    @ObservedObject var manager: ServerManager
    @Binding var selectedTab: AppTab
    /// 导航路径由 MainTabView 持有（跨尺寸类重建不丢栈）；底部栏可见性由计数推导
    @Binding var navPath: [OverviewRoute]
    @StateObject private var vm: OverviewViewModel
    /// 多机管理切换的当前节点名（nil=local），工具栏提示当前展示的是哪个节点的数据
    @State private var currentNodeName: String? = nil
    /// New 徽标点开的「本次更新速览」sheet（新版本 + 更新说明 + 一键升级）
    @State private var showPanelUpdate = false

    /// 卡片点击回调：传递具体 ManageItem，由 MainTabView 跨 Tab 跳转到管理详情
    var onSelectManageItem: ((ManageItem) -> Void)? = nil

    /// iPad 适配：网格列数随尺寸类切换
    @Environment(\.horizontalSizeClass) private var hSize

    init(
        manager: ServerManager,
        selectedTab: Binding<AppTab> = .constant(.overview),
        navPath: Binding<[OverviewRoute]> = .constant([]),
        onSelectManageItem: ((ManageItem) -> Void)? = nil
    ) {
        self.manager = manager
        self._selectedTab = selectedTab
        self._navPath = navPath
        self.onSelectManageItem = onSelectManageItem
        let server = manager.current ?? ServerConfig(name: "", baseURL: "", apiKey: "")
        _vm = StateObject(wrappedValue: OverviewViewModel(server: server))
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(spacing: 16) {
                    if vm.isLoading && !vm.hasData {
                        LoadingStateView()
                    } else if let base = vm.base, base.hostname != nil {
                        fullDashboard(base)
                    } else {
                        fallbackView
                    }
                }
                .padding()
                .contentWidthLimit(960)
            }
            // TabBar 上方留白：与管理页 contentMargins 同一机制、同一数值
            .contentMargins(.bottom, 60, for: .scrollContent)
            .refreshable {
                await vm.refresh()
            }
            // 服务器信息栏吸顶（safeAreaInset）：iOS 26 principal 工具栏项是居中
            // 自适应宽度的胶囊，无法与滚动内容左右对齐；改为自绘吸顶栏，
            // 与正文同款 .padding + contentWidthLimit 后图标/切换按钮与卡片严格对齐
            .safeAreaInset(edge: .top, spacing: 0) {
                Button {
                    navPath.append(OverviewRoute.servers)
                } label: {
                    // 服务器图标靠左 → 名称/链接左对齐 → 切换按钮靠右（整行可点）
                    HStack(spacing: 10) {
                        ServerInfoIcon()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(manager.current?.name ?? L10n.t("未连接"))
                                .font(.headline)
                                .lineLimit(1)
                            HStack(spacing: 3) {
                                if let node = currentNodeName, !node.isEmpty {
                                    Text(verbatim: "· \(node)")
                                        .foregroundStyle(.blue)
                                }
                                Text(manager.current?.normalizedBaseURL ?? "")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        ServerSwitchIcon()
                    }
                    .padding(.horizontal, 16)
                    .contentWidthLimit(960)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(.bar)
            }
            // 本页空标题导航栏让位给自绘吸顶栏；推入的服务器/升级页有各自导航栏，
            // toolbar 修饰符只作用于当前视图，不影响推入页
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: OverviewRoute.self) { route in
                switch route {
                case .servers:
                    ServersView(manager: manager)
                case .upgradeLog:
                    if let server = manager.current {
                        PanelUpgradeView(server: server, currentVersion: vm.settingInfo?.systemVersion, upgradeInfo: vm.upgradeInfo)
                    }
                }
            }
            // New 徽标的本次更新速览：数据直接用首页已有的 upgradeInfo/settingInfo，
            // 打开即显示（不loading）；面板在网页端升级后回 App 切 Tab 会自动重查刷新徽标
            .sheet(isPresented: $showPanelUpdate) {
                if let server = manager.current, let info = vm.upgradeInfo,
                   info.hasUpdate(comparedTo: vm.settingInfo?.systemVersion) {
                    PanelUpdateSheet(
                        server: server,
                        currentVersion: vm.settingInfo?.systemVersion,
                        upgradeInfo: info
                    ) {
                        // 先收 sheet 再 push（0.35s 统一错峰口径：sheet 未收完时推页会有转场叠加掉帧）
                        showPanelUpdate = false
                        Task {
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            navPath.append(OverviewRoute.upgradeLog)
                        }
                    }
                }
            }
        }
        .task {
            currentNodeName = manager.current.flatMap { NodeScope.current(for: $0.id) }
            await vm.refresh()
        }
        // 多机管理切换节点后：首页数据整体属于「当前节点」，重建 ViewModel 清缓存并重查
        // （首页只在首次出现/下拉时全量刷新，Tab 常驻期间切换节点不会自动触发）
        .onReceive(NotificationCenter.default.publisher(for: NodeScope.changeNotification)) { _ in
            currentNodeName = manager.current.flatMap { NodeScope.current(for: $0.id) }
            if let server = manager.current {
                vm.switchServer(server)
                Task { await vm.refresh() }
            }
        }
        // 切回首页 Tab 时刷新应用卡片的可更新数：
        // 应用升级/忽略/卸载都在管理 Tab 完成，不刷新的话角标要等下拉才更新
        .onChange(of: selectedTab) { _, tab in
            if tab == .overview {
                Task {
                    // 轻量刷新统一走 5 秒节流（对齐各页面 autoRefresh 口径）：
                    // 应用角标 + 资源卡数量（增删发生在管理 Tab 或网页端）+ 面板信息/New 徽标
                    await PageVMStore.shared.autoRefresh(vm: vm) {
                        // 三路轻量刷新互不依赖（角标/计数/面板信息），并行发出；
                        // 代数按端点各自独立，互不作废
                        async let badge: Void = vm.refreshAppUpdateCount()
                        async let panel: Void = vm.refreshPanelInfo()
                        await vm.refreshCounts()
                        await badge
                        await panel
                    }
                }
            }
        }
        // 实时监控独立轮询（审计 D1/D3）：仅首页 Tab 且处于根页面时运行——
        // 推入服务器页后由 ServersView 的全量轮询接管，避免对同一服务器同接口双发；
        // 前后台切换暂停，回前台/切回首页时立即补拉
        .adaptivePolling(interval: 5, fireImmediately: false, isActive: {
            selectedTab == .overview && navPath.count == 0
        }) {
            await vm.refreshCurrent()
        }
        // 服务器切换时（服务器页添加、切换）自动重建 ViewModel 并刷新
        .onChange(of: manager.currentServerID) {
            if let new = manager.current {
                vm.switchServer(new)
                Task { await vm.refresh() }
            }
        }
        // 当前服务器 API Key 变化时（冷启动 Keychain 补齐、编辑保存）同样重建，避免沿用旧 Key
        .onChange(of: manager.current?.apiKey ?? "") {
            if let new = manager.current {
                vm.switchServer(new)
                Task { await vm.refresh() }
            }
        }
    }

    // 完整仪表盘（dashboard/base/all/all 可用时）
    // 顺序对齐 1Panel 官方：资源卡片 → 实时监控 → 面板信息 → 系统信息
    @ViewBuilder
    private func fullDashboard(_ base: DashboardBase) -> some View {
        resourceStatsGrid(base)
        // 实时监控使用独立的 current 接口数据（优先），回退到 base.currentInfo
        if let cur = vm.currentInfo ?? base.currentInfo {
            monitorCards(cur: cur)
        }
        panelInfoCard
        systemCard(base)
    }
    // MARK: - 面板信息卡片（版本号等）

    /// 面板版本 ≠ 客户端适配基线（过高或过低均提示；正式版与 rc/beta 后缀不触发）
    private var panelVersionMismatch: Bool {
        guard let v = vm.settingInfo?.systemVersion, !v.isEmpty else { return false }
        return PanelVersionTools.compare(v, PanelVersionTools.adaptedBaseline) != .orderedSame
    }

    @ViewBuilder
    private var panelInfoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "info.circle")
                    .foregroundStyle(.tint)
                Text(L10n.t("面板信息"))
                    .font(.headline)
                Spacer()
                if vm.upgradeInfo?.hasUpdate(comparedTo: vm.settingInfo?.systemVersion) == true {
                    // 可更新徽标（中/英同款）：图标 + New，贴标题行右侧；
                    // 点击弹出本次更新速览（新版本 + 更新说明 + 一键升级，PanelUpdateSheet），
                    // 完整历史日志仍由下方版本号行进入
                    Button {
                        showPanelUpdate = true
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "arrowshape.up.circle")
                            Text(L10n.t("New"))
                        }
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                        // 扩命中区：caption 徽标本身远小于 44pt，向上下与左侧加不可见热区
                        .padding(.vertical, 4)
                        .padding(.leading, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            // 版本号行：可点击跳转版本更新日志
            HStack {
                Text(L10n.t("版本"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(vm.settingInfo?.systemVersion.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.t("未知"))
                    .foregroundStyle(.primary)
                if panelVersionMismatch {
                    // L0 版本感知：面板 ≠ 适配基线时温和提示（不阻断），点版本行可看更新日志
                    StatusBadge(text: L10n.f("客户端适配 %@", PanelVersionTools.adaptedBaseline), color: .secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                navPath.append(OverviewRoute.upgradeLog)
            }
            if let ip = vm.settingInfo?.systemIP, !ip.isEmpty {
                InfoRow(key: L10n.t("面板 IP"), value: ip, monospaced: true)
            }
            if let tz = vm.settingInfo?.timeZone, !tz.isEmpty {
                InfoRow(key: L10n.t("时区"), value: tz)
            }
            if let local = vm.settingInfo?.localTime, !local.isEmpty {
                InfoRow(key: L10n.t("本地时间"), value: local)
            }
            if let monitor = vm.settingInfo?.monitorStatus, !monitor.isEmpty {
                InfoRow(key: L10n.t("监控"), value: monitor == "enable" ? L10n.t("已启用") : L10n.t("已停用"))
            }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    // 回退视图（dashboard/base/all/all 失败时）
    @ViewBuilder
    private var fallbackView: some View {
        if let dev = vm.deviceInfo {
            deviceCard(dev)
        }
        if let os = vm.osInfo {
            osCard(os)
        }
        if let err = vm.errorMessage, vm.deviceInfo == nil && vm.osInfo == nil {
            ErrorBanner(message: err) { Task { await vm.refresh() } }
        }
    }

    // MARK: - 完整模式卡片

    private func systemCard(_ b: DashboardBase) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(.tint)
                Text(L10n.t("系统信息"))
                    .font(.headline)
            }
            Divider()
            InfoRow(key: L10n.t("主机名"), value: b.hostname ?? "-")
            InfoRow(key: L10n.t("版本"), value: b.prettyDistro ?? "-", monospaced: true)
            InfoRow(key: L10n.t("内核版本"), value: b.kernelVersion ?? "-", monospaced: true)
            InfoRow(key: L10n.t("系统类型"), value: b.kernelArch ?? "-")
            InfoRow(key: L10n.t("主机地址"), value: b.ipV4Addr ?? "-", monospaced: true)
            if let currentInfo = vm.currentInfo ?? b.currentInfo {
                if let startupTime = currentInfo.timeSinceUptime, !startupTime.isEmpty {
                    InfoRow(key: L10n.t("启动时间"), value: startupTime)
                }
                if let runningTime = currentInfo.runningTime {
                    InfoRow(key: L10n.t("运行时间"), value: runningTime.displayText)
                }
            }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    private func monitorCards(cur: DashboardCurrent) -> some View {
        let disks = cur.diskData ?? []

        return VStack(spacing: 12) {
            HStack {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .foregroundStyle(.tint)
                Text(L10n.t("状态"))
                    .font(.headline)
                Spacer()
                // 跳转 管理-监控（onSelectManageItem 机制）；chevron 表达「进入」语义
                Button {
                    onSelectManageItem?(.monitor)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.t("查看监控"))
            }

            // 负载 / CPU / 内存 + 各存储挂载点：统一网格平铺（iPad 按实际宽度自适应列数，
            // 竖屏侧栏挤压内容时固定 8 列格宽不足会导致圆环挤压重叠）
            LazyVGrid(columns: adaptiveGridColumns(compact: 4, minimum: 92, spacing: 4, horizontal: hSize), spacing: 12) {
                RingStatView(
                    percent: min(cur.loadUsagePercent ?? 0, 100),
                    color: .teal,
                    topText: String(format: "%.2f%%", cur.loadUsagePercent ?? 0),
                    bottomText: L10n.t("负载"),
                    footer: MetricFormat.f2(cur.load1),
                    compact: true
                )

                RingStatView(
                    percent: min(cur.cpuUsedPercent ?? 0, 100),
                    color: .blue,
                    topText: String(format: "%.2f%%", cur.cpuUsedPercent ?? 0),
                    bottomText: "CPU",
                    footer: L10n.f("%@ / %ld 核", MetricFormat.f2(cur.cpuUsed), cur.cpuTotal ?? 0),
                    compact: true
                )

                RingStatView(
                    percent: min(cur.memoryUsedPercent ?? 0, 100),
                    color: .purple,
                    topText: String(format: "%.2f%%", cur.memoryUsedPercent ?? 0),
                    bottomText: L10n.t("内存"),
                    footer: MetricFormat.usedOverTotal(cur.memoryUsed, cur.memoryTotal),
                    compact: true
                )

                ForEach(Array(disks.enumerated()), id: \.offset) { _, disk in
                    let pct = disk.usedPercent ?? 0
                    RingStatView(
                        percent: min(pct, 100),
                        color: .orange,
                        topText: String(format: "%.2f%%", pct),
                        bottomText: disk.path?.isEmpty == false ? disk.path! : L10n.t("存储"),
                        footer: MetricFormat.usedOverTotal(disk.used, disk.total),
                        compact: true
                    )
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
            .onTapGesture { tapManage(.monitor) }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    private func resourceStatsGrid(_ b: DashboardBase) -> some View {
        // 按实际宽度选列数（AdaptiveStatGrid）：竖屏 + 侧栏展开时内容区仅 ~514pt，
        // 固定 4 列会把「图标+标题+大数字」卡挤成 ~120pt 宽；不足 600 回落 2×2
        AdaptiveStatGrid(spacing: 12) {
            // 直达网站列表（跳过 管理-网站 Hub 中间层）
            Button { tapManage(.websiteList) } label: {
                StatCard(title: L10n.t("网站"), count: b.websiteNumber, icon: "globe", color: .green)
            }
            .buttonStyle(PressableCardStyle())

            Button { tapManage(.apps) } label: {
                StatCard(title: L10n.t("应用"), count: b.appInstalledNumber, icon: "app.badge", color: .blue, updateCount: vm.appUpdateCount)
            }
            .buttonStyle(PressableCardStyle())

            Button { tapManage(.database) } label: {
                StatCard(title: L10n.t("数据库"), count: b.databaseNumber, icon: "cylinder", color: .purple)
            }
            .buttonStyle(PressableCardStyle())

            Button { tapManage(.containers) } label: {
                StatCard(title: L10n.t("容器"), count: vm.containerCount, icon: "shippingbox", color: .indigo, customIcon: "icon-docker", isLoading: vm.isLoading)
            }
            .buttonStyle(PressableCardStyle())
        }
    }

    /// 点击资源卡片：优先用 onSelectManageItem 跨 Tab 打开管理详情；
    /// 回退方案：仅切到管理 Tab
    private func tapManage(_ item: ManageItem) {
        if let onSelectManageItem {
            onSelectManageItem(item)
        } else {
            selectedTab = .manage
        }
    }

    // MARK: - 回退模式卡片

    private func deviceCard(_ d: DeviceInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(.tint)
                Text(L10n.t("服务器信息"))
                    .font(.headline)
            }
            Divider()
            InfoRow(key: L10n.t("主机名"), value: d.hostname)
            InfoRow(key: L10n.t("时区"), value: d.timeZone)
            InfoRow(key: L10n.t("本地时间"), value: d.localTime)
            InfoRow(key: "NTP", value: d.ntp ?? "-")
            InfoRow(key: "DNS", value: d.dns.joined(separator: ", "))
            InfoRow(key: "Hosts", value: L10n.f("%ld 条", d.hosts.count))
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    private func osCard(_ os: OsInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "info.bubble")
                    .foregroundStyle(.tint)
                Text(L10n.t("系统详情"))
                    .font(.headline)
            }
            Divider()
            if let distro = os.prettyDistro, !distro.isEmpty {
                InfoRow(key: L10n.t("发行版"), value: distro)
            }
            if let p = os.platform, !p.isEmpty {
                InfoRow(key: L10n.t("平台"), value: "\(p) \(os.platformVersion ?? "")")
            }
            InfoRow(key: L10n.t("内核"), value: "\(os.kernelVersion ?? "-") (\(os.kernelArch ?? "-"))")
            if let size = os.diskSize {
                // 后端 diskSize 实为磁盘可用空间（base/os → diskInfo.Free），非总量
                InfoRow(key: L10n.t("可用空间"), value: formatBytes(size))
            }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    private func formatBytes(_ bytes: Int64?) -> String {
        let bytes = bytes ?? 0
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        if bytes < 1024 * 1024 * 1024 { return String(format: "%.2f MB", Double(bytes) / (1024 * 1024)) }
        return String(format: "%.2f GB", Double(bytes) / (1024 * 1024 * 1024))
    }
}

// MARK: - 子视图

/// 首页顶栏「切换服务器」图标（point.bottomleft.forward.to.arrow.triangle.scurvepath，
/// 次要色置于浅色圆底上，随明暗自适应）
struct ServerSwitchIcon: View {
    var body: some View {
        Image(systemName: "point.bottomleft.forward.to.arrow.triangle.scurvepath")
            .font(.panelScaled(11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 13, height: 13)
            .padding(3.5)
            .frame(width: 20, height: 20)
            .background(
                Circle()
                    .fill(Color.primary.opacity(0.08))
            )
    }
}

/// 首页顶栏「服务器」图标（server.rack，蓝色着色）
struct ServerInfoIcon: View {
    var body: some View {
        Image(systemName: "server.rack")
            .font(.panelScaled(19, weight: .medium))
            .foregroundStyle(.blue)
            .frame(width: 26, height: 26)
    }
}

/// 圆形进度指标：外圈圆环体现使用率，圆心上方显示百分比，下方显示标签，圆环正下方显示详情
struct RingStatView: View {
    let percent: Double
    let color: Color
    let topText: String      // 圆心上：百分比文本
    let bottomText: String   // 圆心下：标签（负载/CPU/内存/存储）
    let footer: String       // 圆环下方：具体使用情况/总数
    var compact: Bool = false // 紧凑模式（一排显示）

    var body: some View {
        let ringSize: CGFloat = compact ? 54 : 88
        let ringWidth: CGFloat = compact ? 6 : 10
        // 两位小数百分比（58.81%）较长，字号收紧 + 允许自动缩小避免圆环内溢出；
        // panelScaled 随 Dynamic Type 缩放（B2 口径，此处原为字面 10/13pt 漏网）
        let topFont: Font = compact
            ? .panelScaled(10, weight: .semibold, design: .rounded)
            : .panelScaled(13, weight: .semibold, design: .rounded)

        return VStack(spacing: compact ? 4 : 8) {
            ZStack {
                // 背景圆环
                Circle()
                    .stroke(color.opacity(0.15), lineWidth: ringWidth)
                // 进度圆环
                Circle()
                    .trim(from: 0, to: max(0.001, min(percent, 100) / 100))
                    .stroke(color,
                            style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Motion.standard, value: percent)
                // 圆心文字：上（%）+ 下（标签）
                VStack(spacing: compact ? 0 : 2) {
                    Text(topText)
                        .font(topFont)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(bottomText)
                        .font(.panelScaled(compact ? 9.5 : 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: ringSize, height: ringSize)

            // 圆环下方：具体使用情况/总数（空串不渲染——服务器行内复用时无 footer）
            if !footer.isEmpty {
                Text(footer)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: compact ? 14 : 28)
            }
        }
        .frame(maxWidth: .infinity)
        // VoiceOver：圆环图形无语义，合并为一个元素按「标签 + 百分比 + 明细」朗读
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bottomText) \(topText)\(footer.isEmpty ? "" : "，\(footer)")")
    }
}

/// 资源统计卡左上角图标：默认 SF Symbol，容器卡用内置 docker 鲸鱼图标（icon-docker）
struct StatCard: View {
    let title: String
    let count: Int?
    let icon: String
    let color: Color
    var updateCount: Int? = nil
    /// 覆盖 icon 的自定义图标（asset 名），非空时优先于 SF Symbol
    var customIcon: String? = nil
    /// count 尚未取到且正在请求中才显示转圈；请求失败后显示标题 +「—」，避免永久转圈
    var isLoading: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                iconView
                    .foregroundStyle(color)
                    .font(.title3)
                Spacer()
                if count == nil && isLoading {
                    ProgressView()
                        .scaleEffect(0.7)
                } else {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            HStack(alignment: .firstTextBaseline) {
                Text(count.map { "\($0)" } ?? "—")
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .monospacedDigit()
                Spacer()
                if let updates = updateCount, updates > 0 {
                    Text(L10n.f("%ld 个更新", updates))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    /// 自定义图标（docker.svg 鲸鱼）与 SF Symbol 同尺寸展示
    @ViewBuilder
    private var iconView: some View {
        if let customIcon {
            Image(customIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 26, height: 26)
        } else {
            Image(systemName: icon)
        }
    }
}

// MARK: - ViewModel

@MainActor
final class OverviewViewModel: ObservableObject {
    @Published var base: DashboardBase?
    @Published var osInfo: OsInfo?
    @Published var deviceInfo: DeviceInfo?
    @Published var settingInfo: SettingInfo?
    @Published var currentInfo: DashboardCurrent?   // 实时监控（独立接口）
    @Published var appUpdateCount: Int?              // 可更新应用数
    @Published var containerCount: Int?               // 容器总数（dashboard/base 无此字段，独立请求）
    @Published var upgradeInfo: PanelUpgradeInfo?     // 面板版本更新信息
    @Published var isLoading = false
    @Published var errorMessage: String?

    private(set) var client: APIClient

    /// 刷新代际：并发 refresh 时只让最后一次的结果生效，
    /// 避免先发出的慢请求晚到，把新数据覆盖回旧值（表现为"怎么刷新都不变"）
    private var refreshGeneration = 0
    /// 轻量刷新代际：与全量代际分离——切 Tab 的高频轻量刷新不再作废在途全量
    /// 刷新的成果（此前共用计数，下拉刷新进行中切走再切回会让整批结果丢弃）。
    /// 且按路径各持一个计数：切回首页的三路轻量刷新（计数/角标/面板信息）并行
    /// 发出，若共用计数会互相作废（先启动的 counts 被后启动的角标计数递增
    /// 顶掉，结果静默丢弃）——「同端点最新调用生效」语义按端点独立保持
    private var countsGeneration = 0
    private var appUpdateGeneration = 0

    var hasData: Bool { base != nil || osInfo != nil || deviceInfo != nil }

    init(server: ServerConfig) {
        self.client = APIClient.shared(for: server)
    }

    func switchServer(_ server: ServerConfig) {
        client = APIClient.shared(for: server)
        base = nil
        osInfo = nil
        deviceInfo = nil
        settingInfo = nil
        currentInfo = nil
        appUpdateCount = nil
        containerCount = nil
        upgradeInfo = nil
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // 并行：完整 dashboard + OS 信息 + 设备信息 + 面板设置 + 实时监控
        async let baseResp: DashboardBase? = try? await client.send(
            path: APIEndpoint.dashboardBase.path,
            method: APIEndpoint.dashboardBase.method,
            as: DashboardBase.self
        )
        async let os: OsInfo? = try? await client.send(
            path: APIEndpoint.dashboardOS.path,
            method: APIEndpoint.dashboardOS.method,
            as: OsInfo.self
        )
        async let dev: DeviceInfo? = try? await client.send(
            path: APIEndpoint.deviceBase.path,
            as: DeviceInfo.self
        )
        async let settings: SettingInfo? = try? await client.send(
            path: APIEndpoint.settingsSearch.path,
            as: SettingInfo.self
        )
        async let current: DashboardCurrent? = try? await client.send(
            path: APIEndpoint.dashboardCurrent.path,
            method: APIEndpoint.dashboardCurrent.method,
            as: DashboardCurrent.self
        )
        async let appUpdates: AppInstalledListResponse? = try? await client.send(
            path: APIEndpoint.appsInstalledSearch.path,
            body: AppInstalledSearchRequest(page: 1, pageSize: 1, name: "", type: "", tags: [], update: true, all: false, unused: false, sync: false),
            as: AppInstalledListResponse.self
        )
        async let containers: ContainerListResponse? = try? await client.send(
            path: APIEndpoint.containersSearch.path,
            body: ContainerSearchRequest(page: 1, pageSize: 1, name: "", state: "all", orderBy: "createdAt", order: "null"),
            as: ContainerListResponse.self
        )
        async let upgrade: PanelUpgradeInfo? = try? await client.send(
            path: APIEndpoint.settingsUpgradeCheck.path,
            method: APIEndpoint.settingsUpgradeCheck.method,
            as: PanelUpgradeInfo.self
        )

        let (b, o, d, s, c, au, ct, up) = await (baseResp, os, dev, settings, current, appUpdates, containers, upgrade)
        // 期间又发起了新刷新：本次结果作废，避免旧响应覆盖新数据
        guard generation == refreshGeneration else { return }
        if let b { self.base = b }
        if let o { self.osInfo = o }
        if let d { self.deviceInfo = d }
        if let s { self.settingInfo = s }
        if let c { self.currentInfo = c }
        // 同样「失败保留旧值」：try? 吞掉错误后为 nil，无脑覆盖会把已显示的数字抹成 -
        // （containers/search 是唯一依赖 Docker daemon 的请求，最易超时失败）
        if let au { self.appUpdateCount = au.total }
        if let ct { self.containerCount = ct.total }
        if let up { self.upgradeInfo = up }

        // 仅在完全无数据时才显示错误（刷新失败时保留旧数据）
        if base == nil && osInfo == nil && deviceInfo == nil {
            self.errorMessage = L10n.t("无法获取服务器信息，请检查 API Key 和网络")
        }
    }

    /// 仅刷新实时监控数据（供定时轮询调用，避免全量刷新）
    func refreshCurrent() async {
        if let c: DashboardCurrent = try? await client.send(
            path: APIEndpoint.dashboardCurrent.path,
            method: APIEndpoint.dashboardCurrent.method,
            as: DashboardCurrent.self
        ) {
            self.currentInfo = c
        }
    }

    /// 仅刷新面板设置与更新信息（切回首页 Tab / 下拉之外的低成本路径，
    /// 网页端升级面板后无需下拉即可见新版本）
    func refreshPanelInfo() async {
        async let s: SettingInfo? = try? await client.send(
            path: APIEndpoint.settingsSearch.path, as: SettingInfo.self)
        async let up: PanelUpgradeInfo? = try? await client.send(
            path: APIEndpoint.settingsUpgradeCheck.path,
            method: APIEndpoint.settingsUpgradeCheck.method,
            as: PanelUpgradeInfo.self)
        let (sv, uv) = await (s, up)
        if let sv { settingInfo = sv }
        if let uv { upgradeInfo = uv }
    }

    /// 仅刷新资源卡数量（切回首页 Tab 的轻量路径之一）：
    /// 网站/应用/数据库三数同源于 dashboard/base（一个请求换三个），
    /// 容器数独立请求且依赖 Docker daemon；失败保留旧值，与 refresh 同惯例
    func refreshCounts() async {
        countsGeneration += 1
        let generation = countsGeneration
        async let b: DashboardBase? = try? await client.send(
            path: APIEndpoint.dashboardBase.path,
            method: APIEndpoint.dashboardBase.method,
            as: DashboardBase.self)
        async let ct: ContainerListResponse? = try? await client.send(
            path: APIEndpoint.containersSearch.path,
            body: ContainerSearchRequest(page: 1, pageSize: 1, name: "", state: "all", orderBy: "createdAt", order: "null"),
            as: ContainerListResponse.self)
        let (bv, cv) = await (b, ct)
        guard generation == countsGeneration else { return }
        // base 虽含 currentInfo 字段但不回写——实时监控由 5s 轮询的独立 current
        // 接口维护，两数据源互不覆盖（与 refresh() 的赋值口径一致）
        if let bv { self.base = bv }
        if let cv { self.containerCount = cv.total }
    }

    /// 仅刷新可更新应用数（供切回首页 Tab 时调用）：
    /// 升级/忽略/卸载发生在管理 Tab，返回首页时若不主动拉取，
    /// 应用卡片角标会一直停留到下次下拉刷新
    func refreshAppUpdateCount() async {
        appUpdateGeneration += 1
        let generation = appUpdateGeneration
        if let au: AppInstalledListResponse = try? await client.send(
            path: APIEndpoint.appsInstalledSearch.path,
            body: AppInstalledSearchRequest(page: 1, pageSize: 1, name: "", type: "", tags: [], update: true, all: false, unused: false, sync: false),
            as: AppInstalledListResponse.self
        ), generation == appUpdateGeneration {
            appUpdateCount = au.total
        }
    }
}

// MARK: - 面板新版本速览（首页 New 徽标点开）

/// 只看「本次更新」的速览页：新版本号 + 当前→最新 + 更新说明 + 一键升级；
/// 完整历史日志仍由版本号行进入 PanelUpgradeView（两者共用升级请求逻辑）
struct PanelUpdateSheet: View {
    let currentVersion: String?
    let upgradeInfo: PanelUpgradeInfo
    /// 「查看完整更新日志」回调：关 sheet 后由首页 push 升级日志页
    var onShowAll: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var isUpgrading = false
    @State private var errorMessage: String?
    /// 升级任务提交成功：轻提示 toast（成功语义走 toast，错误才用 alert）
    @State private var toastMessage: String?

    private let client: APIClient

    init(server: ServerConfig, currentVersion: String?, upgradeInfo: PanelUpgradeInfo,
         onShowAll: @escaping () -> Void = {}) {
        self.currentVersion = currentVersion
        self.upgradeInfo = upgradeInfo
        self.onShowAll = onShowAll
        self.client = APIClient.shared(for: server)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(upgradeInfo.latestVersion ?? "")
                                .font(.title2.bold())
                            Text(L10n.f("当前 %@ → 最新 %@", currentVersion ?? L10n.t("未知"), upgradeInfo.latestVersion ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await upgrade() }
                        } label: {
                            Label(isUpgrading ? L10n.t("更新中…") : L10n.t("更新"), systemImage: "arrow.down.circle.fill")
                                .font(.callout)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(isUpgrading)
                    }

                    if let note = upgradeInfo.releaseNote, !note.isEmpty {
                        Divider()
                        Text(L10n.t("更新说明"))
                            .font(.headline)
                        // 服务端返回 markdown 纯文本（##/* 原样展示），与升级日志页的正文展示方式一致
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                    }

                    Button {
                        onShowAll()
                    } label: {
                        Label(L10n.t("查看完整更新日志"), systemImage: "clock.arrow.circlepath")
                            .font(.callout)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            .navigationTitle(L10n.t("发现新版本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("关闭")) { dismiss() }
                }
            }
            .toastOverlay(message: $toastMessage)
            .alert(L10n.t("提示"), isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button(L10n.t("好的"), role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 与 PanelUpgradeView.upgrade 同一请求（POST settings/upgrade）
    private func upgrade() async {
        guard let latest = upgradeInfo.latestVersion, !latest.isEmpty else { return }
        isUpgrading = true
        let req = PanelUpgradeRequest(version: latest)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.settingsUpgrade.path, body: req, as: EmptyResponse.self)
            toastMessage = L10n.t("更新任务已提交，请稍后查看面板状态")
        } catch {
            errorMessage = error.localizedDescription
        }
        isUpgrading = false
    }
}

// MARK: - 面板版本更新日志

struct PanelUpgradeView: View {
    let server: ServerConfig
    let initialCurrentVersion: String?
    let initialUpgradeInfo: PanelUpgradeInfo?

    @State private var releases: [PanelRelease] = []
    @State private var latestSettingInfo: SettingInfo?
    @State private var latestUpgradeInfo: PanelUpgradeInfo?
    @State private var isLoading = false
    @State private var isUpgrading = false
    @State private var errorMessage: String?
    /// 手动展开的版本卡（首条默认展开；其余点「点击查看详情」切换）
    @State private var expandedVersions: Set<String> = []
    /// 升级任务提交成功：轻提示 toast（成功语义走 toast，错误才用 alert）
    @State private var toastMessage: String?

    private let client: APIClient

    private var currentVersion: String? {
        latestSettingInfo?.systemVersion ?? initialCurrentVersion
    }

    private var upgradeInfo: PanelUpgradeInfo? {
        latestUpgradeInfo ?? initialUpgradeInfo
    }

    init(server: ServerConfig, currentVersion: String?, upgradeInfo: PanelUpgradeInfo?) {
        self.server = server
        self.initialCurrentVersion = currentVersion
        self.initialUpgradeInfo = upgradeInfo
        self.client = APIClient.shared(for: server)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if isLoading && releases.isEmpty {
                    LoadingStateView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if releases.isEmpty {
                    ContentUnavailableView(L10n.t("暂无更新日志"), systemImage: "doc.text.magnifyingglass")
                } else {
                    if upgradeInfo?.hasUpdate(comparedTo: currentVersion) == true, let latest = upgradeInfo?.latestVersion {
                        updateBanner(latestVersion: latest)
                    }

                    ForEach(releases) { release in
                        releaseCard(release, isExpanded: expandedVersions.contains(release.id))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if expandedVersions.contains(release.id) {
                                    expandedVersions.remove(release.id)
                                } else {
                                    expandedVersions.insert(release.id)
                                }
                            }
                    }
                }
            }
            .padding()
        }
        .navigationTitle(L10n.t("版本更新日志"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadReleases() }
        .toastOverlay(message: $toastMessage)
        .alert(L10n.t("提示"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L10n.t("好的"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func updateBanner(latestVersion: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("发现新版本"))
                        .font(.headline)
                    Text(L10n.f("当前 %@ → 最新 %@", currentVersion ?? L10n.t("未知"), latestVersion))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await upgrade(to: latestVersion) }
                } label: {
                    Label(isUpgrading ? L10n.t("更新中…") : L10n.t("更新"), systemImage: "arrow.down.circle.fill")
                        .font(.callout)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(isUpgrading)
            }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.large)
                .stroke(.blue.opacity(0.3), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func releaseCard(_ release: PanelRelease, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(release.version)
                        .font(.headline)
                    if let date = release.createdAt {
                        Text(date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let newCount = release.newCount, newCount > 0 {
                    StatusBadge(text: L10n.f("新增 %ld", newCount), color: .green)
                }
                if let optCount = release.optimizationCount, optCount > 0 {
                    StatusBadge(text: L10n.f("优化 %ld", optCount), color: .blue)
                }
                if let fixCount = release.fixCount, fixCount > 0 {
                    StatusBadge(text: L10n.f("修复 %ld", fixCount), color: .orange)
                }
            }

            if isExpanded, let content = release.content {
                Text(stripHTML(content))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
            } else if !isExpanded {
                Label(L10n.t("点击查看详情"), systemImage: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large))
    }

    private func loadReleases() async {
        isLoading = true
        do {
            async let releasesResponse: [PanelRelease] = client.send(
                path: APIEndpoint.settingsUpgradeReleases.path,
                method: APIEndpoint.settingsUpgradeReleases.method,
                as: [PanelRelease].self
            )
            async let settingsResponse: SettingInfo? = try? await client.send(
                path: APIEndpoint.settingsSearch.path,
                as: SettingInfo.self
            )
            async let upgradeResponse: PanelUpgradeInfo? = try? await client.send(
                path: APIEndpoint.settingsUpgradeCheck.path,
                method: APIEndpoint.settingsUpgradeCheck.method,
                as: PanelUpgradeInfo.self
            )

            releases = try await releasesResponse
            latestSettingInfo = await settingsResponse
            latestUpgradeInfo = await upgradeResponse
            // 加载后默认展开最新一条（用户可点击收起/展开任意条）
            if expandedVersions.isEmpty, let first = releases.first {
                expandedVersions.insert(first.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func upgrade(to version: String) async {
        isUpgrading = true
        let req = PanelUpgradeRequest(version: version)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.settingsUpgrade.path, body: req, as: EmptyResponse.self)
            toastMessage = L10n.t("更新任务已提交，请稍后查看面板状态")
        } catch {
            errorMessage = error.localizedDescription
        }
        isUpgrading = false
    }

    private func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<p>", with: "", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<li>", with: "• ", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "</li>", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<ul>", with: "", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "</ul>", with: "", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.joined(separator: "\n")
    }
}
