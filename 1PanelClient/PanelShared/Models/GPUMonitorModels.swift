//
//  GPUMonitorModels.swift
//  1PanelClient
//
//  GPU 监控（/api/v2/ai/gpu/*）：
//  实时快照 load（设备/驱动/进程 + v2.5.1 起的环境检查与厂商汇总）
//  + 历史序列 search（利用率/显存/温度/功耗）
//  基于 1Panel agent/utils/ai_tools（nvidia-smi -q -x 解析，另支持 NPU/XPU）；
//  设备字段多为带单位的字符串（"97 %" / "8192 MiB"），数值化在各 computed 完成
//

import Foundation

// MARK: - 实时快照

/// GET /api/v2/ai/gpu/load（dto.GPURealtimeInfo）
/// 面板 v2.5.1 起附带 environment（宿主机驱动 / NVIDIA Container Toolkit / Docker 运行时检查）
/// 与 summaries（按厂商汇总卡数 / 显存）；采集会同步执行 nvidia-smi 等命令，网页端超时放宽到 40s
nonisolated struct GPULoadInfo: Decodable {
    /// nvidia / npu / xpu 等
    let type: String?
    let cudaVersion: String?
    let driverVersion: String?
    let gpu: [GPUDeviceInfo]?
    let npu: [GPUDeviceInfo]?
    let xpu: [GPUDeviceInfo]?
    /// 采集时刻（RFC3339）与采集警告（如某厂商管理工具读取失败）
    let collectedAt: String?
    let warnings: [String]?
    let environment: GPUEnvironment?
    let summaries: [GPUSummary]?

    private enum CodingKeys: String, CodingKey {
        case type, cudaVersion, driverVersion
        case gpu, npu, xpu
        case collectedAt, warnings, environment, summaries
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        cudaVersion = try c.decodeIfPresent(String.self, forKey: .cudaVersion)
        driverVersion = try c.decodeIfPresent(String.self, forKey: .driverVersion)
        gpu = try c.decodeIfPresent([GPUDeviceInfo].self, forKey: .gpu)
        npu = try c.decodeIfPresent([GPUDeviceInfo].self, forKey: .npu)
        xpu = try c.decodeIfPresent([GPUDeviceInfo].self, forKey: .xpu)
        // v2.5.1 新增块：旧面板缺失、或形态不符时降级为 nil，不影响设备 / 进程展示
        collectedAt = try? c.decodeIfPresent(String.self, forKey: .collectedAt)
        warnings = try? c.decodeIfPresent([String].self, forKey: .warnings)
        environment = try? c.decodeIfPresent(GPUEnvironment.self, forKey: .environment)
        summaries = try? c.decodeIfPresent([GPUSummary].self, forKey: .summaries)
    }

    var allDevices: [GPUDeviceInfo] { (gpu ?? []) + (npu ?? []) + (xpu ?? []) }
}

/// 单个加速器设备（字段多为带单位的字符串，"[N/A]" 视为无值）
nonisolated struct GPUDeviceInfo: Decodable, Identifiable, Hashable {
    /// Go 端为 uint（JSON 数字），兼容字符串形态
    let index: String?
    let productName: String?
    /// 厂商：nvidia / intel / ascend / amd
    let type: String?
    let busID: String?
    let fanSpeed: String?
    let temperature: String?
    let performanceState: String?
    let powerDraw: String?
    let maxPowerLimit: String?
    let memUsed: String?
    let memTotal: String?
    let gpuUtil: String?
    let computeMode: String?
    let migMode: String?
    /// 与 CPU 共用系统内存的设备（核显 / 共享显存）：memTotal 实为整机内存
    let sharedMemory: Bool?
    let processes: [GPUProcess]?

    private enum CodingKeys: String, CodingKey {
        case index, productName, type, busID
        case fanSpeed, temperature, performanceState, powerDraw, maxPowerLimit
        case memUsed, memTotal, gpuUtil, computeMode, migMode, sharedMemory, processes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = (try? c.decode(Int.self, forKey: .index)).map { String($0) }
            ?? (try? c.decodeIfPresent(String.self, forKey: .index))
        productName = try? c.decodeIfPresent(String.self, forKey: .productName)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        busID = try? c.decodeIfPresent(String.self, forKey: .busID)
        fanSpeed = try? c.decodeIfPresent(String.self, forKey: .fanSpeed)
        temperature = try? c.decodeIfPresent(String.self, forKey: .temperature)
        performanceState = try? c.decodeIfPresent(String.self, forKey: .performanceState)
        powerDraw = try? c.decodeIfPresent(String.self, forKey: .powerDraw)
        maxPowerLimit = try? c.decodeIfPresent(String.self, forKey: .maxPowerLimit)
        memUsed = try? c.decodeIfPresent(String.self, forKey: .memUsed)
        memTotal = try? c.decodeIfPresent(String.self, forKey: .memTotal)
        gpuUtil = try? c.decodeIfPresent(String.self, forKey: .gpuUtil)
        computeMode = try? c.decodeIfPresent(String.self, forKey: .computeMode)
        migMode = try? c.decodeIfPresent(String.self, forKey: .migMode)
        sharedMemory = try? c.decodeIfPresent(Bool.self, forKey: .sharedMemory)
        processes = try? c.decodeIfPresent([GPUProcess].self, forKey: .processes)
    }

    var id: String { "\(index ?? "")#\(productName ?? "")" }
    var displayName: String {
        if let name = productName, !name.isEmpty { return name }
        return index.flatMap { "GPU \($0)" } ?? "GPU"
    }

    // MARK: 数值化

    var utilPercent: Double? { Self.number(in: gpuUtil) }
    var memUsedMiB: Double? { Self.number(in: memUsed) }
    var memTotalMiB: Double? { Self.number(in: memTotal) }
    var temperatureC: Double? { Self.number(in: temperature) }
    var powerDrawW: Double? { Self.number(in: powerDraw) }
    var maxPowerW: Double? { Self.number(in: maxPowerLimit) }
    var fanPercent: Double? { Self.number(in: fanSpeed) }

    var memPercent: Double? {
        guard let used = memUsedMiB, let total = memTotalMiB, total > 0 else { return nil }
        return min(used / total * 100, 100)
    }

    /// 从 "97 %" / "85.50 W" / "[N/A]" 中取第一段数值
    static func number(in text: String?) -> Double? {
        guard let text, !text.isEmpty, !text.contains("N/A") else { return nil }
        guard let m = text.range(of: #"-?\d+(?:\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[m])
    }
}

/// 设备上的占用进程
nonisolated struct GPUProcess: Decodable, Identifiable, Hashable {
    /// Go 端为 string（"1234"），兼容数字形态
    let pid: Int?
    let type: String?
    let processName: String?
    let usedMemory: String?

    private enum CodingKeys: String, CodingKey { case pid, type, processName, usedMemory }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? c.decode(Int.self, forKey: .pid) {
            pid = number
        } else {
            pid = (try? c.decodeIfPresent(String.self, forKey: .pid)).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        processName = try? c.decodeIfPresent(String.self, forKey: .processName)
        usedMemory = try? c.decodeIfPresent(String.self, forKey: .usedMemory)
    }

    var id: String { "\(pid ?? 0)#\(processName ?? "")" }
    var usedMemoryMiB: Double? { GPUDeviceInfo.number(in: usedMemory) }
}

// MARK: - 环境检查（面板 v2.5.1 新增）

/// dto.GPUEnvironment：宿主机驱动 / NVIDIA Container Toolkit / Docker NVIDIA 运行时检查结果
nonisolated struct GPUEnvironment: Decodable {
    /// RFC3339
    let checkedAt: String?
    /// detected / not_detected / unknown（PCI 设备枚举失败时无法判定）
    let hardwareStatus: String?
    let checks: [GPUEnvironmentCheck]?
}

/// 单项检查：vendor ∈ nvidia / intel / ascend / amd（可能为空）；item ∈ driver / toolkit / docker；
/// status ∈ passed / missing / unconfigured / failed / unknown
nonisolated struct GPUEnvironmentCheck: Decodable, Hashable {
    let vendor: String?
    let item: String?
    let status: String?
    /// docker 项的细分码：dockerConfigMissing / dockerConfigInvalid / dockerConfigPending / dockerConfigUnreadable
    let code: String?
    let version: String?
    /// 服务端给出的原始说明（英文）
    let reason: String?
}

/// dto.GPUSummary：按厂商汇总。显存总量为字节数；共享系统内存的设备不计入 memoryTotal，
/// 单列为 sharedMemoryTotal（多卡取最大值）；memoryPartial 表示有设备显存未读取到
nonisolated struct GPUSummary: Decodable {
    let vendor: String?
    let driverVersion: String?
    let cudaVersion: String?
    let cardCount: Int?
    let memoryTotal: Double?
    let sharedMemoryTotal: Double?
    let memoryPartial: Bool?

    /// 与网页端 overviewRows 同口径：有卡数 / 驱动版本 / 显存数据之一才展示
    var isMeaningful: Bool {
        (cardCount ?? 0) > 0
            || !(driverVersion ?? "").isEmpty
            || memoryTotal != nil
            || sharedMemoryTotal != nil
    }
}

/// 环境检查状态：与网页端 getGPUEnvironmentState 同口径——只看「驱动」项与 NVIDIA 相关项
/// （Container Toolkit / Docker 运行时），问题数 = 未通过项 + 采集警告数
nonisolated struct GPUEnvironmentState: Equatable {
    enum Status: Equatable { case loadFailed, passed, issues, notDetected, unknown }
    /// 宿主机 GPU 可监控性（网页端 hostEnvironmentStatus）
    enum HostStatus: Equatable { case monitorAvailable, monitorPartial, notReady, statusUnknown }
    /// 容器 GPU 支持就绪情况（网页端 containerEnvironmentStatus）
    enum ContainerStatus: Equatable { case ready, notReady, statusUnknown }
    /// 首个未通过项对应的处置方向（网页端 environmentGuidance）
    enum Guidance: Equatable { case unknown, driver, toolkit, docker }

    let checks: [GPUEnvironmentCheck]
    let issueCount: Int
    let status: Status

    var driverChecks: [GPUEnvironmentCheck] { checks.filter { $0.item == "driver" } }
    var containerChecks: [GPUEnvironmentCheck] { checks.filter { $0.item != "driver" } }

    private static let failing: Set<String> = ["missing", "unconfigured", "failed"]

    func hostStatus(hasAccelerators: Bool) -> HostStatus {
        let drivers = driverChecks
        let hasDriverIssue = drivers.contains { $0.status != "passed" }
        if hasAccelerators, !hasDriverIssue || drivers.contains(where: { $0.status == "passed" }) {
            return hasDriverIssue ? .monitorPartial : .monitorAvailable
        }
        if drivers.contains(where: { Self.failing.contains($0.status ?? "") }) {
            return .notReady
        }
        return .statusUnknown
    }

    var containerStatus: ContainerStatus {
        if let nvidia = driverChecks.first(where: { $0.vendor == "nvidia" }), nvidia.status != "passed" {
            return nvidia.status == "unknown" ? .statusUnknown : .notReady
        }
        let containers = containerChecks
        if containers.allSatisfy({ $0.status == "passed" }) { return .ready }
        if containers.contains(where: { Self.failing.contains($0.status ?? "") }) { return .notReady }
        return .statusUnknown
    }

    /// 驱动项优先，其次 toolkit，再其余项；全部通过返回 nil
    var guidance: Guidance? {
        let issue = driverChecks.first { $0.status != "passed" }
            ?? containerChecks.first { $0.item == "toolkit" && $0.status != "passed" }
            ?? containerChecks.first { $0.status != "passed" }
        guard let issue else { return nil }
        if issue.status == "unknown" || (issue.item == "driver" && (issue.vendor ?? "").isEmpty) {
            return .unknown
        }
        switch issue.item {
        case "driver": return .driver
        case "toolkit": return .toolkit
        default: return .docker
        }
    }
}

extension GPULoadInfo {
    func environmentState(loadFailed: Bool = false) -> GPUEnvironmentState {
        let checks = (environment?.checks ?? []).filter { $0.item == "driver" || $0.vendor == "nvidia" }
        let issueCount = checks.filter { $0.status != "passed" }.count + (warnings ?? []).count
        let status: GPUEnvironmentState.Status =
            loadFailed ? .loadFailed
            : (!checks.isEmpty && issueCount == 0) ? .passed
            : issueCount > 0 ? .issues
            : environment?.hardwareStatus == "not_detected" ? .notDetected
            : .unknown
        return GPUEnvironmentState(checks: checks, issueCount: issueCount, status: status)
    }

    /// 网页端 showEnvironment：环境块存在，且枚举到硬件或存在检查项
    var showsEnvironment: Bool {
        guard let environment else { return false }
        return environment.hardwareStatus != "not_detected" || !(environment.checks ?? []).isEmpty
    }
}

// MARK: - 历史序列

/// POST /api/v2/ai/gpu/search 请求（按设备名圈定）
nonisolated struct GPUMonitorSearchRequest: Encodable {
    let productName: String
    let startTime: String   // ISO8601 毫秒，复用 MonitorDate.requestString
    let endTime: String
}

/// POST /api/v2/ai/gpu/search 响应（MonitorGPUData）：各数组按索引与 date 一一对应。
/// 服务端 Go float64 数组为主，但同项目存在字符串数组先例，逐字段兼容两种元素类型。
nonisolated struct GPUMonitorData: Decodable {
    let date: [String]?
    let gpuValue: [Double]?
    let temperatureValue: [Double]?
    let powerUsed: [Double]?
    let powerTotal: [Double]?
    let powerPercent: [Double]?
    let memoryUsed: [Double]?
    let memoryTotal: [Double]?
    let memoryPercent: [Double]?
    let speedValue: [Double]?
    let processCount: [Double]?

    private enum CodingKeys: String, CodingKey {
        case date
        case gpuValue, temperatureValue
        case powerUsed, powerTotal, powerPercent
        case memoryUsed, memoryTotal, memoryPercent
        case speedValue, processCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decodeIfPresent([String].self, forKey: .date)
        gpuValue = Self.flex(c, .gpuValue)
        temperatureValue = Self.flex(c, .temperatureValue)
        powerUsed = Self.flex(c, .powerUsed)
        powerTotal = Self.flex(c, .powerTotal)
        powerPercent = Self.flex(c, .powerPercent)
        memoryUsed = Self.flex(c, .memoryUsed)
        memoryTotal = Self.flex(c, .memoryTotal)
        memoryPercent = Self.flex(c, .memoryPercent)
        speedValue = Self.flex(c, .speedValue)
        processCount = Self.flex(c, .processCount)
    }

    /// 数值数组兼容解码：[Double] 或纯数字 [String]；字段缺失/不可解析为 nil
    private static func flex(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [Double]? {
        if let d = try? c.decode([Double].self, forKey: key) { return d }
        if let s = try? c.decode([String].self, forKey: key) {
            return s.compactMap { Double($0) ?? GPUDeviceInfo.number(in: $0) }
        }
        return nil
    }
}
