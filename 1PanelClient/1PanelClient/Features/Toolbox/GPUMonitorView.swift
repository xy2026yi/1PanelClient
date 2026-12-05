//
//  GPUMonitorView.swift
//  1PanelClient
//
//  GPU 监控（/api/v2/ai/gpu/*）：实时快照（设备卡：利用率/显存/温度/功耗 + 进程）
//  与历史曲线（利用率/显存/温度/功耗，MonitorHistoryChart 复用）；
//  快照 5 秒轮询，历史服务端 5 分钟落一条、60 秒重拉即可。
//  面板 v2.5.1 起 load 附带环境检查（宿主机驱动 / NVIDIA Container Toolkit / Docker 运行时）
//  与按厂商汇总：有设备时只在存在容器项或待处理问题时展示，无设备但有检查项时直接展示
//

import SwiftUI
import Combine
import Charts

// MARK: - ViewModel

@MainActor
final class GPUMonitorViewModel: ObservableObject {
    /// 历史时间范围（小时）：1 / 6 / 24 / 168
    @Published var hours = 1
    /// 历史曲线对应的设备（多卡时切换）
    @Published var selectedProduct = ""

    @Published var info: GPULoadInfo?
    @Published var history: GPUMonitorData?
    @Published private(set) var isLoading = true
    @Published private(set) var hasLoadedHistory = false
    @Published var errorMessage: String?

    var devices: [GPUDeviceInfo] { info?.allDevices ?? [] }

    /// 环境检查状态（快照请求失败时按「检查失败」计）
    var environmentState: GPUEnvironmentState {
        info?.environmentState(loadFailed: errorMessage != nil)
            ?? GPUEnvironmentState(checks: [], issueCount: 0, status: errorMessage != nil ? .loadFailed : .unknown)
    }

    /// 无设备但仍有环境检查内容可展示（驱动缺失 / Docker 运行时待配置等）
    var showsEnvironmentWithoutDevices: Bool {
        info?.showsEnvironment == true
            || !environmentState.checks.isEmpty
            || !(info?.warnings ?? []).isEmpty
    }

    /// 有设备时仅在存在容器项 / 待处理问题时展示（驱动已通过且无容器项时不占版面）
    var showsEnvironmentWithDevices: Bool {
        let state = environmentState
        return !state.containerChecks.isEmpty || state.issueCount > 0
    }

    private let client: APIClient

    init(server: ServerConfig) {
        self.client = APIClient.shared(for: server)
    }

    func loadAll() async {
        await loadInfo()
        await loadHistory()
    }

    /// 实时快照（GET /ai/gpu/load）
    /// 面板 v2.5.x 采集会同步执行 nvidia-smi 等命令并缓存环境检查结果，网页端超时放宽到 40s
    func loadInfo() async {
        do {
            info = try await client.send(
                path: APIEndpoint.aiGpuLoad.path,
                method: APIEndpoint.aiGpuLoad.method,
                timeout: 40,
                as: GPULoadInfo.self)
            errorMessage = nil
            if selectedProduct.isEmpty {
                selectedProduct = devices.first?.productName ?? ""
            }
        } catch {
            guard !APIError.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// 历史序列（POST /ai/gpu/search，按设备名 + 时间窗）
    func loadHistory() async {
        let end = Date()
        let start = Calendar.current.date(byAdding: .hour, value: -hours, to: end) ?? end
        do {
            history = try await client.send(
                path: APIEndpoint.aiGpuMonitorSearch.path,
                body: GPUMonitorSearchRequest(
                    productName: selectedProduct,
                    startTime: MonitorDate.requestString(start),
                    endTime: MonitorDate.requestString(end)),
                as: GPUMonitorData.self)
        } catch {
            guard !APIError.isCancellation(error) else { return }
            // 未开启监控记录 / 该设备无数据：静默为空图，不整页报错
            history = nil
        }
        hasLoadedHistory = true
    }
}

// MARK: - 页面

struct GPUMonitorView: View {
    @StateObject private var vm: GPUMonitorViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSceneActive = true

    init(server: ServerConfig) {
        _vm = StateObject(wrappedValue: GPUMonitorViewModel(server: server))
    }

    var body: some View {
        Group {
            if vm.isLoading {
                LoadingStateView()
            } else if vm.devices.isEmpty {
                if vm.showsEnvironmentWithoutDevices {
                    environmentOnlyList
                } else {
                    gpuUnavailable
                }
            } else {
                content
            }
        }
        .navigationTitle(L10n.t("GPU 监控"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.loadAll() }
        .onChange(of: scenePhase) { _, phase in
            isSceneActive = phase == .active
        }
        .onChange(of: vm.hours) { _, _ in
            Task { await vm.loadHistory() }
        }
        .onChange(of: vm.selectedProduct) { _, _ in
            Task { await vm.loadHistory() }
        }
        .task {
            await vm.loadAll()
            // 快照 5 秒一轮；历史 60 秒一轮
            var elapsed = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, isSceneActive else { continue }
                await vm.loadInfo()
                elapsed += 5
                if elapsed >= 60 {
                    elapsed = 0
                    await vm.loadHistory()
                }
            }
        }
    }

    /// 无 GPU / 无驱动：load 接口报错或设备列表为空
    private var gpuUnavailable: some View {
        ContentUnavailableView {
            Label(L10n.t("未检测到 GPU"), systemImage: "memorychip")
        } description: {
            Text(unavailableDescription)
        } actions: {
            Button(L10n.t("重试")) { Task { await vm.loadAll() } }
        }
    }

    /// 面板 v2.5.1 起按硬件枚举结果区分「确实没有设备」与「无法确认」；旧面板沿用原文案
    private var unavailableDescription: String {
        if let environment = vm.info?.environment {
            return environment.hardwareStatus == "not_detected"
                ? L10n.t("当前节点未检测到支持的 GPU/NPU/XPU 设备。")
                : L10n.t("无法确认设备状态，请查看检测详情后重新检测。")
        }
        return vm.errorMessage ?? L10n.t("需要 NVIDIA 驱动或受支持的加速器（NPU/XPU）")
    }

    /// 无设备但环境检查有内容（驱动缺失 / Docker 运行时待配置等）：展示检查结果与处置建议
    private var environmentOnlyList: some View {
        List {
            Section {
                Button {
                    Task { await vm.loadAll() }
                } label: {
                    Label(L10n.t("重试"), systemImage: "arrow.clockwise")
                }
            }
            environmentSection
        }
        .listStyle(.insetGrouped)
    }

    private var content: some View {
        List {
            rangeSection
            driverSection
            if vm.showsEnvironmentWithDevices {
                environmentSection
            }
            ForEach(vm.devices) { device in
                deviceSection(device)
            }
            processSection
            historySection
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 36)
    }

    // MARK: 时间范围 / 设备选择

    private var rangeSection: some View {
        Section {
            Picker(L10n.t("时间范围"), selection: $vm.hours) {
                Text(L10n.t("1小时")).tag(1)
                Text(L10n.t("6小时")).tag(6)
                Text(L10n.t("24小时")).tag(24)
                Text(L10n.t("7天")).tag(168)
            }
            .pickerStyle(.segmented)
            .segmentedPickerRow()
            .listRowSeparator(.hidden)

            // 多卡时选择历史曲线对应的设备
            if vm.devices.count > 1 {
                Picker(L10n.t("显卡"), selection: $vm.selectedProduct) {
                    ForEach(vm.devices) { device in
                        Text(device.displayName).tag(device.productName ?? "")
                    }
                }
            }
        }
    }

    // MARK: 运行环境（v2.5.1 起按厂商汇总；旧面板回落到顶层 type / CUDA / 驱动）

    private var driverSection: some View {
        let summaries = (vm.info?.summaries ?? []).filter(\.isMeaningful)
        return Section {
            if summaries.isEmpty {
                InfoRow(L10n.t("加速器类型"), value: vm.info?.type ?? "-")
                if let cuda = vm.info?.cudaVersion, !cuda.isEmpty {
                    InfoRow("CUDA", value: cuda, monospaced: true)
                }
                if let driver = vm.info?.driverVersion, !driver.isEmpty {
                    InfoRow(L10n.t("驱动版本"), value: driver, monospaced: true)
                }
            } else {
                ForEach(Array(summaries.enumerated()), id: \.offset) { _, summary in
                    summaryRows(summary)
                }
            }
        } header: {
            SectionLabel(title: L10n.t("运行环境"), systemImage: "gearshape.2")
        }
    }

    /// 单厂商汇总：型号（各卡同名才显示）/ 厂商、驱动、CUDA、卡数、显存总计（共享内存设备单列）
    @ViewBuilder
    private func summaryRows(_ summary: GPUSummary) -> some View {
        let vendor = summary.vendor ?? ""
        let cards = (vm.info?.gpu ?? []).filter { $0.type == vendor }
        // 该厂商的卡都不是共享内存设备时不展示共享内存（与网页端 overviewRows 同口径）
        let sharedTotal = cards.isEmpty || cards.contains { $0.sharedMemory == true }
            ? summary.sharedMemoryTotal : nil
        let sharedOnly = summary.memoryTotal == nil && sharedTotal != nil
            && cards.allSatisfy { $0.sharedMemory == true }

        HStack {
            Text(commonModelName(vendor) ?? vendorTitle(vendor))
                .font(.body.weight(.medium))
            Spacer()
            if let count = summary.cardCount {
                Text(verbatim: "×\(count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        if let driver = summary.driverVersion, !driver.isEmpty {
            InfoRow(L10n.t("驱动版本"), value: driver, monospaced: true)
        }
        // CUDA 为 NVIDIA 专属；其他厂商仅在服务端给出值时展示
        if vendor == "nvidia" || !(summary.cudaVersion ?? "").isEmpty {
            InfoRow("CUDA", value: summary.cudaVersion.flatMap { $0.isEmpty ? nil : $0 } ?? "—", monospaced: true)
        }
        let memoryText = bytesText(sharedOnly ? sharedTotal : summary.memoryTotal)
        InfoRow(
            sharedOnly ? L10n.t("系统共享内存") : L10n.t("显存总计"),
            value: summary.memoryPartial == true
                ? L10n.f("%@ · %@", memoryText, L10n.t("部分显存数据未获取"))
                : memoryText)
        if !sharedOnly, let sharedTotal {
            InfoRow(L10n.t("系统共享内存"), value: bytesText(sharedTotal))
        }
    }

    /// 同厂商各卡型号一致时返回型号，否则 nil（回落到厂商名）
    private func commonModelName(_ vendor: String) -> String? {
        let cards = (vm.info?.gpu ?? []).filter { $0.type == vendor }
        guard let first = cards.first?.productName, !first.isEmpty,
              cards.allSatisfy({ $0.productName == first }) else { return nil }
        return first
    }

    private func bytesText(_ bytes: Double?) -> String {
        guard let bytes, bytes.isFinite else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = bytes
        var idx = 0
        while size >= 1024, idx < units.count - 1 {
            size /= 1024
            idx += 1
        }
        return String(format: "%.1f %@", size, units[idx])
    }

    // MARK: 环境检查（面板 v2.5.1：宿主机驱动 / NVIDIA Container Toolkit / Docker 运行时）

    private var environmentSection: some View {
        let state = vm.environmentState
        let hasAccelerators = !vm.devices.isEmpty
        return Section {
            statusRow(L10n.t("宿主机 GPU"), status: state.hostStatus(hasAccelerators: hasAccelerators))
            if !state.containerChecks.isEmpty {
                statusRow(L10n.t("容器 GPU 支持"), status: state.containerStatus)
            }
            ForEach(state.checks, id: \.self) { check in
                checkRow(check)
            }
            ForEach(vm.info?.warnings ?? [], id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            SectionLabel(title: L10n.t("环境检查"), systemImage: "checklist")
        } footer: {
            environmentFooter(state)
        }
    }

    private func statusRow(_ title: String, status: GPUEnvironmentState.HostStatus) -> some View {
        let text: String
        let color: Color
        switch status {
        case .monitorAvailable:
            text = L10n.t("可监控")
            color = .statusRunning
        case .monitorPartial:
            text = L10n.t("部分可监控")
            color = .orange
        case .notReady:
            text = L10n.t("未就绪")
            color = .orange
        case .statusUnknown:
            text = L10n.t("状态未知")
            color = .secondary
        }
        return statusRow(title, text: text, color: color)
    }

    private func statusRow(_ title: String, status: GPUEnvironmentState.ContainerStatus) -> some View {
        let text: String
        let color: Color
        switch status {
        case .ready:
            text = L10n.t("已就绪")
            color = .statusRunning
        case .notReady:
            text = L10n.t("未就绪")
            color = .orange
        case .statusUnknown:
            text = L10n.t("状态未知")
            color = .secondary
        }
        return statusRow(title, text: text, color: color)
    }

    private func statusRow(_ title: String, text: String, color: Color) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            StatusBadge(text: text, color: color)
        }
    }

    /// 检查项：标题 + 状态徽章（驱动通过项附版本）；未通过项附处置说明与服务端原始原因
    private func checkRow(_ check: GPUEnvironmentCheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(checkTitle(check))
                    .lineLimit(2)
                Spacer()
                if let version = check.version, !version.isEmpty {
                    Text(version)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                StatusBadge(text: statusText(check.status), color: statusColor(check.status))
            }
            if check.status != "passed" {
                Text(checkDescription(check))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let reason = check.reason, !reason.isEmpty {
                    // 服务端英文原文，便于排查
                    Text(reason)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func environmentFooter(_ state: GPUEnvironmentState) -> some View {
        if let guidance = state.guidance {
            // 容器项的问题不影响宿主机 GPU 监控
            if guidance == .docker, !vm.devices.isEmpty {
                Text(L10n.t("宿主机 GPU 监控不受此问题影响。"))
            }
            Text(guidanceText(guidance))
        }
        if vm.info?.showsEnvironment == true, let time = checkedAtText {
            Text(L10n.f("检测时间：%@", time))
        }
    }

    private func guidanceText(_ guidance: GPUEnvironmentState.Guidance) -> String {
        switch guidance {
        case .unknown:
            return L10n.t("请查看检测详情，确认环境状态后重新检测。")
        case .driver:
            return L10n.t("请先安装或修复异常设备的驱动，驱动就绪后再继续检查容器环境。")
        case .toolkit:
            return L10n.t("请先安装或修复 NVIDIA Container Toolkit，再检查 Docker 配置。")
        case .docker:
            return L10n.t("请检查 Docker 的 NVIDIA 运行时配置，完成后重新检测。")
        }
    }

    private var checkedAtText: String? {
        guard let raw = vm.info?.environment?.checkedAt, let date = MonitorDate.parse(raw) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    // MARK: 环境检查文案（与网页端 aiTools.gpu.environment 同口径）

    private func statusText(_ status: String?) -> String {
        switch status {
        case "passed": return L10n.t("正常")
        case "missing": return L10n.t("未检测到")
        case "unconfigured": return L10n.t("待配置")
        case "failed": return L10n.t("检测失败")
        default: return L10n.t("未知")
        }
    }

    private func statusColor(_ status: String?) -> Color {
        switch status {
        case "passed": return .statusRunning
        case "failed": return .red
        default: return .orange
        }
    }

    /// 厂商品牌名（各语言通用，不进目录）
    private func vendorTitle(_ vendor: String?) -> String {
        switch vendor {
        case "nvidia": return "NVIDIA"
        case "intel", "xpu": return "Intel"
        case "ascend": return "Huawei Ascend"
        case "amd": return "AMD"
        case .some(let name) where !name.isEmpty: return name
        default: return "—"
        }
    }

    private func checkTitle(_ check: GPUEnvironmentCheck) -> String {
        if check.vendor == "nvidia" && check.item == "driver" {
            return L10n.t("NVIDIA 驱动")
        }
        let title: String
        switch check.item {
        case "driver": title = L10n.t("驱动与设备管理工具")
        case "toolkit": title = L10n.t("NVIDIA Container Toolkit")
        default: title = L10n.t("Docker NVIDIA GPU 配置")
        }
        if let vendor = check.vendor, !vendor.isEmpty, check.item == "driver" {
            return L10n.f("%@ · %@", vendorTitle(vendor), title)
        }
        return title
    }

    /// 处置说明：与网页端 checkDescription 同文案（tool / vendor 按检查项代入）
    private func checkDescription(_ check: GPUEnvironmentCheck) -> String {
        if check.item == "driver" {
            guard let tool = Self.managementTools[check.vendor ?? ""] else {
                return L10n.t("无法确认设备状态，请查看检测详情后重新检测。")
            }
            let needsSetup = Self.needsSetup(check.status)
            let description: String
            if needsSetup {
                description = L10n.f("未检测到 %@ 驱动，请安装或检查驱动（检测工具：%@）。", vendorTitle(check.vendor), tool)
            } else if check.status == "failed" {
                description = L10n.f("无法通过 %@ 读取设备信息，请检查驱动状态。", tool)
            } else {
                description = L10n.f("无法确认设备驱动状态，请检查 %@。", tool)
            }
            return needsSetup ? description : L10n.f("%@：%@", checkTitle(check), description)
        }
        if check.item == "toolkit" {
            return Self.needsSetup(check.status)
                ? L10n.t("未检测到 NVIDIA Container Toolkit，容器使用 NVIDIA GPU 前需完成安装与配置。")
                : L10n.t("无法检测 NVIDIA Container Toolkit，请查看失败原因。")
        }
        switch check.code {
        case "dockerConfigMissing":
            return L10n.t("Docker 默认配置文件中未检测到 runtimes.nvidia，请根据文档完成配置。")
        case "dockerConfigInvalid":
            return L10n.t("Docker 的 NVIDIA 运行时配置有误，请检查 daemon.json 中的 runtimes.nvidia.path。")
        case "dockerConfigPending":
            return L10n.t("默认配置文件中已存在 NVIDIA 运行时配置，但当前 Docker 尚未加载，请确认配置文件并重启 Docker 后重新检测。")
        case "dockerConfigUnreadable":
            return L10n.t("无法读取 Docker 配置文件，请查看检测详情。")
        default:
            return Self.needsSetup(check.status)
                ? L10n.t("尚未完成 Docker 的 NVIDIA GPU 配置。")
                : L10n.t("无法检测 Docker 的 NVIDIA GPU 配置，请查看失败原因。")
        }
    }

    private static func needsSetup(_ status: String?) -> Bool {
        status == "missing" || status == "unconfigured"
    }

    private static let managementTools = [
        "nvidia": "nvidia-smi",
        "intel": "xpu-smi",
        "ascend": "npu-smi",
        "amd": "amd-smi",
    ]

    // MARK: 设备卡

    private func deviceSection(_ device: GPUDeviceInfo) -> some View {
        Section {
            // 利用率
            statRow(
                title: L10n.t("利用率"),
                percent: device.utilPercent,
                text: device.gpuUtil ?? "-",
                tint: .blue)

            // 显存
            statRow(
                title: L10n.t("显存"),
                percent: device.memPercent,
                text: memText(device),
                tint: .purple)

            HStack {
                InfoRow(L10n.t("温度"), value: tempText(device))
                InfoRow(L10n.t("功耗"), value: powerText(device))
            }
            HStack {
                if let fan = device.fanSpeed, !fan.isEmpty {
                    InfoRow(L10n.t("风扇"), value: fan)
                }
                if let state = device.performanceState, !state.isEmpty {
                    InfoRow(L10n.t("性能状态"), value: state, monospaced: true)
                }
            }
        } header: {
            SectionLabel(title: device.displayName, systemImage: "memorychip")
        } footer: {
            // 核显 / 共享显存设备：memTotal 实为整机内存
            if device.sharedMemory == true {
                Text(L10n.t("CPU 与 GPU 共用，显示整机内存使用情况，不代表 GPU 独占用量。"))
            }
        }
    }

    /// 标题 + 数值 + 进度条的统计行
    private func statRow(title: String, percent: Double?, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(text)
                    .font(.body.monospacedDigit().weight(.medium))
            }
            if let percent {
                ProgressView(value: percent / 100)
                    .tint(tint)
            }
        }
        .padding(.vertical, 4)
    }

    private func memText(_ d: GPUDeviceInfo) -> String {
        switch (d.memUsed, d.memTotal) {
        case let (u?, t?) where !u.isEmpty && !t.isEmpty:
            return "\(u) / \(t)"
        case let (u?, _) where !u.isEmpty:
            return u
        case (_, let t?) where !t.isEmpty:
            return "/ \(t)"
        default:
            return "-"
        }
    }

    private func tempText(_ d: GPUDeviceInfo) -> String {
        d.temperature.flatMap { !$0.isEmpty ? $0 : nil } ?? "-"
    }

    private func powerText(_ d: GPUDeviceInfo) -> String {
        let draw = d.powerDraw.flatMap { !$0.isEmpty ? $0 : nil }
        let max = d.maxPowerW.map { "\(Int($0)) W" }
        switch (draw, max) {
        case let (d?, m?): return "\(d) / \(m)"
        case let (d?, nil): return d
        case let (nil, m?): return "/ \(m)"
        default: return "-"
        }
    }

    // MARK: 进程

    private var processSection: some View {
        Section {
            let all = vm.devices.flatMap { device in
                (device.processes ?? []).map { (device: device, process: $0) }
            }
            if all.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无进程占用"),
                    systemImage: "cpu"
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(all, id: \.process.id) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.process.processName ?? "-")
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            if vm.devices.count > 1 {
                                Text(item.device.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: "PID \(item.process.pid ?? 0)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if let mem = item.process.usedMemory, !mem.isEmpty {
                                Text(mem)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            SectionLabel(title: L10n.t("GPU 进程"), systemImage: "cpu")
        }
    }

    // MARK: 历史曲线

    @ViewBuilder
    private var historySection: some View {
        Section {
            historyChart(
                title: L10n.t("利用率"),
                points: series(vm.history?.gpuValue, kind: L10n.t("利用率")),
                color: .blue,
                unit: "%",
                fixed: 0...100,
                fill: true)

            historyChart(
                title: L10n.t("显存使用率"),
                points: series(vm.history?.memoryPercent, kind: L10n.t("显存使用率")),
                color: .purple,
                unit: "%",
                fixed: 0...100,
                fill: true)

            historyChart(
                title: L10n.t("温度"),
                points: series(vm.history?.temperatureValue, kind: L10n.t("温度")),
                color: .orange,
                unit: "°C",
                fixed: nil,
                fill: false)

            historyChart(
                title: L10n.t("功耗"),
                points: series(vm.history?.powerUsed, kind: L10n.t("功耗")),
                color: .green,
                unit: "W",
                fixed: nil,
                fill: false)
        } header: {
            SectionLabel(title: L10n.t("历史曲线"), systemImage: "chart.line.uptrend.xyaxis")
        } footer: {
            if vm.hasLoadedHistory, vm.history?.date?.isEmpty != false {
                Text(L10n.t("暂无监控记录，可在面板监控设置中开启 GPU 记录"))
            }
        }
    }

    @ViewBuilder
    private func historyChart(
        title: String,
        points: [LoadSeriesPoint],
        color: Color,
        unit: String,
        fixed: ClosedRange<Double>?,
        fill: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let last = points.last {
                    Text(String(format: "%.1f %@", last.value, unit))
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(color)
                }
            }
            if points.isEmpty {
                chartPlaceholder
            } else {
                MonitorHistoryChart(
                    points: points,
                    styles: [title: color],
                    unit: unit,
                    fixedYDomain: fixed,
                    fixedDecimals: 0,
                    fill: fill,
                    height: 140,
                    labelFormatter: vm.hours >= 168 ? Self.dayFormatter : Self.hourFormatter
                )
            }
        }
        .padding(.vertical, 6)
    }

    private var chartPlaceholder: some View {
        ChartEmptyPlaceholder(text: L10n.t("暂无数据"), height: 64, compact: true)
    }

    // MARK: 数据换算

    /// 历史数组 → 图表点（date 与数值按索引对齐，长窗口降采样）
    private func series(_ values: [Double]?, kind: String) -> [LoadSeriesPoint] {
        guard let dates = vm.history?.date, let values else { return [] }
        let n = min(dates.count, values.count)
        let raw = (0..<n).compactMap { i -> LoadSeriesPoint? in
            guard let date = MonitorDate.parse(dates[i]) else { return nil }
            return LoadSeriesPoint(date: date, value: values[i], kind: kind)
        }
        return Self.decimate(raw)
    }

    /// 降采样：最多约 480 点，末尾点保留（长窗口曲线平滑不卡顿）
    private static func decimate(_ points: [LoadSeriesPoint], cap: Int = 480) -> [LoadSeriesPoint] {
        guard points.count > cap else { return points }
        let step = Int((Double(points.count) / Double(cap)).rounded(.up))
        var result = stride(from: 0, to: points.count, by: step).map { points[$0] }
        if let last = points.last, result.last?.date != last.date {
            result.append(last)
        }
        return result
    }

    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = L10n.locale
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = L10n.locale
        f.dateFormat = "MM-dd"
        return f
    }()
}
