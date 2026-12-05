//
//  Cronjob.swift
//  1PanelClient
//
//  计划任务相关模型，基于 doc/计划任务.md
//

import Foundation
import SwiftUI

// MARK: - 任务类型

/// 计划任务类型
enum CronjobType: String, CaseIterable, Identifiable, Codable {
    case shell      = "shell"       // Shell 脚本
    case app        = "app"         // 备份应用
    case website    = "website"     // 备份网站
    case database   = "database"    // 备份数据库
    case directory  = "directory"   // 备份目录或文件
    case log        = "log"         // 备份日志
    case snapshot   = "snapshot"    // 系统快照
    case curl       = "curl"        // 访问 URL
    case cutWebsiteLog = "cutWebsiteLog" // 切割网站日志
    case cleanLog   = "cleanLog"    // 清理日志
    case clean      = "clean"       // 缓存清理
    case ntp        = "ntp"         // 同步服务器时间
    case syncIpGroup = "syncIpGroup" // 同步 WAF IP 组

    var id: String { rawValue }

    /// 备份类任务：会产生备份记录（计划任务详情「备份记录」入口按此显示）
    var producesBackupRecords: Bool {
        switch self {
        case .app, .website, .database, .directory, .log, .snapshot:
            return true
        default:
            return false
        }
    }

    var displayName: String {
        switch self {
        case .shell:          return L10n.t("Shell 脚本")
        case .app:            return L10n.t("备份应用")
        case .website:        return L10n.t("备份网站")
        case .database:       return L10n.t("备份数据库")
        case .directory:      return L10n.t("备份目录或文件")
        case .log:            return L10n.t("备份日志")
        case .snapshot:       return L10n.t("系统快照")
        case .curl:           return L10n.t("访问 URL")
        case .cutWebsiteLog:  return L10n.t("切割网站日志")
        case .cleanLog:       return L10n.t("清理日志")
        case .clean:          return L10n.t("缓存清理")
        case .ntp:            return L10n.t("同步服务器时间")
        case .syncIpGroup:    return L10n.t("同步 WAF IP 组")
        }
    }

    var icon: String {
        switch self {
        case .shell:          return "terminal"
        case .app:            return "shippingbox"
        case .website:        return "globe"
        case .database:       return "cylinder"
        case .directory:      return "folder"
        case .log:            return "doc.text"
        case .snapshot:       return "camera.metering.center.weighted"
        case .curl:           return "point.3.connected.trianglepath.dotted"
        case .cutWebsiteLog:  return "scissors"
        case .cleanLog:       return "trash"
        case .clean:          return "trash.circle"
        case .ntp:            return "clock.badge"
        case .syncIpGroup:    return "shield.lefthalf.filled"
        }
    }

    var color: Color {
        switch self {
        case .shell:          return .primary  // 深色模式下 .black 不可见，改用自适应色（同 ManageTab 终端入口）
        case .app:            return .blue
        case .website:        return .green
        case .database:       return .teal
        case .directory:      return .yellow
        case .log:            return .brown
        case .snapshot:       return .purple
        case .curl:           return .cyan
        case .cutWebsiteLog:  return .mint
        case .cleanLog:       return .gray
        case .clean:          return .orange
        case .ntp:            return .indigo
        case .syncIpGroup:    return .pink
        }
    }

    /// 是否需要备份账号选择
    var needsBackupAccount: Bool {
        switch self {
        case .app, .website, .database, .directory, .log, .snapshot: return true
        case .shell, .curl, .cutWebsiteLog, .cleanLog, .clean, .ntp, .syncIpGroup: return false
        }
    }

    /// 是否支持压缩密码（备份产物为压缩包的类型）
    var supportsCompressionSecret: Bool {
        switch self {
        case .app, .website, .directory, .log, .snapshot: return true
        default: return false
        }
    }
}

/// 备份目录或文件：文件列表项（提交形状 {"val":"/path"}）
nonisolated struct CronjobFileItem: Codable, Hashable {
    var val: String
}

/// 访问 URL 任务的单个地址项：面板 v2.5.1 起 urlItems 为对象数组 [{url, header}]，
/// 每个地址可带独立的 User-Agent 请求头（header 留空则不带）。
/// 解码兼容旧形状的纯字符串元素（v2.4.x urlItems 为字符串数组，服务端亦接受
/// 旧前端提交的字符串形态）；编码恒为对象
nonisolated struct CronjobURLItem: Codable, Hashable, Identifiable {
    var url: String
    var header: String
    /// 行身份（客户端列表渲染与焦点跟踪用，不参与编解码与相等比较）
    var id = UUID()

    init(url: String = "", header: String = "") {
        self.url = url
        self.header = header
    }

    private enum CodingKeys: String, CodingKey { case url, header }

    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: CodingKeys.self) {
            url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
            header = try c.decodeIfPresent(String.self, forKey: .header) ?? ""
            return
        }
        // 旧形状：纯字符串元素（仅有地址）
        let single = try decoder.singleValueContainer()
        url = try single.decode(String.self)
        header = ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(header, forKey: .header)
    }

    static func == (lhs: CronjobURLItem, rhs: CronjobURLItem) -> Bool {
        lhs.url == rhs.url && lhs.header == rhs.header
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(header)
    }

    /// 去首尾空白后的地址（空行不计入提交）
    var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - 计划任务列表

/// 计划任务搜索请求（agent/app/dto PageCronjob）
nonisolated struct CronjobSearchRequest: Encodable {
    var page: Int = 1
    var pageSize: Int = 20
    var orderBy: String = "createdAt"
    var order: String = "null"
    /// 分组筛选（注意服务端是复数数组；空数组 = 全部）
    var groupIDs: [Int] = []
}

/// 计划任务列表响应（total 缺失回退 0 见 PageEnvelope）
typealias CronjobListResponse = PageEnvelope<Cronjob>

/// 单个计划任务（response.CronjobDTO，仅取列表/详情展示所需字段）
nonisolated struct Cronjob: Codable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let type: String?                  // CronjobType.rawValue
    let groupID: Int?
    let spec: String?                  // cron 表达式
    let specs: [String]?
    let script: String?
    let scriptMode: String?
    let user: String?
    let appID: String?
    let website: String?
    let dbType: String?                // mysql / mariadb / postgresql / mongodb
    let dbName: String?
    /// 备份参数（逗号分隔字符串）。对应服务端 args 字段。
    let args: String?
    /// 备份参数（逐项数组）。对应服务端 argItems 字段。
    let argItems: [String]?
    let url: String?
    let sourceDir: String?
    let containerName: String?
    let inContainer: Bool?
    let retainCopies: Int?
    let status: String?                // Enable/Disable
    let lastRecordStatus: String?      // Success/Failed/...
    let lastExecutionTime: String?
    let executor: String?
    let retryTimes: Int?
    let timeout: Int?
    let timeoutUnit: String?
    /// 告警次数（v2.4.0 列表返回；关闭告警时 Web 端提交 0 → >0 即已设置告警）
    let alertCount: Int?
    /// 通知条件（v2.4.0 列表返回）：failed / success / both
    let alertTriggerMode: String?

    /// 通知条件归一（与 CronjobInfo.alertTriggerModeValue 同口径：
    /// 合法三选一原样，缺失/未知回落 failed）
    var alertTriggerModeValue: String {
        (alertTriggerMode == "success" || alertTriggerMode == "both") ? alertTriggerMode! : "failed"
    }

    /// 是否设置了告警（alertCount > 0；依据：告警关闭时 Web 端提交 alertCount=0）
    var hasAlertConfigured: Bool { (alertCount ?? 0) > 0 }

    /// 任务类型枚举
    var jobType: CronjobType {
        CronjobType(rawValue: type ?? "") ?? .shell
    }

    /// 是否启用
    var isEnabled: Bool {
        (status ?? "").lowercased() == "enable"
    }

    /// 上次执行状态颜色
    var lastStatusColor: Color {
        switch (lastRecordStatus ?? "").lowercased() {
        case "success":  return .green
        case "failed":   return .red
        case "waiting":  return .orange
        default:         return .secondary
        }
    }

    /// cron 表达式友好显示
    var specDisplay: String {
        spec ?? "—"
    }

    /// 保留份数
    var retainCopiesDisplay: String {
        guard let n = retainCopies, n > 0 else { return "—" }
        return L10n.f("%ld 份", n)
    }

    /// 上次执行状态中文
    var lastStatusDisplay: String {
        switch (lastRecordStatus ?? "").lowercased() {
        case "success":  return L10n.t("成功")
        case "failed":   return L10n.t("失败")
        case "waiting":  return L10n.t("等待中")
        case "running":  return L10n.t("执行中")
        default:         return lastRecordStatus ?? "—"
        }
    }

    /// 数据库类型友好显示（仅 database 任务有效）
    var dbTypeDisplay: String {
        switch (dbType ?? "").lowercased() {
        case "mysql":      return "MySQL"
        case "mariadb":    return "MariaDB"
        case "postgresql": return "PostgreSQL"
        case "mongodb":    return "MongoDB"
        default:           return dbType ?? "—"
        }
    }

    /// 备份参数友好显示（仅 database 任务有效）。
    /// 优先使用逐项数组 argItems，回退到逗号分隔字符串 args。
    var dbBackupParamsDisplay: String {
        if let items = argItems, !items.isEmpty {
            return items.joined(separator: ", ")
        }
        let raw = args ?? ""
        return raw.isEmpty ? L10n.t("默认（无）") : raw.replacingOccurrences(of: ",", with: ", ")
    }
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case groupID
        case spec
        case specs
        case script
        case scriptMode
        case user
        case appID
        case website
        case dbType
        case dbName
        case args
        case argItems
        case url
        case sourceDir
        case containerName
        case inContainer
        case retainCopies
        case status
        case lastRecordStatus
        case lastExecutionTime
        case executor
        case retryTimes
        case timeout
        case timeoutUnit
        case alertCount
        case alertTriggerMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeDefault(Int.self, forKey: .id, 0)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        groupID = try c.decodeIfPresent(Int.self, forKey: .groupID)
        spec = try c.decodeIfPresent(String.self, forKey: .spec)
        specs = try c.decodeIfPresent([String].self, forKey: .specs)
        script = try c.decodeIfPresent(String.self, forKey: .script)
        scriptMode = try c.decodeIfPresent(String.self, forKey: .scriptMode)
        user = try c.decodeIfPresent(String.self, forKey: .user)
        appID = try c.decodeIfPresent(String.self, forKey: .appID)
        website = try c.decodeIfPresent(String.self, forKey: .website)
        dbType = try c.decodeIfPresent(String.self, forKey: .dbType)
        dbName = try c.decodeIfPresent(String.self, forKey: .dbName)
        args = try c.decodeIfPresent(String.self, forKey: .args)
        argItems = try c.decodeIfPresent([String].self, forKey: .argItems)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        sourceDir = try c.decodeIfPresent(String.self, forKey: .sourceDir)
        containerName = try c.decodeIfPresent(String.self, forKey: .containerName)
        inContainer = try c.decodeIfPresent(Bool.self, forKey: .inContainer)
        retainCopies = try c.decodeIfPresent(Int.self, forKey: .retainCopies)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        lastRecordStatus = try c.decodeIfPresent(String.self, forKey: .lastRecordStatus)
        lastExecutionTime = try c.decodeIfPresent(String.self, forKey: .lastExecutionTime)
        executor = try c.decodeIfPresent(String.self, forKey: .executor)
        retryTimes = try c.decodeIfPresent(Int.self, forKey: .retryTimes)
        timeout = try c.decodeIfPresent(Int.self, forKey: .timeout)
        timeoutUnit = try c.decodeIfPresent(String.self, forKey: .timeoutUnit)
        alertCount = try c.decodeIfPresent(Int.self, forKey: .alertCount)
        alertTriggerMode = try c.decodeIfPresent(String.self, forKey: .alertTriggerMode)
    }
}

// MARK: - 加载计划任务详情（编辑用）

/// 按 ID 加载计划任务详情的请求（POST /api/v2/cronjobs/load/info）
nonisolated struct CronjobLoadInfoRequest: Encodable {
    let id: Int
}

/// 计划任务详情（POST /api/v2/cronjobs/load/info 返回）。
/// 包含编辑表单预填所需的全部字段，字段命名对应服务端 CronjobInfo DTO。
nonisolated struct CronjobInfo: Decodable {
    let id: Int
    let name: String?
    let type: String?
    let groupID: Int?
    let specCustom: Bool?
    let spec: String?

    let executor: String?
    let scriptMode: String?
    let script: String?
    let command: String?
    let containerName: String?
    let user: String?

    let scriptID: Int?
    let appID: String?
    let website: String?
    let exclusionRules: String?
    let dbType: String?
    let dbName: String?
    let url: String?
    let isDir: Bool?
    let sourceDir: String?
    let retainCopies: Int?
    let retryTimes: Int?
    let timeout: Int?
    let ignoreErr: Bool?

    let sourceAccounts: [String]?
    let downloadAccount: String?
    let sourceAccountIDs: String?
    let downloadAccountID: Int?

    let status: String?
    let secret: String?
    /// 备份参数（逗号分隔字符串）
    let args: String?

    let urlItems: [CronjobURLItem]?
    let files: [CronjobFileItem]?
    let scopes: [String]?

    /// 快照规则（load/info 返回；顶层 withImage/ignoreAppIDs 为同值双写）
    let snapshotRule: CronjobSnapshotRuleInfo?
    let withImage: Bool?
    let ignoreAppIDs: [Int]?

    let hasAlert: Bool?
    let alertCount: Int?
    let alertTitle: String?
    let alertMethod: String?
    let alertMethodItems: [String]?
    /// 通知条件（v2.4.0 新增，dto/cronjob.go 17 行变更）：failed / success / both
    let alertTriggerMode: String?

    /// 任务类型枚举
    var jobType: CronjobType {
        CronjobType(rawValue: type ?? "") ?? .shell
    }

    /// 选中的备份参数集合（从 args 逗号分隔解析）
    var backupParamSet: Set<String> {
        Set((args ?? "").split(separator: ",").map { String($0) }.filter { !$0.isEmpty })
    }

    /// 告警方式 id 集合（alertMethodItems 优先，回退 alertMethod 逗号分隔）
    var alertMethodIDSet: Set<Int> {
        let items = alertMethodItems ?? (alertMethod ?? "")
            .split(separator: ",").map(String.init).filter { !$0.isEmpty }
        return Set(items.compactMap(Int.init))
    }

    /// 通知条件归一值：合法三选一原样返回，缺失/未知回落 failed
    /// （与 Web 端表单默认「仅失败」一致；抓包 2026-10-21）
    var alertTriggerModeValue: String {
        (alertTriggerMode == "success" || alertTriggerMode == "both") ? alertTriggerMode! : "failed"
    }

    /// 文件模式的文件路径列表（files 数组取 val）
    var filePathList: [String] {
        (files ?? []).map(\.val).filter { !$0.isEmpty }
    }
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case groupID
        case specCustom
        case spec
        case executor
        case scriptMode
        case script
        case command
        case containerName
        case user
        case scriptID
        case appID
        case website
        case exclusionRules
        case dbType
        case dbName
        case url
        case isDir
        case sourceDir
        case retainCopies
        case retryTimes
        case timeout
        case ignoreErr
        case sourceAccounts
        case downloadAccount
        case sourceAccountIDs
        case downloadAccountID
        case status
        case secret
        case args
        case urlItems
        case files
        case scopes
        case snapshotRule
        case withImage
        case ignoreAppIDs
        case hasAlert
        case alertCount
        case alertTitle
        case alertMethod
        case alertMethodItems
        case alertTriggerMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeDefault(Int.self, forKey: .id, 0)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        groupID = try c.decodeIfPresent(Int.self, forKey: .groupID)
        specCustom = try c.decodeIfPresent(Bool.self, forKey: .specCustom)
        spec = try c.decodeIfPresent(String.self, forKey: .spec)
        executor = try c.decodeIfPresent(String.self, forKey: .executor)
        scriptMode = try c.decodeIfPresent(String.self, forKey: .scriptMode)
        script = try c.decodeIfPresent(String.self, forKey: .script)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        containerName = try c.decodeIfPresent(String.self, forKey: .containerName)
        user = try c.decodeIfPresent(String.self, forKey: .user)
        scriptID = try c.decodeIfPresent(Int.self, forKey: .scriptID)
        appID = try c.decodeIfPresent(String.self, forKey: .appID)
        website = try c.decodeIfPresent(String.self, forKey: .website)
        exclusionRules = try c.decodeIfPresent(String.self, forKey: .exclusionRules)
        dbType = try c.decodeIfPresent(String.self, forKey: .dbType)
        dbName = try c.decodeIfPresent(String.self, forKey: .dbName)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        isDir = try c.decodeIfPresent(Bool.self, forKey: .isDir)
        sourceDir = try c.decodeIfPresent(String.self, forKey: .sourceDir)
        retainCopies = try c.decodeIfPresent(Int.self, forKey: .retainCopies)
        retryTimes = try c.decodeIfPresent(Int.self, forKey: .retryTimes)
        timeout = try c.decodeIfPresent(Int.self, forKey: .timeout)
        ignoreErr = try c.decodeIfPresent(Bool.self, forKey: .ignoreErr)
        sourceAccounts = try c.decodeIfPresent([String].self, forKey: .sourceAccounts)
        downloadAccount = try c.decodeIfPresent(String.self, forKey: .downloadAccount)
        sourceAccountIDs = try c.decodeIfPresent(String.self, forKey: .sourceAccountIDs)
        downloadAccountID = try c.decodeIfPresent(Int.self, forKey: .downloadAccountID)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        secret = try c.decodeIfPresent(String.self, forKey: .secret)
        args = try c.decodeIfPresent(String.self, forKey: .args)
        // 元素形状随面板版本变过（v2.4.x 字符串数组 → v2.5.1 对象数组），
        // 未知形状不得让整条详情解码失败（编辑页预填依赖它）
        urlItems = try? c.decodeIfPresent([CronjobURLItem].self, forKey: .urlItems)
        files = try c.decodeIfPresent([CronjobFileItem].self, forKey: .files)
        scopes = try c.decodeIfPresent([String].self, forKey: .scopes)
        snapshotRule = try c.decodeIfPresent(CronjobSnapshotRuleInfo.self, forKey: .snapshotRule)
        withImage = try c.decodeIfPresent(Bool.self, forKey: .withImage)
        ignoreAppIDs = try c.decodeIfPresent([Int].self, forKey: .ignoreAppIDs)
        hasAlert = try c.decodeIfPresent(Bool.self, forKey: .hasAlert)
        alertCount = try c.decodeIfPresent(Int.self, forKey: .alertCount)
        alertTitle = try c.decodeIfPresent(String.self, forKey: .alertTitle)
        alertMethod = try c.decodeIfPresent(String.self, forKey: .alertMethod)
        alertMethodItems = try c.decodeIfPresent([String].self, forKey: .alertMethodItems)
        alertTriggerMode = try c.decodeIfPresent(String.self, forKey: .alertTriggerMode)
    }
}

// MARK: - 创建/编辑计划任务

// 分组模型统一见 PanelShared/Models/Group.swift（PanelGroup），
// 计划任务/脚本/网站三套分组 DTO 一致

/// 备份账号
nonisolated struct BackupOption: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let type: String?
    let isPublic: Bool?
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case isPublic
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeDefault(Int.self, forKey: .id, 0)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic)
    }
}

/// 数据库实例项（GET /api/v2/databases/db/item/<type> 返回）
nonisolated struct DBItemOption: Decodable, Identifiable, Hashable {
    let id: Int
    let from: String?
    let database: String?     // 服务名，如 "mysql"
    let name: String?         // 数据库名
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case id
        case from
        case database
        case name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeDefault(Int.self, forKey: .id, 0)
        from = try c.decodeIfPresent(String.self, forKey: .from)
        database = try c.decodeIfPresent(String.self, forKey: .database)
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
}

/// 手动执行计划任务请求
nonisolated struct CronjobHandleRequest: Encodable {
    let id: Int
}

/// 启用/停用计划任务请求（POST /api/v2/cronjobs/status）
nonisolated struct CronjobUpdateStatusRequest: Encodable {
    let id: Int
    let status: String
}

/// 删除计划任务请求
nonisolated struct CronjobDeleteRequest: Encodable {
    let ids: [Int]
    var cleanData: Bool = false
    var cleanRemoteData: Bool = false
}

// MARK: - 执行记录

/// 执行记录查询请求
nonisolated struct CronjobRecordSearchRequest: Encodable {
    let page: Int
    let pageSize: Int
    let cronjobID: Int
    let startTime: String
    let endTime: String
    let status: String
}

/// 执行记录列表响应
typealias CronjobRecordListResponse = PageEnvelope<CronjobRecord>

/// 单条执行记录
nonisolated struct CronjobRecord: Decodable, Identifiable, Hashable {
    let id: Int?
    let taskID: String?
    let startTime: String?
    let status: String?
    let message: String?
    let interval: Int?
    let file: String?
    let targetPath: String?

    /// 状态颜色
    var statusColor: Color {
        switch (status ?? "").lowercased() {
        case "success":  return .green
        case "failed":   return .red
        case "waiting":  return .orange
        default:         return .secondary
        }
    }

    /// 状态中文
    var statusDisplay: String {
        switch (status ?? "").lowercased() {
        case "success":  return L10n.t("成功")
        case "failed":   return L10n.t("失败")
        case "waiting":  return L10n.t("等待中")
        case "running":  return L10n.t("执行中")
        default:         return status ?? L10n.t("未知")
        }
    }

    /// 耗时格式化（毫秒 → 秒）
    var durationDisplay: String {
        guard let ms = interval, ms > 0 else { return "—" }
        let secs = ms / 1000
        if secs >= 60 {
            return L10n.f("%ld 分 %ld 秒", secs / 60, secs % 60)
        }
        return L10n.f("%ld 秒", secs)
    }
}

// MARK: - 任务日志（复用 files/read）

/// 任务日志请求（与 WebsiteLogReadRequest 类似但 taskID 不同）
nonisolated struct CronjobLogRequest: Encodable {
    let type = "task"
    let page: Int
    let pageSize: Int
    let latest: Bool
    let taskID: String
}

/// 任务日志响应
nonisolated struct CronjobLogResponse: Decodable {
    let end: Bool?
    let path: String?
    let total: Int?
    let taskStatus: String?
    let lines: [String]?
    let totalLines: Int?
}

// MARK: - 创建任务请求体（全字段，用于 POST /api/v2/cronjobs）

/// 创建计划任务请求（覆盖 5 种类型，未使用字段保持默认空值）
/// 字段顺序与 1Panel 网页端 POST /api/v2/cronjobs 抓包保持一致。
nonisolated struct CronjobCreateRequest: Encodable {
    var id: Int = 0
    var name: String = ""
    var type: String = "shell"
    var groupID: Int = 0
    var specCustom: Bool = false
    var spec: String = ""
    var specs: [String] = []
    var specObjs: [CronjobSpecObj] = []
    var executor: String = ""
    var isExecutorCustom: Bool = false
    var script: String = ""
    var scriptMode: String = "input"
    var isCustom: Bool = false
    var command: String = ""
    var inContainer: Bool = false
    var containerName: String = ""
    var user: String = "root"
    var scriptID: Int? = nil
    var appID: String = ""
    var website: String = ""
    var ignoreFiles: [String] = []
    var exclusionRules: String = ""
    var dbType: String = "mysql"
    var dbName: String = ""
    var url: String = ""
    var urlItems: [CronjobURLItem] = []
    var isDir: Bool = true
    var files: [CronjobFileItem] = []
    var sourceDir: String = ""
    var snapshotRule = CronjobSnapshotRule()
    var ignoreAppIDs: [Int] = []
    var withImage: Bool = false
    var sourceAccounts: [Int] = []
    var downloadAccount: String = ""
    var sourceAccountIDs: String = ""
    var downloadAccountID: Int = 0
    var sourceAccountItems: [Int] = []
    var websiteList: [String] = []
    var appIdList: [String] = []
    var dbNameList: [String] = []
    var retainCopies: Int = 7
    var ignoreErr: Bool = false
    var retryTimes: Int = 3
    var timeout: Int = 3600
    var timeoutItem: Int = 3600
    var timeoutUnit: String = "s"
    var status: String = ""
    var secret: String = ""
    var hasAlert: Bool = false
    var alertCount: Int = 0
    var alertTitle: String = ""
    var alertMethod: String = ""
    var alertMethodItems: [String] = []
    /// 通知条件（v2.4.0 新增）：failed（默认，仅失败）/ success / both
    var alertTriggerMode: String = "failed"
    var scopes: [String] = []
    /// 备份参数（逗号分隔的字符串，如 "--single-transaction,--quick"）。
    /// 仅 MySQL / MariaDB 备份任务使用，对应网页端的 args 字段。
    var args: String = ""
    /// 备份参数数组（与 args 内容一致，逐项）。对应网页端的 argItems 字段。
    var argItems: [String] = []

    /// 从一组 mysqldump 参数项构造 args / argItems。
    /// 传入 nil 或空数组时两者都清空（表示使用默认参数）。
    mutating func setBackupArgs(from items: [String]?) {
        let cleaned = (items ?? []).filter { !$0.isEmpty }
        args = cleaned.joined(separator: ",")
        argItems = cleaned
    }
}

/// cron 周期描述对象（perHour/perDay/perWeek/perMonth）
nonisolated struct CronjobSpecObj: Encodable {
    var specType: String = "perDay"
    var week: Int = 0
    var day: Int = 0
    var hour: Int = 2
    var minute: Int = 30
    var second: Int = 0
}

/// 快照规则（仅 snapshot 类型使用）
nonisolated struct CronjobSnapshotRule: Encodable {
    var withImage: Bool = false
    var ignoreAppIDs: [Int] = []
}

/// 快照规则（load/info 返回侧；字段全可选容错）
nonisolated struct CronjobSnapshotRuleInfo: Decodable {
    let withImage: Bool?
    let ignoreAppIDs: [Int]?
}

// MARK: - 导入导出（cronjobs/export · import，可选增加-2 抓包 2026-09-16）

/// 字符串形状透传值：接受 null / 字符串 / 字符串数组，编码按解码形状回传。
/// 导出文件中 apps/websites/dbName 等字段的真实形状未全覆盖抓包（样本均为
/// null），严格按数组解码会在形状不符时让整份文件解析失败
nonisolated struct CronjobPassthroughStrings: Codable, Hashable {
    let stringValue: String?
    let arrayValue: [String]?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            stringValue = s
            arrayValue = nil
        } else if let a = try? c.decode([String].self) {
            stringValue = nil
            arrayValue = a
        } else {
            // null 或未知形状（按 null 透传，不阻断整份文件）
            stringValue = nil
            arrayValue = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let s = stringValue {
            try c.encode(s)
        } else if let a = arrayValue {
            try c.encode(a)
        } else {
            try c.encodeNil()
        }
    }
}

/// 整数形状透传值：接受 null / 整数 / 整数数组（sourceAccounts 用）
nonisolated struct CronjobPassthroughInts: Codable, Hashable {
    let intValue: Int?
    let arrayValue: [Int]?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Int.self) {
            intValue = v
            arrayValue = nil
        } else if let a = try? c.decode([Int].self) {
            intValue = nil
            arrayValue = a
        } else {
            intValue = nil
            arrayValue = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let v = intValue {
            try c.encode(v)
        } else if let a = arrayValue {
            try c.encode(a)
        } else {
            try c.encodeNil()
        }
    }
}

/// 导出/导入的任务对象：服务端原样序列化的完整字段（导入时整对象回传，
/// null 字段解码为 nil、编码时省略；形状未定的字段用透传类型防整份解析失败）
nonisolated struct CronjobTransferItem: Codable, Identifiable, Hashable {
    var name: String
    var type: String
    var groupID: Int
    var specCustom: Bool
    var spec: String
    var executor: String
    var scriptMode: String
    var script: String
    var command: String
    var containerName: String
    var user: String
    var url: String
    var scriptName: String
    var apps: CronjobPassthroughStrings?
    var websites: CronjobPassthroughStrings?
    var dbType: String
    var dbName: CronjobPassthroughStrings?
    var exclusionRules: String
    var isDir: Bool
    var sourceDir: String
    var retainCopies: Int
    var retryTimes: Int
    var timeout: Int
    var ignoreErr: Bool
    var snapshotRule: SnapshotRule?
    var secret: String
    var args: String
    /// 访问 URL 任务的逐地址项（面板 v2.5.1 起导出携带，含每个地址的 User-Agent）。
    /// 可选——旧版面板导出文件无此键，解码为 nil、编码时省略（服务端回落 url 逗号串）
    var urlItems: [CronjobURLItem]?
    var sourceAccounts: CronjobPassthroughInts?
    var downloadAccount: String
    var alertCount: Int
    var alertTitle: String
    var alertMethod: String
    /// 通知条件（v2.4.0 新增；可选——旧版面板导出文件无此键，解码为 nil 编码省略）
    var alertTriggerMode: String?

    struct SnapshotRule: Codable, Hashable {
        var withImage: Bool
        var ignoreApps: [String]?
    }

    /// 名称 + 周期组合做行标识（导出对象无服务端 id）
    var id: String { "\(name)|\(spec)" }
}

/// 导出请求（cronjobs/export {ids}；响应 data 为任务数组）
nonisolated struct CronjobExportRequest: Encodable {
    let ids: [Int]
}

/// 导入请求（cronjobs/import {cronjobs:[…]}）
nonisolated struct CronjobImportRequest: Encodable {
    let cronjobs: [CronjobTransferItem]
}
