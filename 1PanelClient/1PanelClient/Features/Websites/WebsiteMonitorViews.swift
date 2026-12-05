//
//  WebsiteMonitorViews.swift
//  1PanelClient
//
//  网站监控：概览（QPS/今日状态/访客趋势/访客地图）、访问统计、请求日志
//

import SwiftUI
import Charts

// MARK: - 网站监控主页（网站选择 + 三个板块）

struct WebsiteMonitorView: View {
    let server: ServerConfig
    let website: Website?

    private let client: APIClient

    private enum Tab: String, CaseIterable, Identifiable {
        case overview, stats, logs
        var id: String { rawValue }
        var label: String {
            switch self {
            case .overview: return L10n.t("概览")
            case .stats: return L10n.t("访问统计")
            case .logs: return L10n.t("请求日志")
            }
        }
    }

    @State private var websites: [Website] = []
    @State private var selectedID: Int
    @State private var tab: Tab = .overview
    @State private var isLoadingWebsites = true
    /// 网站列表加载失败原因；有入口网站兜底时不展示（websites 非空）
    @State private var websitesError: String?

    init(server: ServerConfig, website: Website? = nil) {
        self.server = server
        self.website = website
        self.client = APIClient.shared(for: server)
        _selectedID = State(initialValue: website?.id ?? 0)
    }

    var body: some View {
        List {
            Section {
                if isLoadingWebsites && websites.isEmpty {
                    LoadingStateView(compact: true)
                } else if let websitesError, websites.isEmpty {
                    // 无入口网站兜底时失败要显式可重试，不能误报「暂无数据」
                    ContentUnavailableView {
                        Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(websitesError)
                    } actions: {
                        Button(L10n.t("重试")) { Task { await loadWebsites() } }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Picker(L10n.t("网站"), selection: $selectedID) {
                        ForEach(websites) { site in
                            Text(site.displayName).tag(site.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            if selectedID != 0 {
                switch tab {
                case .overview:
                    WebsiteMonitorOverviewSection(client: client, websiteID: selectedID)
                        .id("overview-\(selectedID)")
                case .stats:
                    WebsiteMonitorStatsSection(client: client, websiteID: selectedID)
                        .id("stats-\(selectedID)")
                case .logs:
                    WebsiteMonitorLogsSection(client: client, websiteID: selectedID)
                        .id("logs-\(selectedID)")
                }
            } else if !isLoadingWebsites, websitesError == nil {
                Section {
                    ContentUnavailableView {
                        Label(L10n.t("暂无数据"), systemImage: "tray")
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        // 分段条全宽固定顶部（KVM/运行环境同款）：网站选择器保留为列表首段
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(L10n.t("板块"), selection: $tab) {
                ForEach(Tab.allCases) { t in
                    Text(t.label).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .navigationTitle(L10n.t("网站监控"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadWebsites() }
    }

    private func loadWebsites() async {
        isLoadingWebsites = true
        defer { isLoadingWebsites = false }
        var list: [Website] = []
        do {
            // 分页拉全量：按 total 续页，最多 5 页兜底（正常一页即完）
            var page = 1
            while true {
                let req = WebsiteSearchRequest(
                    name: "", page: page, pageSize: 200,
                    orderBy: "favorite", order: "descending",
                    websiteGroupId: 0, type: ""
                )
                let resp: WebsiteListResponse = try await client.send(
                    path: APIEndpoint.websitesSearch.path, body: req,
                    as: WebsiteListResponse.self
                )
                let pageItems = resp.items ?? []
                list += pageItems
                if pageItems.isEmpty || list.count >= resp.total || page >= 5 { break }
                page += 1
            }
            // 兜底：入口网站不在列表里时置顶补入，避免选择器空选中
            if let website, !list.contains(where: { $0.id == website.id }) {
                list.insert(website, at: 0)
            }
            websites = list
            websitesError = nil
        } catch {
            // 失败退入口网站单站兜底；无入口网站时由错误态展示并可重试
            websites = website.map { [$0] } ?? []
            websitesError = error.localizedDescription
        }
        // 无入口网站（如 OpenResty 卡片进入）时默认选第一个
        if selectedID == 0, let first = websites.first {
            selectedID = first.id
        }
    }
}

// MARK: - 监控统计卡片（无图标、标题居左、紧凑高度）

struct MonitorStatCard: View {
    let title: String
    var count: Int? = nil
    var text: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if count == nil && text == nil {
                ProgressView()
                    .scaleEffect(0.7)
            } else {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(text ?? count.map { "\($0)" } ?? "—")
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - 概览

struct WebsiteMonitorOverviewSection: View {
    let client: APIClient
    let websiteID: Int

    @State private var range: WebsiteMonitorRange = .today
    @State private var qpsInfo: MonitorQpsInfo?
    @State private var stat: WebsiteMonitorStat?
    @State private var visitors: [VisitorTrendPoint] = []
    @State private var locs: [VisitorLocItem] = []
    @State private var locError: String?
    @State private var worldMap: [String: String] = [:]
    @State private var errorMessage: String?
    @State private var isLoading = true
    /// 辅助数据（访客趋势/地图/译名表）加载中：结束后空数据才显示「暂无数据」
    @State private var isLoadingAux = true
    /// 加载令牌：range 快速切换时，旧请求慢返回不覆盖新一次的结果
    @State private var loadToken = 0
    @Environment(\.horizontalSizeClass) private var hSize

    /// qps 请求已结束（成功或失败）：此后字段为 null / 整个 data 缺失（近 1 分钟无请求）
    /// 都按 0 展示，不再转圈（与网页端 `res.data.qps ?? 0` 行为一致）；仅首次加载期间转圈
    private var qpsSettled: Bool { qpsInfo != nil || !isLoading }
    /// 今日状态同理：请求结束后缺失字段按 0 展示
    private var statSettled: Bool { stat != nil || !isLoading }
    /// 今日状态整组拉取失败（qps 可能仍正常）：显示「—」占位而非误导性 0
    private var statFailed: Bool { !isLoading && stat == nil }

    var body: some View {
        Group {
            if isLoading && qpsInfo == nil && stat == nil {
                Section { LoadingStateView(compact: true) }
            } else if let errorMessage, stat == nil && qpsInfo == nil {
                Section {
                    ContentUnavailableView {
                        Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(L10n.t("重试")) { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                content
            }
        }
        .task { await load() }
        .onChange(of: range) { _, _ in Task { await load() } }
        .refreshable { await load() }
        // 与网页端一致：当前(1分钟) 每 5 秒轮询一次实时 QPS/流量。分三档：
        // - 有数据 5s；网络/业务失败退避 60s；
        // - data=null 语义二义（无许可证恒 null；有许可证「近 1 分钟无请求」
        //   也是 null），连续 qpsIdleStreakThreshold 次仍空才退到 15s——
        //   空闲站流量恢复后最多一个退避周期内回到 5s，无许可证也不再高频打点
        .task {
            var interval = Self.qpsPollInterval
            var idleStreak = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { break }
                switch await pollQps() {
                case .data:
                    idleStreak = 0
                    interval = Self.qpsPollInterval
                case .idle:
                    idleStreak += 1
                    interval = idleStreak >= Self.qpsIdleStreakThreshold
                        ? Self.qpsPollIdleInterval : Self.qpsPollInterval
                case .failure:
                    interval = Self.qpsPollBackoffInterval
                }
            }
        }
    }

    /// 今日状态数值卡：整组失败显「—」，加载中转圈，正常显值（缺失字段按 0）
    private func statCountCard(_ title: String, _ value: Int?) -> some View {
        if statFailed {
            MonitorStatCard(title: title, text: "—")
        } else {
            MonitorStatCard(title: title, count: statSettled ? (value ?? 0) : nil)
        }
    }

    private func statTextCard(_ title: String, _ value: String?) -> some View {
        if statFailed {
            MonitorStatCard(title: title, text: "—")
        } else {
            MonitorStatCard(title: title, text: statSettled ? (value ?? "") : nil)
        }
    }

    private static let qpsPollInterval: UInt64 = 5_000_000_000
    private static let qpsPollIdleInterval: UInt64 = 15_000_000_000
    private static let qpsPollBackoffInterval: UInt64 = 60_000_000_000
    /// 连续空返回达到该次数后退到 15s 空闲档
    private static let qpsIdleStreakThreshold = 3

    /// 轮询结果三态：data=有数据；idle=code 200 且 data=null；failure=网络/业务失败
    private enum QpsPollOutcome { case data, idle, failure }

    /// 轮询只刷新「当前(1分钟)」两卡，手动解析信封以区分 data=null。
    /// 整批加载（首屏/切换时间范围）进行中让位且不降档，避免与 load() 竞争
    private func pollQps() async -> QpsPollOutcome {
        guard !isLoading else { return .data }
        do {
            let data = try await client.sendRaw(
                path: APIEndpoint.monitorQps.path,
                body: MonitorQpsRequest(websiteID: websiteID))
            guard let wrapped = try? JSONDecoder().decode(APIResponse<MonitorQpsInfo>.self, from: data),
                  wrapped.isSuccess else { return .failure }
            guard let x = wrapped.data else {
                // data=null：无许可证或近 1 分钟无请求，卡片按 0 显示
                qpsInfo = MonitorQpsInfo.emptyInstance()
                return .idle
            }
            qpsInfo = x
            return .data
        } catch {
            // 网络失败/业务失败：保留上次值并长退避
            return .failure
        }
    }

    @ViewBuilder
    private var content: some View {
        // 当前(1分钟)
        Section {
            // 固定 2 列：仅 2 张卡，regular 固定 4 列会缩在左半边不满行铺开
            LazyVGrid(columns: gridColumns(compact: 2, regular: 2, horizontal: hSize), spacing: 12) {
                MonitorStatCard(title: L10n.t("请求数"), count: qpsSettled ? (qpsInfo?.qps ?? 0) : nil)
                MonitorStatCard(title: L10n.t("流量"), text: qpsSettled ? formatBytes(qpsInfo?.flow ?? 0) : nil)
            }
        } header: {
            SectionLabel(title: L10n.t("当前(1分钟)"), systemImage: "clock")
        }

        // 今日状态
        Section {
            AdaptiveStatGrid(spacing: 12) {
                statCountCard(L10n.t("浏览数"), stat?.pv)
                statCountCard(L10n.t("访客"), stat?.uv)
                statCountCard(L10n.t("独立IP"), stat?.ip)
                statTextCard(L10n.t("流量"), stat.map { formatBytes($0.flow ?? 0) })
                statCountCard(L10n.t("蜘蛛"), stat?.spider)
                statCountCard(L10n.t("请求数"), stat?.req)
                statCountCard(L10n.t("4xx 数量"), stat?.count4xx)
                statCountCard(L10n.t("5xx 数量"), stat?.count5xx)
            }
        } header: {
            SectionLabel(title: L10n.t("今日状态"), systemImage: "calendar")
        }

        // 访客趋势
        Section {
            Picker(L10n.t("时间范围"), selection: $range) {
                ForEach(WebsiteMonitorRange.allCases) { r in
                    Text(r.label).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .segmentedPickerRow()

            if visitors.isEmpty {
                // 辅助请求在途先转圈，结束后仍为空才算「暂无数据」；
                // 范围切换时旧图非空、保持展示不闪转圈
                if isLoadingAux {
                    LoadingStateView(compact: true)
                } else {
                    Text(L10n.t("暂无数据"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                WebsiteVisitorsChart(points: visitors)
                    .frame(height: 180)
            }
        } header: {
            SectionLabel(title: L10n.t("访客趋势"), systemImage: "chart.xyaxis.line")
        }

        // 访客地图(30日)：仅显示有值地区
        Section {
            let active = locs
                .filter { ($0.value ?? 0) > 0 }
                .sorted { ($0.value ?? 0) > ($1.value ?? 0) }
            if let locError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("加载失败"))
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(locError)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Button(L10n.t("重试")) { Task { await load() } }
                        .font(.caption)
                }
            } else if active.isEmpty {
                if isLoadingAux {
                    LoadingStateView(compact: true)
                } else {
                    Text(L10n.t("暂无数据"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(active) { item in
                    HStack {
                        Text(displayName(item))
                        Spacer()
                        Text(verbatim: "\(Int(item.value ?? 0))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            SectionLabel(title: L10n.t("访客地图（30日）"), systemImage: "map")
        }
    }

    private func formatBytes(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return "-" }
        var size = Double(bytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var idx = 0
        while size >= 1024 && idx < units.count - 1 {
            size /= 1024
            idx += 1
        }
        return String(format: "%.1f %@", size, units[idx])
    }

    /// 单项请求独立容错：访客地图等单项失败不拖垮其他板块
    private func fetch<T: Decodable>(_ path: String, body: (any Encodable)?, as type: T.Type) async -> Result<T, Error> {
        do {
            return .success(try await client.send(path: path, body: body, as: type))
        } catch {
            return .failure(error)
        }
    }

    /// 访客地图数据可能带非法 UTF-8 的地区名（GeoIP 库脏数据），
    /// Swift 严格 JSON 解码会整体失败；先严格解码，失败退 JSONSerialization
    /// 容错解析（无效字节以替换字符呈现），与网页端行为一致
    private func fetchLocs() async -> Result<[VisitorLocItem], Error> {
        let body = MonitorLocRequest(websiteID: websiteID, resource: "world")
        // 面板按 Accept-Language 精确匹配语言资源:仅认识 "zh"/"en" 等,
        // URLSession 自动带的 "zh-Hans-CN" 或复合格式会导致地区名与计数全空
        let langHeader = ["Accept-Language": L10n.shared.isEnglishEffective ? "en" : "zh"]
        do {
            let data = try await client.sendRaw(
                path: APIEndpoint.monitorVisitorsLoc.path,
                body: body,
                extraHeaders: langHeader
            )
            if let wrapped = try? JSONDecoder().decode(APIResponse<[VisitorLocItem]>.self, from: data) {
                if wrapped.isSuccess {
                    return .success(wrapped.data ?? [])
                }
                return .failure(APIError.businessError(wrapped.code, wrapped.message ?? ""))
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (obj["code"] as? Int) == 200,
               let arr = obj["data"] as? [[String: Any]] {
                let items = arr.compactMap { d -> VisitorLocItem? in
                    VisitorLocItem(
                        value: Self.locValue(d["value"]),
                        name: d["name"] as? String
                    )
                }
                return .success(items)
            }
            return .failure(APIError.decodingError("visitors/loc"))
        } catch {
            return .failure(error)
        }
    }

    /// value 可能是数字或数字字符串，统一取 Double
    private static func locValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    /// 中文界面时拉取面板的「英文名→中文」映射表(与网页地图同源),
    /// 用于把地区名翻译成中文;英文界面直接用原始英文名
    private func fetchWorldMap() async -> [String: String] {
        guard !L10n.shared.isEnglishEffective else { return [:] }
        do {
            let data = try await client.sendRaw(
                path: APIEndpoint.wafLocationsWorld.path,
                method: "GET",
                extraHeaders: ["Accept-Language": "zh"]
            )
            if let wrapped = try? JSONDecoder().decode(APIResponse<[String: String]>.self, from: data),
               wrapped.isSuccess, let map = wrapped.data {
                return map
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let map = obj["data"] as? [String: String] {
                return map
            }
        } catch {}
        return [:]
    }

    /// 地区显示名:中文界面查映射表翻译,查不到(或已是中文)原样显示
    private func displayName(_ item: VisitorLocItem) -> String {
        guard let raw = item.name, !raw.isEmpty else { return "-" }
        return worldMap[raw, default: raw]
    }

    private func load() async {
        loadToken += 1
        let token = loadToken
        isLoading = true
        isLoadingAux = true
        async let q = fetch(APIEndpoint.monitorQps.path,
                            body: MonitorQpsRequest(websiteID: websiteID), as: MonitorQpsInfo.self)
        async let s = fetch(APIEndpoint.monitorStat.path,
                            body: MonitorStatRequest(websiteID: websiteID, dayRange: "today"), as: WebsiteMonitorStat.self)
        async let v = fetch(APIEndpoint.monitorVisitors.path,
                            body: MonitorVisitorsRequest(websiteID: websiteID, dayRange: range.rawValue), as: [VisitorTrendPoint].self)
        async let l = fetchLocs()
        async let w = fetchWorldMap()
        // 首屏（当前/今日状态）只等 qps+stat 即结束整块转圈——世界地图译名表、
        // GeoIP 地区解析常是最慢的 1-2 秒，无数据时不能让「当前」卡陪跑
        let (qr, sr) = await (q, s)
        guard token == loadToken else { return }
        isLoading = false
        var firstError: String?
        switch qr {
        case .success(let x): qpsInfo = x
        case .failure(let e): firstError = e.localizedDescription
        }
        switch sr {
        case .success(let x): stat = x
        case .failure(let e): firstError = firstError ?? e.localizedDescription
        }
        errorMessage = firstError

        // 辅助数据静默补齐：各板块有自己的内联加载态/空态
        let (vr, lr, world) = await (v, l, w)
        guard token == loadToken else { return }
        isLoadingAux = false
        worldMap = world
        switch vr {
        case .success(let x): visitors = x
        case .failure(let e): errorMessage = errorMessage ?? e.localizedDescription
        }
        switch lr {
        case .success(let x):
            locs = x
            locError = nil
        case .failure(let e):
            locs = []
            locError = e.localizedDescription
        }
    }
}

// MARK: - 访客趋势折线图（浏览数/访客双系列，可按压查看数值）

struct WebsiteVisitorsChart: View {
    let points: [VisitorTrendPoint]

    @State private var selectedIndex: Int?
    @State private var bubbleSize: CGSize = .zero
    /// 图表绘图区（相对图表整体 frame），自绘时间轴据此与数据区对齐
    @State private var plotRect: CGRect = .zero

    private static let pvColor: Color = .blue
    private static let uvColor: Color = .green

    private var axis: MonitorYAxis {
        let peak = Double(points.map { max($0.pv ?? 0, $0.uv ?? 0) }.max() ?? 0)
        return MonitorYAxis.dynamic(peak: peak, low: 0, allZero: peak <= 0)
    }

    /// X 轴刻度采样位：今日 24 点取 0/4/8/12/16/20/23，
    /// 近30日 30 点取 0/5/10/15/20/25/29，其余（近7天等）全部显示
    private var tickIndices: [Int] {
        let n = points.count
        guard n > 0 else { return [] }
        switch n {
        case 24: return [0, 4, 8, 12, 16, 20, 23]
        case 30: return [0, 5, 10, 15, 20, 25, 29]
        default:
            guard n > 8 else { return Array(0..<n) }
            var idxs = Array(stride(from: 0, to: n, by: max(1, n / 7)))
            if idxs.last != n - 1 { idxs.append(n - 1) }
            return idxs
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            chart
            timeAxis
        }
        // 右侧留出边距，绘图区不顶到行右缘（同容器监控图表）
        .padding(.trailing, 10)
    }

    private var chart: some View {
        Chart(Array(points.enumerated()), id: \.offset) { pair in
            LineMark(x: .value(L10n.t("时间"), Double(pair.offset)), y: .value(L10n.t("浏览数"), pair.element.pv ?? 0))
                .foregroundStyle(by: .value(L10n.t("系列"), L10n.t("浏览数")))
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            LineMark(x: .value(L10n.t("时间"), Double(pair.offset)), y: .value(L10n.t("浏览数"), pair.element.uv ?? 0))
                .foregroundStyle(by: .value(L10n.t("系列"), L10n.t("访客")))
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 1.5))

            if let sel = selectedIndex {
                RuleMark(x: .value(L10n.t("选中"), Double(sel)))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                PointMark(x: .value(L10n.t("选中"), Double(sel)), y: .value(L10n.t("浏览数"), points[sel].pv ?? 0))
                    .foregroundStyle(Self.pvColor)
                    .symbolSize(60)
                PointMark(x: .value(L10n.t("选中"), Double(sel)), y: .value(L10n.t("浏览数"), points[sel].uv ?? 0))
                    .foregroundStyle(Self.uvColor)
                    .symbolSize(60)
            }
        }
        .chartForegroundStyleScale([
            L10n.t("浏览数"): Self.pvColor,
            L10n.t("访客"): Self.uvColor,
        ])
        // 图表下方不显示系列名图例行（按压气泡已按颜色标注各系列，同容器监控图表）
        .chartLegend(.hidden)
        .chartXScale(domain: 0...Double(max(1, points.count - 1)))
        .chartYScale(domain: axis.domain)
        // 时间标签自绘（见 timeAxis）：系统轴的自动碰撞会丢弃/裁切标签，位置无法稳定控制
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: axis.ticks) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.\(axis.decimals)f", v))
                            .font(.caption2)
                            .monospacedDigit()
                            .fixedSize()
                            // 与绘图区左缘拉开距离（同容器监控：刻度文字不贴住曲线区）
                            .padding(.trailing, 12)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plot = proxy.plotFrame.map { geo[$0] } ?? .zero

                Rectangle().fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { g in
                                guard plot.width > 0, points.count > 1 else { return }
                                let x = g.location.x - plot.minX
                                guard x >= 0, x <= plot.width else { return }
                                let frac = Double(x / plot.width) * Double(points.count - 1)
                                selectedIndex = min(max(Int(frac.rounded()), 0), points.count - 1)
                            }
                            // 手指移开即取消选中
                            .onEnded { _ in selectedIndex = nil }
                    )

                // 布局期间同步绘图区位置，供自绘时间轴与数据区对齐
                // （不能只靠手势回调更新——用户不触摸时 plotRect 永远是 .zero）
                Color.clear
                    .onAppear { plotRect = plot }
                    .onChange(of: plot) { _, new in plotRect = new }

                // 数值气泡：悬于选中位最高点正上方
                if let sel = selectedIndex, plot.width > 0 {
                    let p = points[sel]
                    let xCenter = points.count > 1
                        ? plot.minX + plot.width * (CGFloat(sel) / CGFloat(points.count - 1))
                        : plot.midX
                    let span = max(axis.domain.upperBound - axis.domain.lowerBound, .ulpOfOne)
                    let topValue = Double(max(p.pv ?? 0, p.uv ?? 0))
                    let yTop = plot.minY
                        + plot.height * CGFloat((axis.domain.upperBound - topValue) / span)
                    let pos = MonitorBubbleLayout.position(
                        nearCap: false,
                        xCenter: xCenter, yTop: yTop,
                        halfW: bubbleSize.width / 2, halfH: bubbleSize.height / 2,
                        geoWidth: geo.size.width, geoHeight: geo.size.height
                    )
                    bubble(p)
                        .background(bubbleTracker)
                        .position(x: pos.x, y: pos.y)
                }
            }
        }
        // VoiceOver：拖动交互不可达，改为整体摘要朗读
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.f(
            "浏览峰值 %ld，访客峰值 %ld",
            points.map { $0.pv ?? 0 }.max() ?? 0,
            points.map { $0.uv ?? 0 }.max() ?? 0
        ))
    }

    // MARK: 自绘时间轴（同容器监控图表）

    /// 图表下方的时间标签行：严格正对各自数据位居中（固定采样位，见 tickIndices），
    /// 首尾标签允许悬入两侧边距（不做贴边收回，保证与数据点精确对齐）
    private var timeAxis: some View {
        GeometryReader { geo in
            ForEach(tickIndices, id: \.self) { i in
                Text(points[i].shortLabel)
                    .font(.panelScaled(9))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .position(x: tickX(i), y: geo.size.height / 2)
            }
        }
        .frame(height: 22)   // 与 Y 轴底部刻度文字拉开距离，避免最左时间标签贴住 Y 轴文本
    }

    /// 标签水平位置：正对数据位精确居中（半宽悬出也不拉回）
    private func tickX(_ i: Int) -> CGFloat {
        guard points.count > 1 else { return plotRect.midX }
        return plotRect.minX + plotRect.width * (CGFloat(i) / CGFloat(points.count - 1))
    }

    /// 气泡：浏览数/访客各一行「同色圆点 + 名称 数值」
    private func bubble(_ p: VisitorTrendPoint) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(Self.pvColor).frame(width: 6, height: 6)
                Text(verbatim: "\(L10n.t("浏览数")) \(p.pv ?? 0)")
            }
            HStack(spacing: 4) {
                Circle().fill(Self.uvColor).frame(width: 6, height: 6)
                Text(verbatim: "\(L10n.t("访客")) \(p.uv ?? 0)")
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.small))
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    private var bubbleTracker: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { bubbleSize = g.size }
                .onChange(of: g.size) { _, new in bubbleSize = new }
        }
    }
}

// MARK: - 访问统计

struct WebsiteMonitorStatsSection: View {
    let client: APIClient
    let websiteID: Int

    /// (接口 type, 展示名)——实例计算属性而非 static 缓存：
    /// static 会把 L10n.t 结果常驻进程，语言热切换（根视图 .id 重建）后标题停留旧语言
    private var types: [(String, String)] {
        [
            ("uri", "URL"),
            ("referer", L10n.t("来源")),
            ("ip", "IP"),
            ("browser", L10n.t("浏览器")),
            ("os", L10n.t("操作系统")),
            ("device", L10n.t("设备")),
            ("status_code", L10n.t("状态码")),
        ]
    }

    /// 预览仅显示 5 条、可跳转完整列表的类型
    private static let expandableTypes: Set<String> = ["uri", "referer", "ip", "browser"]
    private static let previewCount = 5

    @State private var range: WebsiteMonitorRange = .today
    @State private var ranks: [String: [MonitorRankItem]] = [:]
    @State private var errorMessage: String?
    @State private var isLoading = true
    /// 加载令牌：range 快速切换时，旧请求慢返回不覆盖新一次的结果
    @State private var loadToken = 0

    var body: some View {
        Group {
            if isLoading && ranks.isEmpty {
                Section { LoadingStateView(compact: true) }
            } else if let errorMessage, ranks.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(L10n.t("重试")) { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                content
            }
        }
        .task { await load() }
        .onChange(of: range) { _, _ in Task { await load() } }
        .refreshable { await load() }
    }

    @ViewBuilder
    private var content: some View {
        Section {
            Picker(L10n.t("时间范围"), selection: $range) {
                ForEach(WebsiteMonitorRange.allCases) { r in
                    Text(r.label).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .segmentedPickerRow()
        }

        ForEach(types, id: \.0) { type in
            Section {
                let items = ranks[type.0] ?? []
                let expandable = Self.expandableTypes.contains(type.0)
                let shown = expandable ? Array(items.prefix(Self.previewCount)) : items
                if items.isEmpty {
                    Text(L10n.t("暂无数据"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    // name+count 组合在小数据集可能撞 id（如两个 0 计数空名项），改用下标
                    ForEach(Array(shown.enumerated()), id: \.offset) { pair in
                        MonitorRankRow(item: pair.element, monospaced: type.0 == "uri" || type.0 == "ip")
                    }
                    if expandable, items.count > Self.previewCount {
                        NavigationLink {
                            WebsiteMonitorRankListView(
                                client: client, websiteID: websiteID,
                                type: type, range: range
                            )
                        } label: {
                            Text(L10n.t("查看更多"))
                                .font(.callout)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            } header: {
                SectionLabel(title: type.1, systemImage: Self.icon(for: type.0))
            }
        }
    }

    static func icon(for type: String) -> String {
        switch type {
        case "uri": return "link"
        case "referer": return "arrow.uturn.left"
        case "ip": return "number"
        case "browser": return "globe"
        case "os": return "desktopcomputer"
        case "device": return "iphone"
        case "status_code": return "hash"
        default: return "number"
        }
    }

    private func load() async {
        loadToken += 1
        let token = loadToken
        isLoading = true
        let pair = range.dayPair()
        var merged: [String: [MonitorRankItem]] = [:]
        var firstError: String?
        await withTaskGroup(of: (String, [MonitorRankItem]?, String?).self) { group in
            for type in types {
                group.addTask {
                    do {
                        let resp: [MonitorRankItem] = try await self.client.send(
                            path: APIEndpoint.monitorRank.path,
                            body: MonitorRankRequest(websiteID: self.websiteID, type: type.0, dayRange: pair, limit: 10),
                            as: [MonitorRankItem].self
                        )
                        return (type.0, resp, nil)
                    } catch {
                        return (type.0, nil, error.localizedDescription)
                    }
                }
            }
            for await (type, items, err) in group {
                if let items { merged[type] = items }
                if firstError == nil, let err { firstError = err }
            }
        }
        guard token == loadToken else { return }
        isLoading = false
        ranks = merged
        errorMessage = firstError
    }
}

// MARK: - 排行行与完整列表页

struct MonitorRankRow: View {
    let item: MonitorRankItem
    let monospaced: Bool

    var body: some View {
        HStack {
            Text(item.name ?? "-")
                .font(monospaced ? .callout.monospaced() : .callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(verbatim: "\(item.count ?? 0)")
                .font(.callout.bold())
                .monospacedDigit()
            if let percent = item.percent {
                Text(String(format: "%.1f%%", percent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        }
    }
}

struct WebsiteMonitorRankListView: View {
    let client: APIClient
    let websiteID: Int
    /// (接口 type, 展示名)
    let type: (String, String)
    let range: WebsiteMonitorRange

    @State private var items: [MonitorRankItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && items.isEmpty {
                LoadingStateView()
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(L10n.t("重试")) { Task { await load() } }
                }
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label(L10n.t("暂无数据"), systemImage: "tray")
                }
            } else {
                List {
                    ForEach(Array(items.enumerated()), id: \.offset) { pair in
                        MonitorRankRow(item: pair.element, monospaced: type.0 == "uri" || type.0 == "ip")
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("\(type.1) · \(range.label)" as String)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let req = MonitorRankRequest(websiteID: websiteID, type: type.0, dayRange: range.dayPair(), limit: 10)
        do {
            items = try await client.send(path: APIEndpoint.monitorRank.path, body: req, as: [MonitorRankItem].self)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 请求日志

struct WebsiteMonitorLogsSection: View {
    let client: APIClient
    let websiteID: Int

    @State private var range: WebsiteMonitorRange = .today
    @State private var items: [MonitorLogItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// 加载令牌：range 快速切换时，旧请求慢返回不覆盖新一次的结果
    @State private var loadToken = 0

    var body: some View {
        Group {
            Section {
                Picker(L10n.t("时间范围"), selection: $range) {
                    ForEach(WebsiteMonitorRange.allCases) { r in
                        Text(r.label).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .segmentedPickerRow()
            }

            if isLoading && items.isEmpty {
                Section { LoadingStateView(compact: true) }
            } else if let errorMessage, items.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(L10n.t("重试")) { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if items.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(L10n.t("暂无数据"), systemImage: "tray")
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                Section {
                    ForEach(items) { item in
                        NavigationLink {
                            WebsiteMonitorLogDetailView(
                                client: client,
                                logID: item.logID ?? 0,
                                websiteID: websiteID
                            )
                        } label: {
                            logRow(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .task { await load() }
        .onChange(of: range) { _, _ in Task { await load() } }
        .refreshable { await load() }
    }

    private func logRow(_ item: MonitorLogItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.ip ?? "-")
                    .font(.callout.bold())
                    .monospaced()
                Spacer()
                if let loc = item.ipLocation, !loc.isEmpty {
                    Text(loc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                if let uri = item.uri, !uri.isEmpty {
                    Text(uri)
                        .font(.caption)
                        .monospaced()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(WAFTime.short(item.localtime) ?? "-")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        loadToken += 1
        let token = loadToken
        isLoading = true
        let window = range.logWindow()
        let req = MonitorLogSearchRequest(
            page: 1, pageSize: 100, total: 0,
            ip: "", ipLocation: "", url: "",
            websiteID: websiteID, method: "", spider: "",
            orderBy: "time", order: "descending",
            startTime: MonitorDate.requestString(window.start),
            endTime: MonitorDate.requestString(window.end)
        )
        do {
            let resp: PageResponse<MonitorLogItem> = try await client.send(
                path: APIEndpoint.monitorLogsSearch.path, body: req,
                as: PageResponse<MonitorLogItem>.self
            )
            guard token == loadToken else { return }
            isLoading = false
            items = resp.items ?? []
            errorMessage = nil
        } catch {
            guard token == loadToken else { return }
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 请求日志详情

struct WebsiteMonitorLogDetailView: View {
    let client: APIClient
    let logID: Int
    let websiteID: Int

    @State private var detail: MonitorLogDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && detail == nil {
                LoadingStateView()
            } else if let errorMessage, detail == nil {
                ContentUnavailableView {
                    Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(L10n.t("重试")) { Task { await load() } }
                }
            } else if let d = detail {
                Form {
                    Section {
                        InfoRow("IP", value: d.ip ?? "-", monospaced: true)
                        InfoRow(L10n.t("日期"), value: WAFTime.short(d.localtime) ?? d.localtime ?? "-")
                        InfoRow(L10n.t("响应流量"), value: formatBytes(d.sendBytes))
                        InfoRow(L10n.t("响应时间"), value: d.requestTime.map { "\($0)ms" } ?? "-")
                        InfoRow(L10n.t("来源"), value: nonEmpty(d.referer), monospaced: true)
                        InfoRow(L10n.t("请求类型"), value: nonEmpty(d.method))
                        InfoRow(L10n.t("状态码"), value: d.statusCode.map(String.init) ?? "-")
                    }
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("User-Agent"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(nonEmpty(d.userAgent))
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("URL"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(nonEmpty(d.uri))
                                .font(.callout.monospaced())
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle(L10n.t("请求日志"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func nonEmpty(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "-" }
        return s
    }

    private func formatBytes(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return "-" }
        var size = Double(bytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var idx = 0
        while size >= 1024 && idx < units.count - 1 {
            size /= 1024
            idx += 1
        }
        return String(format: "%.1f %@", size, units[idx])
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let req = MonitorLogDetailRequest(id: logID, websiteID: websiteID)
        do {
            detail = try await client.send(path: APIEndpoint.monitorLogsDetail.path, body: req, as: MonitorLogDetail.self)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
