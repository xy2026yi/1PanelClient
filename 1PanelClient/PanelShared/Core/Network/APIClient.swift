//
//  APIClient.swift
//  1PanelClient
//

import Foundation
import CryptoKit
import os

/// 初始化后全为 let（URLSession 自身线程安全），可跨隔离域共享
/// （ServerCardMonitor 任务组、共享缓存 ClientCache）
extension APIClient: @unchecked Sendable {}

final class APIClient {
    let server: ServerConfig
    private let session: URLSession
    /// SSE 流式专用 session（无超时，用于日志查看等长连接）
    private let streamSession: URLSession
    /// 上传/下载专用 session（长超时，用于大文件传输）
    private let transferSession: URLSession

    /// 纯配置构造（三个 URLSession + let 赋值），无主线程状态：
    /// 标 nonisolated 使 ServerCardMonitor 的并发任务组可在隔离域外直接构造，
    /// 否则默认 MainActor 隔离下该处是 Swift 6 错误
    /// - Parameters:
    ///   - protocolClasses: URLProtocol 注入（单测 mock 用，nil=正常网络栈；与
    ///     SessionAuthClient 同款约定）。全局 URLProtocol.registerClass 对带自定义
    ///     configuration 的 session 不生效，联调只能经此注入
    nonisolated init(server: ServerConfig, protocolClasses: [AnyClass]? = nil) {
        self.server = server
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.httpCookieStorage = nil
        if let protocolClasses { config.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: config)

        let streamConfig = URLSessionConfiguration.default
        streamConfig.timeoutIntervalForRequest = .infinity
        streamConfig.timeoutIntervalForResource = .infinity
        streamConfig.httpCookieAcceptPolicy = .always
        if let protocolClasses { streamConfig.protocolClasses = protocolClasses }
        self.streamSession = URLSession(configuration: streamConfig)

        // 上传/下载专用：大文件传输不受 15s/30s 超时限制
        let transferConfig = URLSessionConfiguration.default
        transferConfig.timeoutIntervalForRequest = 60          // 单个分片/请求超时
        transferConfig.timeoutIntervalForResource = .infinity  // 整体传输不限时
        transferConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        transferConfig.urlCache = nil
        transferConfig.httpCookieAcceptPolicy = .always
        if let protocolClasses { transferConfig.protocolClasses = protocolClasses }
        self.transferSession = URLSession(configuration: transferConfig)
    }

    /// 服务器移除（ClientCache.purge）时调用：释放三个 session 的连接池。
    /// finishTasksAndInvalidate 让在途请求完成，此后该实例不再接受新请求。
    /// 除此之外任何路径不得调用——持有者可能还会发请求（见 APIClientCache 失效纪律）。
    /// nonisolated：purge 在隔离域外执行
    nonisolated func invalidate() {
        session.finishTasksAndInvalidate()
        streamSession.finishTasksAndInvalidate()
        transferSession.finishTasksAndInvalidate()
    }

    // MARK: - Token 签名

    /// 1Panel v2 签名：Token = MD5("1panel" + apiKey + timestamp)。
    /// 纯函数独立出来，便于单测固定向量
    nonisolated static func token(apiKey: String, timestamp: String) -> String {
        let raw = "1panel" + apiKey + timestamp
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func generateHeaders() -> [String: String] {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        var headers = [
            "1Panel-Token": Self.token(apiKey: server.apiKey, timestamp: timestamp),
            "1Panel-Timestamp": timestamp,
            "Content-Type": "application/json",
            // 1Panel 后端按 Accept-Language 本地化 API message（go-i18n）：
            // 跟随 App 生效语言，英文模式下后端错误/提示文案不再是中文。
            // 更新日志 content 仍由面板端运行环境（edition）决定，不受此影响。
            // 注意发 "zh" 而非 "zh-CN"：后端 tags 等接口的翻译表以 toLower(原始头) 为 key
            // 精确匹配（common.GetLang 原样返回），"zh-cn" 会查不到而回落空串
            "Accept-Language": L10n.shared.isEnglishEffective ? "en" : "zh"
        ]
        // 多机管理：注入当前操作节点（core/init/router/proxy.go 按此路由到对应 agent；
        // 未设置 = local 本机；显式 ?operateNode= 查询参数优先级更高，不受此影响）
        if let node = NodeScope.headerValue(for: server.id) {
            headers["CurrentNode"] = node
        }
        return headers
    }

    /// 当前操作节点的 operateNode 查询参数（跟随多机管理切换；查询参数优先级高于 CurrentNode 请求头）。
    /// WebSocket、任务中心等需要显式按节点路由的调用方使用
    var operateNodeQuery: [URLQueryItem] {
        [URLQueryItem(name: "operateNode", value: NodeScope.current(for: server.id) ?? "local")]
    }

    // MARK: - 核心请求

    func send<T: Decodable>(
        path: String,
        method: String = "POST",
        body: (any Encodable)? = nil,
        queryItems: [URLQueryItem]? = nil,
        timeout: TimeInterval? = nil,
        as type: T.Type
    ) async throws -> T {
        try SecurityGate.check(server)
        guard var components = URLComponents(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }
        if let queryItems, !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        // 个别同步阻塞接口（如 Node 模块安装，面板设 10 分钟）需覆盖默认 15s 超时
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = method
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        } else if method == "POST" {
            request.httpBody = Data("{}".utf8)
        }
        // 请求体快照：业务错误时随响应一并打出（定位“网页正常、App 500”类
        // 请求差异用，如 supervisor 日志的 id 缺省问题）
        let debugBody = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        // 安全入口拦截检测
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
            throw APIError.htmlBlocked
        }

        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw APIError.httpError(http.statusCode, msg)
        }

        // 优先走业务包装
        // 解码经 nonisolated async 辅助（审计 D4）：在全局并发执行器上执行，
        // pageSize 200/500 的大列表 decode 不占用调用方（多为 @MainActor VM）的主线程
        if let wrapped = try? await Self.decode(data, as: APIResponse<T>.self) {
            if wrapped.isSuccess, let value = wrapped.data {
                return value
            }
            if wrapped.code == 200 {
                // code=200 但 data=null：集合类型回退为空集合
                // （服务端空列表会序列化为 null，如 /backups/record/size 无记录时）
                if let empty = (T.self as? EmptyInitializable.Type)?.emptyInstance() as? T {
                    return empty
                }
                if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T {
                    return empty
                }
                // 非集合类型的 data:null 无法回退空值：给出明确提示而不是空 message 的「业务错误200」
                throw APIError.businessError(200, L10n.t("接口未返回数据"))
            }
            #if DEBUG
            Logger(subsystem: "com.xy.1PanelClient.debug", category: "api")
                .warning("[API-DEBUG] \(path, privacy: .public) \(debugBody, privacy: .public) -> \(String(data: data.prefix(2048), encoding: .utf8) ?? "", privacy: .public)")
            #endif
            throw APIError.businessError(wrapped.code, wrapped.message ?? "")
        }

        // 裸 JSON
        do {
            return try await Self.decode(data, as: T.self)
        } catch {
            // 解码失败与业务错误同样打 DEBUG 日志：字段类型不匹配时
            // 直接可见原始返回，避免「静默空列表」式的排查盲区
            #if DEBUG
            Logger(subsystem: "com.xy.1PanelClient.debug", category: "api")
                .warning("[API-DEBUG] 解码失败 \(path, privacy: .public) -> \(String(data: data.prefix(2048), encoding: .utf8) ?? "", privacy: .public)")
            #endif
            throw APIError.decodingError(error.localizedDescription)
        }
    }

    /// 统一解码入口：nonisolated async → 全局并发执行器（不占主 actor）；
    /// 每次新建 decoder 与原实现一致，无共享可变状态
    nonisolated private static func decode<U: Decodable>(_ data: Data, as type: U.Type) async throws -> U {
        try JSONDecoder().decode(U.self, from: data)
    }

    // 便捷方法：只要知道成功即可
    func sendRaw(
        path: String,
        method: String = "POST",
        body: (any Encodable)? = nil,
        extraHeaders: [String: String]? = nil
    ) async throws -> Data {
        try SecurityGate.check(server)
        guard let url = URL(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = method
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }
        for (k, v) in extraHeaders ?? [:] {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        } else if method == "POST" {
            request.httpBody = Data("{}".utf8)
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
            throw APIError.htmlBlocked
        }
        guard (200...299).contains(http.statusCode) else {
            throw APIError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// 获取二进制图片数据（如应用图标）
    /// 返回原始 Data，调用方需自行包装成 UIImage
    func fetchImage(path: String, queryItems: [URLQueryItem]? = nil) async throws -> Data {
        try SecurityGate.check(server)
        guard var components = URLComponents(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }
        if let queryItems, !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "GET"
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }

        // 面板 v2.5.1 起 /apps/icon 对远程图标不再代理图片字节，而是 302 跳到图标外链
        // （上游 api/v2/app.go：appicon.IsRemoteURL → c.Redirect）。系统默认跟随重定向
        // 会把本请求的全部自定义头（1Panel-Token / 1Panel-Timestamp / CurrentNode）
        // 原样带给跳转目标——面板凭据不得离开面板主机，故禁用自动跳转，3xx 时改走
        // 无凭据的独立请求取图
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate.shared)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if (300...399).contains(http.statusCode) {
            return try await fetchRedirectedImage(from: http, panelURL: url)
        }
        // 图标可能返回 html（被安全入口拦截）或 json 错误体
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
            throw APIError.htmlBlocked
        }
        guard (200...299).contains(http.statusCode) else {
            throw APIError.httpError(http.statusCode, L10n.t("图标请求失败"))
        }
        // 防御：若返回 JSON 错误体（业务错误），抛出
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("application/json") {
            throw APIError.businessError(500, L10n.t("图标接口返回 JSON"))
        }
        return data
    }

    /// 图标外链取图：逐跳校验目标地址（见 imageRedirectTarget），**不携带任何面板凭据**
    ///（无签名头 / 入口码 / Cookie），最多跟随 3 跳；返回体沿用图标接口同款 html / json 防御
    private func fetchRedirectedImage(from response: HTTPURLResponse, panelURL: URL) async throws -> Data {
        var next = try Self.imageRedirectTarget(response, panelURL: panelURL)
        // 外链累计不超过默认资源超时量级，避免慢图拖住列表
        for hop in 0..<4 {
            var request = URLRequest(url: next)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.httpMethod = "GET"
            let (data, raw): (Data, URLResponse)
            do {
                (data, raw) = try await session.data(for: request, delegate: NoRedirectDelegate.shared)
            } catch {
                throw APIError.networkError(error)
            }
            guard let http = raw as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            if (300...399).contains(http.statusCode) {
                guard hop < 3 else {
                    throw APIError.httpError(http.statusCode, L10n.t("图标请求失败"))
                }
                next = try Self.imageRedirectTarget(http, panelURL: panelURL)
                continue
            }
            if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
                throw APIError.htmlBlocked
            }
            guard (200...299).contains(http.statusCode) else {
                throw APIError.httpError(http.statusCode, L10n.t("图标请求失败"))
            }
            if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("application/json") {
                throw APIError.businessError(500, L10n.t("图标接口返回 JSON"))
            }
            return data
        }
        throw APIError.invalidResponse
    }

    /// 图标 3xx 的跳转目标校验（纯函数，internal 供单测）。跳转地址由面板按应用商店
    /// 元数据给出，客户端不应无条件信任：
    /// - 仅 http / https，必须带主机，不得含 userinfo；
    /// - 与面板同源（scheme + host + port 一致）直接放行——反向代理 / 同机图标；
    /// - 跨源时拒绝环回 / 私有 / 链路本地 / 组播保留地址与无点号的单标签主机名
    ///   （localhost 等）：面板给的跳转不该把客户端变成对用户内网其它设备发盲请求的
    ///   跳板；公网域名与公网地址放行（域名不做解析，按字面判定）。
    /// 不合格一律按图标请求失败处理，调用方回退到字母 / 图标占位
    static func imageRedirectTarget(_ response: HTTPURLResponse, panelURL: URL) throws -> URL {
        guard let raw = response.value(forHTTPHeaderField: "Location"),
              let target = URL(string: raw, relativeTo: panelURL)?.absoluteURL,
              let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = target.host?.lowercased(), !host.isEmpty,
              target.user == nil, target.password == nil else {
            throw APIError.httpError(response.statusCode, L10n.t("图标请求失败"))
        }
        let panelScheme = panelURL.scheme?.lowercased() ?? ""
        let panelHost = panelURL.host?.lowercased() ?? ""
        let isSameOrigin = host == panelHost
            && scheme == panelScheme
            && (target.port ?? Self.defaultPort(scheme)) == (panelURL.port ?? Self.defaultPort(panelScheme))
        if isSameOrigin { return target }
        if Self.isNonPublicHost(host) {
            throw APIError.httpError(response.statusCode, L10n.t("图标请求失败"))
        }
        return target
    }

    nonisolated private static func defaultPort(_ scheme: String) -> Int {
        scheme == "https" ? 443 : 80
    }

    /// 是否环回 / 私有 / 链路本地 / 保留地址，或无法判定为公网的主机名。
    /// IPv4 按点分十进制段判定；IPv6 字面量（URL.host 对其保留方括号）按前缀判定
    nonisolated static func isNonPublicHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            return isNonPublicIPv6(String(host.dropFirst().dropLast()).lowercased())
        }
        // 未加方括号的 IPv6 字面量（URL 不应给出）按非公网处理
        if host.contains(":") { return true }
        // 含点号且无字母 = IPv4 字面量（含非法形态，交由段判定拒绝）
        if host.contains("."), !host.contains(where: { $0.isLetter }) {
            return isNonPublicIPv4(host)
        }
        // 域名：无点号的单标签名（localhost / 内网主机名）与本地后缀视为内网
        if !host.contains(".") { return true }
        return [".local", ".localhost", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
    }

    /// IPv6 字面量是否非公网：未指定 / 环回 / ULA fc00::/7 / 链路本地 fe80::/10 /
    /// 组播 ff00::/8；IPv4 映射地址（::ffff:a.b.c.d）按内嵌 IPv4 判定
    nonisolated private static func isNonPublicIPv6(_ addr: String) -> Bool {
        if addr == "::" || addr == "::1" { return true }
        if addr.hasPrefix("fc") || addr.hasPrefix("fd") { return true }
        if addr.hasPrefix("fe8") || addr.hasPrefix("fe9")
            || addr.hasPrefix("fea") || addr.hasPrefix("feb") { return true }
        if addr.hasPrefix("ff") { return true }
        if let colon = addr.lastIndex(of: ":"), addr.contains(".") {
            return isNonPublicIPv4(String(addr[addr.index(after: colon)...]))
        }
        return false
    }

    /// 点分 IPv4 是否落在非公网段（解析失败按非公网处理）
    nonisolated private static func isNonPublicIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return true }
        var octets: [Int] = []
        for part in parts {
            guard part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value <= 255 else { return true }
            octets.append(value)
        }
        let a = octets[0], b = octets[1]
        if a == 0 || a == 10 || a == 127 { return true }                    // 本网络 / 私有 / 环回
        if a == 100 && (64...127).contains(b) { return true }               // CGNAT 100.64/10
        if a == 169 && b == 254 { return true }                              // 链路本地
        if a == 172 && (16...31).contains(b) { return true }                // 私有 172.16/12
        if a == 192 && b == 168 { return true }                              // 私有 192.168/16
        if a == 192 && b == 0 && octets[2] == 0 { return true }             // 192.0.0.0/24
        if a == 198 && (b == 18 || b == 19) { return true }                  // 基准测试 198.18/15
        if a >= 224 { return true }                                          // 组播 / 保留 / 广播
        return false
    }

    // MARK: - 文件上传/下载

    /// multipart/form-data 上传。
    /// - Parameters:
    ///   - path: 接口路径（filesUpload 或 filesChunkUpload）
    ///   - fields: 普通表单字段（如 path/overwrite/filename/chunkIndex/chunkCount）
    ///   - fileFieldName: 文件字段名（直传为 "file"，分片为 "chunk"）
    ///   - fileName: 文件名
    ///   - mimeType: MIME 类型
    ///   - fileData: 文件（分片）二进制数据
    func uploadMultipart(
        path: String,
        fields: [String: String],
        fileFieldName: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) async throws {
        try SecurityGate.check(server)
        guard let url = URL(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        // 普通字段（value 是报文体，无需转义；name 占 header 语法位需转义）
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(Self.escapedMultipartToken(name))\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        // 文件字段（filename 来自用户文件名：引号/反斜杠转义、CR/LF 剔除，防报文结构被破坏）
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(Self.escapedMultipartToken(fileFieldName))\"; filename=\"\(Self.escapedMultipartToken(fileName))\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n".utf8))
        // 结束边界
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }
        // 覆盖默认的 JSON Content-Type
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await transferSession.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
            throw APIError.htmlBlocked
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw APIError.httpError(http.statusCode, msg)
        }
        // 解析业务信封（如 {code:200, message:"1 files upload success"}）
        if let wrapped = try? JSONDecoder().decode(APIResponse<EmptyResponse>.self, from: data) {
            if !wrapped.isSuccess {
                throw APIError.businessError(wrapped.code, wrapped.message ?? L10n.t("上传失败"))
            }
        }
    }

    /// multipart 头部 token（Content-Disposition 的 name/filename）转义：
    /// 转义引号与反斜杠，剔除 CR/LF
    private static func escapedMultipartToken(_ token: String) -> String {
        token
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .filter { $0 != "\r" && $0 != "\n" }
    }

    /// 流式下载文件到临时目录，实时回报进度。
    /// - Parameters:
    ///   - path: 接口路径（filesDownload）
    ///   - queryItems: 查询参数（operateNode + path）
    ///   - fileName: 保存的文件名
    ///   - progress: 进度回调（0...1，-1 表示总大小未知）
    /// - Returns: 下载完成的本地文件 URL
    func downloadFile(
        path: String,
        queryItems: [URLQueryItem],
        fileName: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        try SecurityGate.check(server)
        guard var components = URLComponents(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "GET"
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await transferSession.bytes(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if let ct = http.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
            throw APIError.htmlBlocked
        }
        guard (200...299).contains(http.statusCode) else {
            throw APIError.httpError(http.statusCode, L10n.t("下载失败"))
        }

        let totalSize = http.expectedContentLength
        // 只取最后一段文件名（防服务端异常数据拼出目录穿越路径），并加 UUID 前缀：
        // 同名文件的并行下载不再写同一个临时文件互相覆盖
        let safeName = (fileName as NSString).lastPathComponent
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(safeName)")
        // 覆盖旧的同名临时文件
        try? FileManager.default.removeItem(at: destURL)
        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destURL)
        defer { try? handle.close() }

        var received: Int64 = 0
        var buffer = Data()
        // 用 AsyncBytes 逐块读取并落盘，避免大文件整体载入内存
        do {
            for try await byte in bytes {
                buffer.append(byte)
                received += 1
                if buffer.count >= 64 * 1024 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
                if received % (256 * 1024) == 0 {
                    // 主动响应取消：AsyncBytes 只在缓冲耗尽后才会察觉 Task 取消，
                    // 不主动检查的话取消后还会继续消费已缓冲的数据（进度条多走几秒）
                    if Task.isCancelled { throw CancellationError() }
                    if totalSize > 0 {
                        progress?(Double(received) / Double(totalSize))
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            throw APIError.networkError(error)
        }
        progress?(totalSize > 0 ? 1 : -1)
        return destURL
    }

    // MARK: - POST 下载（双形态响应）

    /// POST 触发的文件下载（证书 zip 等）。不同版本面板响应形态不同：
    /// - 新版（dev-v2+）：直接回附件二进制流，Content-Disposition 携带文件名；
    ///   若服务端以重定向到站内下载地址，URLSession 自动跟随、最终仍落到这里
    /// - 旧版：回 JSON 业务包（data 为 {url:"/<uuid>"} 或纯字符串路径），需再
    ///   GET 一次取真正的压缩包（备份记录下载的返回路径与此同型）
    /// 站内 url 仅接受以单个 "/" 开头的相对路径并拼到面板自身 baseURL：
    /// 绝对地址 / 协议相对地址（//host）一律拒绝，防服务端异常数据把下载引向任意主机
    func downloadPOST(
        path: String,
        body: (any Encodable)? = nil,
        fallbackFileName: String
    ) async throws -> (data: Data, fileName: String) {
        try SecurityGate.check(server)
        guard let url = URL(string: server.normalizedBaseURL + path) else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "POST"
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        } else {
            request.httpBody = Data("{}".utf8)
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/html") {
            throw APIError.htmlBlocked
        }
        guard (200...299).contains(http.statusCode) else {
            throw APIError.httpError(http.statusCode, L10n.t("下载失败"))
        }

        // JSON 形态判定：Content-Type 声明 json，或 body 以 { 开头——
        // 个别面板 Content-Type 标注不可靠（text/plain 回 JSON），靠前缀
        // 嗅探兜底；zip 魔数是 PK 不会误伤，解不出路径会明确报
        // 「下载地址无效」而不是把错误 JSON 存成坏 zip
        if Self.isJSONDownloadBody(contentType: contentType, data: data) {
            // 旧版形态：JSON 里取站内路径再 GET 压缩包。
            // 相对路径拼到面板 baseURL；绝对地址仅放行与面板同源的 http/https
            //（防服务端异常数据把下载引向任意主机）
            let downloadPath = try Self.inPanelDownloadPath(from: data)
            guard let fileURL = Self.resolveInPanelURL(downloadPath, baseURL: server.normalizedBaseURL) else {
                throw APIError.businessError(400, L10n.t("下载地址无效"))
            }
            var getRequest = URLRequest(url: fileURL)
            getRequest.cachePolicy = .reloadIgnoringLocalCacheData
            getRequest.httpMethod = "GET"
            for (k, v) in generateHeaders() {
                getRequest.setValue(v, forHTTPHeaderField: k)
            }
            let (fileData, fileResponse): (Data, URLResponse)
            do {
                (fileData, fileResponse) = try await session.data(for: getRequest)
            } catch {
                throw APIError.networkError(error)
            }
            guard let fileHTTP = fileResponse as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            if let ct = fileHTTP.value(forHTTPHeaderField: "Content-Type"), ct.contains("text/html") {
                throw APIError.htmlBlocked
            }
            guard (200...299).contains(fileHTTP.statusCode) else {
                throw APIError.httpError(fileHTTP.statusCode, L10n.t("下载失败"))
            }
            let name = Self.fileName(fromContentDisposition: fileHTTP.value(forHTTPHeaderField: "Content-Disposition"))
                ?? fallbackFileName
            return (fileData, name)
        }

        // 新版形态：响应体即文件内容
        let name = Self.fileName(fromContentDisposition: http.value(forHTTPHeaderField: "Content-Disposition"))
            ?? fallbackFileName
        return (data, name)
    }

    /// 下载响应是否为 JSON 形态：Content-Type 声明 json，或 body 以 { 开头
    /// （Content-Type 不可靠的面板兜底；zip 魔数为 PK，前缀嗅探不误伤）。
    /// internal 供单测（SSLDownloadTests）
    static func isJSONDownloadBody(contentType: String, data: Data) -> Bool {
        if contentType.lowercased().contains("application/json") { return true }
        return data.first == UInt8(ascii: "{")
    }

    /// 下载路径解析：以单个 "/" 开头的站内相对路径拼面板 baseURL；
    /// 绝对地址仅在 http/https 且与面板同源（host + 端口，缺省按 scheme 补
    /// 80/443）时原样放行；其余（含协议相对 //host、其他 scheme、跨源）
    /// 一律拒绝返回 nil。internal 供单测（SSLDownloadTests）
    static func resolveInPanelURL(_ downloadPath: String, baseURL: String) -> URL? {
        let trimmed = downloadPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") && !trimmed.hasPrefix("//") {
            return URL(string: baseURL + trimmed)
        }
        if let abs = URL(string: trimmed),
           let scheme = abs.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           let host = abs.host, !host.isEmpty,
           isSameOrigin(abs, as: baseURL) {
            return abs
        }
        return nil
    }

    /// URL 与面板地址是否同源：仅比 host（大小写不敏感）与端口
    static func isSameOrigin(_ url: URL, as baseURL: String) -> Bool {
        guard let base = URL(string: baseURL),
              let baseHost = base.host, !baseHost.isEmpty,
              let host = url.host else { return false }
        func resolvedPort(of u: URL) -> Int {
            if let p = u.port { return p }
            return u.scheme?.lowercased() == "https" ? 443 : 80
        }
        return host.lowercased() == baseHost.lowercased() && resolvedPort(of: url) == resolvedPort(of: base)
    }

    /// 旧版下载接口 JSON 里提取站内路径：兼容业务包 {data:{url}} 与 {data:"路径"}，
    /// 再兜底裸 {url} / 裸字符串（业务包形态优先，保证 code!=200 的错误能抛出）。
    /// internal 供单测（SSLDownloadTests）
    static func inPanelDownloadPath(from data: Data) throws -> String {
        if let wrapped = try? JSONDecoder().decode(APIResponse<WebsiteSSLDownloadResp>.self, from: data) {
            guard wrapped.isSuccess else {
                throw APIError.businessError(wrapped.code, wrapped.message ?? "")
            }
            if let url = wrapped.data?.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return url
            }
        }
        if let wrapped = try? JSONDecoder().decode(APIResponse<String>.self, from: data) {
            guard wrapped.isSuccess else {
                throw APIError.businessError(wrapped.code, wrapped.message ?? "")
            }
            if let url = wrapped.data?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return url
            }
        }
        if let bare = try? JSONDecoder().decode(WebsiteSSLDownloadResp.self, from: data),
           let url = bare.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            return url
        }
        throw APIError.businessError(400, L10n.t("下载地址无效"))
    }

    /// Content-Disposition 里的文件名：兼容 filename*=utf-8''<percent 编码>
    /// （RFC 5987，dev-v2 服务端格式）与 filename="..."（旧格式）。
    /// internal 供单测（SSLDownloadTests）
    static func fileName(fromContentDisposition header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        if let range = header.range(of: "filename*=", options: .caseInsensitive) {
            let raw = header[range.upperBound...]
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            // 形如 utf-8''example.com.zip：跳过 charset 与语言两段（以 ' 分隔）
            let segments = raw.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
            let encoded = segments.count >= 3 ? String(segments[2]) : raw
            let decoded = encoded.removingPercentEncoding ?? encoded
            return decoded.isEmpty ? nil : decoded
        }
        if let range = header.range(of: "filename=", options: .caseInsensitive) {
            var raw = header[range.upperBound...]
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 {
                raw = String(raw.dropFirst().dropLast())
            }
            return raw.isEmpty ? nil : raw
        }
        return nil
    }

    // MARK: - SSE 流式请求（日志查看）

    /// 发起 SSE 流式请求，逐行产出日志内容（已剥离 `data: ` 前缀）
    /// - Parameters:
    ///   - path: 接口路径
    ///   - queryItems: 查询参数
    /// - Returns: 异步日志行序列（遇到 `data: ` 开头则剥离前缀；空行跳过）
    func streamSSELines(
        path: String,
        queryItems: [URLQueryItem]
    ) -> AsyncThrowingStream<String, Error> {
        do {
            try SecurityGate.check(server)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        var components = URLComponents(string: server.normalizedBaseURL + path)
        components?.queryItems = queryItems
        guard let url = components?.url else {
            return AsyncThrowingStream { _ in }
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "GET"
        for (k, v) in generateHeaders() {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        return AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    let (bytes, response): (URLSession.AsyncBytes, URLResponse)
                    do {
                        (bytes, response) = try await streamSession.bytes(for: request)
                    } catch {
                        continuation.finish(throwing: APIError.networkError(error))
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        continuation.finish(throwing: APIError.invalidResponse)
                        return
                    }
                    if !(200...299).contains(http.statusCode) {
                        continuation.finish(throwing: APIError.httpError(http.statusCode, L10n.t("日志流请求失败")))
                        return
                    }
                    // 逐行读取 SSE 数据
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.isEmpty { continue }
                        if line.hasPrefix("data:") {
                            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                            if payload == "[DONE]" { break }
                            if !payload.isEmpty {
                                continuation.yield(payload)
                            }
                        } else if line.hasPrefix("{") {
                            // JSON API 响应信封（如 {"code":200,...}），跳过
                            continue
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}

// MARK: - 辅助类型

nonisolated struct EmptyResponse: Codable {}

/// code=200 且 data=null 时可回退为空值的集合类型
nonisolated protocol EmptyInitializable {
    static func emptyInstance() -> Self
}

extension Array: EmptyInitializable {
    static func emptyInstance() -> Self { [] }
}

extension Set: EmptyInitializable {
    static func emptyInstance() -> Self { [] }
}

extension Dictionary: EmptyInitializable {
    static func emptyInstance() -> Self { [:] }
}

nonisolated struct AnyEncodable: Encodable {
    private let encodeFunc: (Encoder) throws -> Void
    init(_ wrapped: any Encodable) {
        self.encodeFunc = wrapped.encode
    }
    func encode(to encoder: Encoder) throws {
        try encodeFunc(encoder)
    }
}

/// 禁用自动重定向的任务级代理：对任何 3xx 回 nil，响应原样交付调用方，跳转由
/// APIClient.fetchImage 自行处理（面板 v2.5.1 起图标接口 302 到外链，不能让系统把
/// 带签名头的请求原样转发过去）。无可变状态，单例共享
nonisolated final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirectDelegate()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - MD5（备用，iOS 用 CryptoKit.Insecure.MD5）
