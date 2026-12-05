//
//  AppIconRedirectTests.swift
//  1PanelClientTests
//
//  应用图标外链跳转（面板 v2.5.1 起 /apps/icon 对远程图标 c.Redirect 到图标外链）的取图策略：
//  跳转目标校验（scheme / userinfo / 同源放行 / 内网拒绝）+ 外链请求不携带面板凭据
//

import Testing
import Foundation
@testable import _PanelClient

// 联调用例共享 mock 的静态 handler 槽位，套件内串行执行
@Suite("应用图标外链跳转", .serialized)
struct AppIconRedirectTests {

    private static let panelIconURL = URL(string: "https://panel.example.com:17431/api/v2/apps/icon/mysql")!

    private func redirect(_ location: String?, status: Int = 302) -> HTTPURLResponse {
        HTTPURLResponse(
            url: Self.panelIconURL,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: location.map { ["Location": $0] })!
    }

    private func target(_ location: String?, panel: URL = panelIconURL) throws -> URL {
        try APIClient.imageRedirectTarget(redirect(location), panelURL: panel)
    }

    @Test("放行：公网域名 / 公网 IPv4 / 相对路径（按面板地址解析）", arguments: [
        ("https://resource.example.com/apps/mysql.png", "https://resource.example.com/apps/mysql.png"),
        ("http://1.1.1.1/icons/a.png", "http://1.1.1.1/icons/a.png"),
        ("/icons/mysql.png", "https://panel.example.com:17431/icons/mysql.png"),
        ("//cdn.example.com/x.png", "https://cdn.example.com/x.png"),
    ])
    func allowedTargets(location: String, expected: String) throws {
        #expect(try target(location) == URL(string: expected))
    }

    @Test("拒绝：非 http(s) / 带 userinfo / 无主机 / 缺 Location", arguments: [
        "ftp://example.com/a.png", "file:///etc/passwd", "javascript:alert(1)", "data:image/png;base64,AAAA",
        "https://user:pw@example.com/a.png", "https://", "about:blank",
    ])
    func rejectedSchemes(location: String) {
        #expect(throws: APIError.self) { try target(location) }
        #expect(throws: APIError.self) { try target(nil) }
    }

    @Test("拒绝：跨源的环回 / 私有 / 链路本地 / 保留地址与本地主机名", arguments: [
        "http://127.0.0.1:8080/admin", "http://localhost/a.png", "http://127.1/a.png",
        "http://10.0.0.5/a.png", "http://172.16.3.9/a.png", "http://172.31.255.1/a.png",
        "http://192.168.50.20:17331/a.png", "http://169.254.169.254/latest/meta-data",
        "http://100.64.0.1/a.png", "http://0.0.0.0/a.png", "http://[::1]/a.png",
        "http://[fc00::1]/a.png", "http://[fe80::1]/a.png", "http://[::ffff:192.168.1.1]/a.png",
        "http://nas/icons/a.png", "http://printer.local/a.png", "http://240.1.2.3/a.png",
        "http://999.1.1.1/a.png",
    ])
    func rejectedPrivateTargets(location: String) {
        #expect(throws: APIError.self) { try target(location) }
    }

    @Test("主机分类：公网放行，内网 / 本地域名 / 异常字面量拒绝")
    func hostClassification() {
        for host in ["resource.example.com", "1.1.1.1", "8.8.8.8", "172.32.0.1", "100.63.0.1",
                     "198.20.0.1", "[2606:4700::1111]", "[::ffff:8.8.8.8]",
                     // 含字母的域名形态按字面判为公网（不做解析），交由 DNS 决定
                     "1.2.3.x"] {
            #expect(!APIClient.isNonPublicHost(host), "\(host) 应判为公网")
        }
        for host in ["localhost", "nas", "printer.local", "a.localhost", "svc.internal",
                     "192.168.1.1", "10.1.2.3", "172.20.0.1", "127.0.0.1", "0.1.2.3",
                     "169.254.1.1", "100.100.0.1", "224.0.0.1", "255.255.255.255",
                     "[::1]", "[::]", "[fd00::1]", "[fe80::a]", "[ff02::1]", "[::ffff:10.0.0.1]",
                     "fe80::1", "1.2.3", "1.2.3.4.5"] {
            #expect(APIClient.isNonPublicHost(host), "\(host) 应判为非公网")
        }
    }

    @Test("同源放行：面板本身在私网 / http 时，跳到同主机同端口的图标照常取图；换端口或换协议仍按跨源判定")
    func sameOrigin() throws {
        let lanPanel = URL(string: "http://192.168.50.20:17331/api/v2/apps/icon/mysql")!
        // 同主机同端口：相对路径与绝对路径均放行
        #expect(try target("/icons/mysql.png", panel: lanPanel)
            == URL(string: "http://192.168.50.20:17331/icons/mysql.png"))
        #expect(try target("http://192.168.50.20:17331/icons/mysql.png", panel: lanPanel)
            == URL(string: "http://192.168.50.20:17331/icons/mysql.png"))
        // 换端口 / 换协议 = 另一台（或另一个）内网服务，拒绝
        #expect(throws: APIError.self) { try target("http://192.168.50.20:8080/a.png", panel: lanPanel) }
        #expect(throws: APIError.self) { try target("https://192.168.50.20:17331/a.png", panel: lanPanel) }
    }

    // MARK: 联调：外链请求不携带面板凭据

    /// APIClient 的 session 带自定义 configuration，全局 URLProtocol.registerClass 不生效，
    /// mock 经 init(server:protocolClasses:) 注入
    private func makeClient() -> APIClient {
        APIClient(
            server: ServerConfig(name: "t", baseURL: "https://panel.example.com:17431", apiKey: "secret-key"),
            protocolClasses: [IconRedirectMockURLProtocol.self])
    }

    @Test("302 后改以无凭据请求取图：首跳带签名头，外链请求不带任何面板头")
    func redirectDropsCredentials() async throws {
        let log = IconRequestLog()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        IconRedirectMockURLProtocol.setHandler { request in
            let url = request.url!
            log.record(url: url, headers: request.allHTTPHeaderFields ?? [:])
            if url.host == "panel.example.com" {
                return (HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                        headerFields: ["Location": "https://icons.example.com/mysql.png",
                                                       "Content-Type": "text/html"])!, Data())
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "image/png"])!, png)
        }
        defer { IconRedirectMockURLProtocol.setHandler(nil) }

        let data = try await makeClient().fetchImage(
            path: "/api/v2/apps/icon/mysql",
            queryItems: [URLQueryItem(name: "operateNode", value: "local")])
        #expect(data == png)

        let entries = log.snapshot()
        #expect(entries.count == 2)
        // 首跳（面板）：带 Token 签名与时间戳
        let first = try #require(entries.first)
        #expect(first.host == "panel.example.com")
        #expect(first.token?.isEmpty == false)
        #expect(first.timestamp?.isEmpty == false)
        // 外链：签名头 / 时间戳 / 入口码 / 操作节点一概不带
        let second = try #require(entries.last)
        #expect(second.host == "icons.example.com")
        #expect(second.token == nil)
        #expect(second.timestamp == nil)
        #expect(second.entranceCode == nil)
        #expect(second.currentNode == nil)
    }

    @Test("外链目标不被放行时按图标请求失败处理，不发出外链请求")
    func blockedRedirectSendsNothing() async throws {
        let log = IconRequestLog()
        IconRedirectMockURLProtocol.setHandler { request in
            let url = request.url!
            log.record(url: url, headers: request.allHTTPHeaderFields ?? [:])
            return (HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                    headerFields: ["Location": "http://192.168.50.20:8080/reboot",
                                                   "Content-Type": "text/html"])!, Data())
        }
        defer { IconRedirectMockURLProtocol.setHandler(nil) }

        await #expect(throws: APIError.self) {
            try await makeClient().fetchImage(path: "/api/v2/apps/icon/mysql")
        }
        #expect(log.snapshot().count == 1)
    }

    @Test("多跳外链：每跳都重新校验目标，第二跳指向内网即止步")
    func redirectChainRevalidates() async throws {
        let log = IconRequestLog()
        IconRedirectMockURLProtocol.setHandler { request in
            let url = request.url!
            log.record(url: url, headers: request.allHTTPHeaderFields ?? [:])
            if url.host == "cdn.example.com" {
                return (HTTPURLResponse(url: url, statusCode: 301, httpVersion: "HTTP/1.1",
                                        headerFields: ["Location": "http://10.0.0.5/x.png"])!, Data())
            }
            return (HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                    headerFields: ["Location": "https://cdn.example.com/mysql.png"])!, Data())
        }
        defer { IconRedirectMockURLProtocol.setHandler(nil) }

        await #expect(throws: APIError.self) {
            try await makeClient().fetchImage(path: "/api/v2/apps/icon/mysql")
        }
        #expect(log.snapshot().map(\.host) == ["panel.example.com", "cdn.example.com"])
    }
}

/// 图标取图 mock：独立 handler 槽位（不与 SessionAuthTests 的 mock 共用静态槽，套件并行时互不干扰）
nonisolated final class IconRedirectMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?

    nonisolated static func setHandler(
        _ handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?
    ) {
        lock.lock()
        defer { lock.unlock() }
        Self.handler = handler
    }

    nonisolated private static func currentHandler() -> (@Sendable (URLRequest) -> (HTTPURLResponse, Data))? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// 联调记录：各请求的主机与凭据相关请求头（是否出现），锁保护供并发协议回调写入
nonisolated final class IconRequestLog: @unchecked Sendable {
    struct Entry {
        let host: String
        let token: String?
        let timestamp: String?
        let entranceCode: String?
        let currentNode: String?
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func record(url: URL, headers: [String: String]) {
        let entry = Entry(
            host: url.host ?? "",
            token: headers["1Panel-Token"],
            timestamp: headers["1Panel-Timestamp"],
            entranceCode: headers["EntranceCode"],
            currentNode: headers["CurrentNode"])
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}
