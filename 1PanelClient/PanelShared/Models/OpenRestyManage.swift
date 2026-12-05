//
//  OpenRestyManage.swift
//  1PanelClient
//
//  OpenResty 管理增强：运行状态 / 性能参数 / HTTPS 其他设置 / 模块管理
//  字段已通过 doc（OpenResty增加功能.md 抓包）验证
//

import Foundation

// MARK: - 运行状态（GET /api/v2/openresty/status）

nonisolated struct OpenRestyStatus: Decodable, Sendable {
    let active: Int
    let accepts: Int
    let handled: Int
    let requests: Int
    let reading: Int
    let writing: Int
    let waiting: Int
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case active
        case accepts
        case handled
        case requests
        case reading
        case writing
        case waiting
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = c.decodeDefault(Int.self, forKey: .active, 0)
        accepts = c.decodeDefault(Int.self, forKey: .accepts, 0)
        handled = c.decodeDefault(Int.self, forKey: .handled, 0)
        requests = c.decodeDefault(Int.self, forKey: .requests, 0)
        reading = c.decodeDefault(Int.self, forKey: .reading, 0)
        writing = c.decodeDefault(Int.self, forKey: .writing, 0)
        waiting = c.decodeDefault(Int.self, forKey: .waiting, 0)
    }
}

// MARK: - 性能参数（POST /api/v2/openresty/scope, scope=http-per）

nonisolated struct OpenRestyScopeRequest: Encodable, Sendable {
    let scope: String
}

/// scope 返回项：{name: "client_max_body_size", params: ["50m"]}；
/// source 为设置该指令的 include 文件（面板 v2.5.1 起下发，nginx.conf 自身设置的为空）
nonisolated struct OpenRestyScopeItem: Decodable, Sendable {
    let name: String
    let params: [String]?
    let source: String?
    // L1 加固：非可选字段容错解码（缺失/null/类型漂移回退默认值）
    enum CodingKeys: String, CodingKey {
        case name
        case params
        case source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.decodeDefault(String.self, forKey: .name, "")
        params = try c.decodeIfPresent([String].self, forKey: .params)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
    }
}

/// 性能参数保存（POST /api/v2/openresty/update）
nonisolated struct OpenRestyParamsUpdateRequest: Encodable, Sendable {
    let scope: String
    let operate: String
    let params: [String: String]
}

// MARK: - 性能参数表单（取值与提交规则；面板 v2.5.1 网页端 nginx/performance 表单同口径）

/// http-per 数值字段（gzip 用开关展示，不在此列）
nonisolated struct OpenRestyPerfField: Hashable, Sendable {
    /// 键名即 nginx 指令名
    let key: String
    /// 字段说明（L10n 键 = 简中原文；元组表喂入 L10n.t，须在 sync-strings.py 的
    /// DYNAMIC_KEYS 登记，静态扫描不可见）
    let desc: String
    /// 输入框右侧的固定单位标注；nil = 标注该值实际带的后缀
    let unit: String?
    /// 非 nil 即时间类字段（网页端 timeKeys）：配置里未写该指令时显示的 nginx 内置
    /// 默认值（带单位，如 "60s"）；保存时与载入值相同则不提交，改动后须大于 0。
    /// nil = 必填，保存时恒提交
    let builtInDefault: String?
    /// 进入面板 http-per 白名单的最低版本——更低版本的面板读不到也存不进（提交被
    /// 服务端按白名单丢弃），不展示；nil = 一直支持
    let sincePanelVersion: String?

    /// 面板版本未知按支持（客户端基线 v2.5.1）
    func isSupported(panelVersion: String?) -> Bool {
        guard let sincePanelVersion else { return true }
        return PanelVersionTools.compare(panelVersion, sincePanelVersion) != .orderedAscending
    }

    /// 表单字段顺序（与网页端 performance 表单一致：原 6 项在前，三项反向代理超时在后）
    static let all: [OpenRestyPerfField] = [
        OpenRestyPerfField(key: "server_names_hash_bucket_size", desc: "服务器名字的hash表大小", unit: nil,
                           builtInDefault: nil, sincePanelVersion: nil),
        OpenRestyPerfField(key: "client_header_buffer_size", desc: "客户端请求的头buffer大小", unit: "K",
                           builtInDefault: nil, sincePanelVersion: nil),
        OpenRestyPerfField(key: "client_max_body_size", desc: "最大上传文件", unit: "MB",
                           builtInDefault: nil, sincePanelVersion: nil),
        OpenRestyPerfField(key: "keepalive_timeout", desc: "连接超时时间", unit: nil,
                           builtInDefault: nil, sincePanelVersion: nil),
        OpenRestyPerfField(key: "gzip_min_length", desc: "最小压缩文件", unit: "KB",
                           builtInDefault: nil, sincePanelVersion: nil),
        OpenRestyPerfField(key: "gzip_comp_level", desc: "压缩率", unit: nil,
                           builtInDefault: nil, sincePanelVersion: nil),
        // 面板 v2.5.0 起 ScopeKeyMap[http-per] 新增；全新 nginx.conf 的 http 块通常不写，
        // 显示 nginx 内置默认值 60s
        OpenRestyPerfField(key: "proxy_connect_timeout", desc: "与后端建立连接的超时时间", unit: nil,
                           builtInDefault: "60s", sincePanelVersion: "v2.5.0"),
        OpenRestyPerfField(key: "proxy_send_timeout", desc: "向后端发送请求的超时时间", unit: nil,
                           builtInDefault: "60s", sincePanelVersion: "v2.5.0"),
        OpenRestyPerfField(key: "proxy_read_timeout", desc: "等待后端响应的超时时间", unit: nil,
                           builtInDefault: "60s", sincePanelVersion: "v2.5.0"),
    ]
}

nonisolated enum OpenRestyPerfForm {
    /// "32k" → ("32", "k")；"512" → ("512", "")；"1m30s" → ("1", "m30s")（后缀原样保留）
    static func splitValue(_ raw: String) -> (num: String, suffix: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let num = String(trimmed.prefix { !$0.isLetter })
        let suffix = String(trimmed.dropFirst(num.count))
        return (num, suffix)
    }

    /// scope 响应回填的表单基线（可编辑的数字部分由视图持有，保存时与基线合成参数）
    struct Baseline: Equatable, Sendable {
        /// 各字段原始值的字母后缀（32k → k），保存时拼回
        var suffixes: [String: String] = [:]
        /// 由 include 文件设置的指令：key → 来源文件（gzip 亦在此列）。只读、不提交——写进
        /// nginx.conf 会与被包含文件的值重复而通不过配置检查
        var sourced: [String: String] = [:]
        /// 时间类字段载入时的完整原值（配置里的值；配置未写则为内置默认值）。
        /// 保存时与之相同即未改动，不提交（网页端 baseline 同口径）
        var timeValues: [String: String] = [:]
        var gzipOn = true
        /// 是否读到了任何字段（空则视为无数据，禁用保存）
        var isEmpty = true
    }

    /// scope 响应 → 表单基线与各字段初值（仅收录 fields 内的键；gzip 归入开关；
    /// 同名指令出现多次以最后一个为准，与网页端一致）。配置里未写或写了空值的时间类
    /// 字段预填 nginx 内置默认值
    static func load(_ items: [OpenRestyScopeItem], fields: [OpenRestyPerfField]) -> (baseline: Baseline, values: [String: String]) {
        var baseline = Baseline()
        var values: [String: String] = [:]
        var byName: [String: OpenRestyScopeItem] = [:]
        for item in items {
            if item.name == "gzip" {
                baseline.gzipOn = (item.params?.first ?? "").lowercased() != "off"
                if let source = item.source, !source.isEmpty {
                    baseline.sourced["gzip"] = source
                }
            } else {
                byName[item.name] = item
            }
        }
        for field in fields {
            var raw = byName[field.key]?.params?.first ?? ""
            if raw.isEmpty, let defaultValue = field.builtInDefault { raw = defaultValue }
            guard !raw.isEmpty else { continue }
            let (num, suffix) = splitValue(raw)
            values[field.key] = num
            baseline.suffixes[field.key] = suffix
            if field.builtInDefault != nil { baseline.timeValues[field.key] = raw }
            if let source = byName[field.key]?.source, !source.isEmpty {
                baseline.sourced[field.key] = source
            }
        }
        baseline.isEmpty = values.isEmpty
        return (baseline, values)
    }

    enum ValidationError: Error, Equatable, Sendable {
        /// 必填项缺失或不是数字
        case incomplete
        /// 时间类字段不是大于 0 的整数（0 会让每个请求立即超时；nginx 时间不接受小数秒）
        case invalidTimeout
    }

    /// 表单值 → /openresty/update 的 params：
    /// - include 来源的字段（含 gzip）不提交（网页端对 sources 内的键一律 delete），
    ///   其余情况 gzip 恒提交；
    /// - 时间类字段：留空或与载入值相同 → 不提交（配置没写的内置默认不必落盘），
    ///   改动后须为大于 0 的整数；
    /// - 其余字段必填且须为数字
    static func params(
        fields: [OpenRestyPerfField], baseline: Baseline, values: [String: String], gzipOn: Bool
    ) throws -> [String: String] {
        var params: [String: String] = [:]
        if baseline.sourced["gzip"] == nil {
            params["gzip"] = gzipOn ? "on" : "off"
        }
        for field in fields {
            if baseline.sourced[field.key] != nil { continue }
            let num = (values[field.key] ?? "").trimmingCharacters(in: .whitespaces)
            let raw = num + (baseline.suffixes[field.key] ?? "")
            if let loaded = baseline.timeValues[field.key] {
                guard !num.isEmpty, raw != loaded else { continue }
                guard let value = UInt64(num), value > 0 else { throw ValidationError.invalidTimeout }
                params[field.key] = raw
                continue
            }
            guard Double(num) != nil else { throw ValidationError.incomplete }
            params[field.key] = raw
        }
        return params
    }
}

// MARK: - 其他设置（GET/POST /api/v2/openresty/https）

nonisolated struct OpenRestyHTTPSConfig: Decodable, Sendable {
    var https: Bool?
    var sslRejectHandshake: Bool?
}

/// POST /openresty/https：operate 由 HTTPS 开关决定（on=enable / off=disable），
/// sslRejectHandshake 始终回传当前值
nonisolated struct OpenRestyHTTPSUpdateRequest: Encodable, Sendable {
    let operate: String
    let sslRejectHandshake: Bool
}

// MARK: - 模块（GET /api/v2/openresty/modules）

nonisolated struct OpenRestyModulesResponse: Decodable, Sendable {
    let mirror: String?
    let dynamicSupported: Bool?
    let modules: [OpenRestyModule]?
}

/// 模块构建产物（服务端 dto.NginxModuleArtifact：name/path/checksum）
nonisolated struct OpenRestyModuleArtifact: Decodable, Hashable, Sendable {
    var name: String?
    var path: String?
    var checksum: String?
}

/// OpenResty 模块；开启/关闭时需把完整对象原样回传并附加 operate。
/// 逐字段宽松解码（try?）：单个字段类型变化（如 artifacts null ↔ 数组）
/// 不应拖垮整个模块列表。
nonisolated struct OpenRestyModule: Decodable, Hashable, Sendable, Identifiable {
    var name: String
    var custom: Bool?
    var script: String?
    var packages: String?
    var params: String?
    var enable: Bool?
    var buildMode: String?
    var provider: String?
    var loadOrder: Int?
    var buildStatus: String?
    var loadStatus: String?
    /// 构建前为 null，构建后为产物数组（服务端 []dto.NginxModuleArtifact）
    var artifacts: [OpenRestyModuleArtifact]?
    var lastError: String?

    var id: String { name }

    /// 是否动态模块（静态模块无开关，构建走全量重建）
    var isDynamic: Bool { buildMode?.lowercased() == "dynamic" }

    init(name: String,
         custom: Bool? = nil,
         script: String? = nil,
         packages: String? = nil,
         params: String? = nil,
         enable: Bool? = nil,
         buildMode: String? = nil,
         provider: String? = nil,
         loadOrder: Int? = nil,
         buildStatus: String? = nil,
         loadStatus: String? = nil,
         artifacts: [OpenRestyModuleArtifact]? = nil,
         lastError: String? = nil) {
        self.name = name
        self.custom = custom
        self.script = script
        self.packages = packages
        self.params = params
        self.enable = enable
        self.buildMode = buildMode
        self.provider = provider
        self.loadOrder = loadOrder
        self.buildStatus = buildStatus
        self.loadStatus = loadStatus
        self.artifacts = artifacts
        self.lastError = lastError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        custom = try? c.decode(Bool.self, forKey: .custom)
        script = try? c.decode(String.self, forKey: .script)
        packages = try? c.decode(String.self, forKey: .packages)
        params = try? c.decode(String.self, forKey: .params)
        enable = try? c.decode(Bool.self, forKey: .enable)
        buildMode = try? c.decode(String.self, forKey: .buildMode)
        provider = try? c.decode(String.self, forKey: .provider)
        loadOrder = try? c.decode(Int.self, forKey: .loadOrder)
        buildStatus = try? c.decode(String.self, forKey: .buildStatus)
        loadStatus = try? c.decode(String.self, forKey: .loadStatus)
        artifacts = try? c.decode([OpenRestyModuleArtifact].self, forKey: .artifacts)
        lastError = try? c.decode(String.self, forKey: .lastError)
    }

    enum CodingKeys: String, CodingKey {
        case name, custom, script, packages, params, enable
        case buildMode, provider, loadOrder, buildStatus, loadStatus
        case artifacts, lastError
    }
}

/// POST /openresty/modules/update：字段对齐服务端 request.NginxModuleUpdate
/// （operate/name/script/packages/enable/params/buildMode/provider/loadOrder，
/// 有 oneof 校验；其余字段服务端不接收）
nonisolated struct OpenRestyModuleUpdateRequest: Encodable, Sendable {
    let operate: String
    let name: String
    let script: String
    let packages: String
    let enable: Bool
    let params: String
    let buildMode: String
    let provider: String
    let loadOrder: Int

    init(module: OpenRestyModule, enable: Bool) {
        self.operate = "update"
        self.name = module.name
        self.script = module.script ?? ""
        self.packages = module.packages ?? ""
        self.enable = enable
        self.params = module.params ?? ""
        self.buildMode = module.buildMode ?? "dynamic"
        self.provider = module.provider ?? "local"
        self.loadOrder = module.loadOrder ?? 0
    }
}

/// POST /openresty/build：构建目标为所有 enable=true 的模块
nonisolated struct OpenRestyBuildRequest: Encodable, Sendable {
    let taskID: String
    let mirror: String
    let modules: [String]
    let force: Bool
}
