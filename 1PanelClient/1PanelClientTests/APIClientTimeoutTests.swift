//
//  APIClientTimeoutTests.swift
//  1PanelClientTests
//
//  APIClient 同步长请求的超时分流：URLSession 的资源超时（整次请求上限）是会话级配置，
//  请求级 timeoutInterval 只能放宽「空闲」超时——显式传 timeout 的 send 须走资源超时
//  放开的 longSession，否则大于 30s 的超时都会被默认会话在 30s 处截断
//

import Testing
import Foundation
@testable import _PanelClient

// 共用 mock 的静态 handler 槽位，套件内串行执行
@Suite("APIClient 长请求超时", .serialized)
struct APIClientTimeoutTests {

    /// 应答前阻塞 1s：模拟服务端同步执行很久（模块安装 / ACME 签发等）才返回的接口
    ///（字面量直接写进 handler——测试 target 默认 MainActor 隔离，全局常量进不了 Sendable 闭包）
    private func installSlowHandler() {
        SlowAPIMockURLProtocol.setHandler { request in
            Thread.sleep(forTimeInterval: 1.0)
            let body = Data(#"{"code":200,"message":"success","data":null}"#.utf8)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "application/json"])!, body)
        }
    }

    private func makeClient(resourceTimeout: TimeInterval) -> APIClient {
        APIClient(
            server: ServerConfig(name: "t", baseURL: "https://panel.example.com:17431", apiKey: "secret-key"),
            protocolClasses: [SlowAPIMockURLProtocol.self],
            resourceTimeout: resourceTimeout)
    }

    @Test("显式 timeout 的请求不被默认会话的资源超时截断")
    func explicitTimeoutEscapesResourceTimeout() async throws {
        installSlowHandler()
        defer { SlowAPIMockURLProtocol.setHandler(nil) }
        // 默认会话的资源超时压到 0.3s：长请求若仍走默认会话，1s 的慢接口会在 0.3s 处超时
        let client = makeClient(resourceTimeout: 0.3)
        let started = Date()
        let _: EmptyResponse = try await client.send(path: "/api/v2/slow", timeout: 10, as: EmptyResponse.self)
        #expect(Date().timeIntervalSince(started) >= 0.9)
    }

    @Test("对照：不带 timeout 的请求仍受默认会话资源超时约束")
    func defaultSessionKeepsResourceTimeout() async throws {
        installSlowHandler()
        defer { SlowAPIMockURLProtocol.setHandler(nil) }
        let client = makeClient(resourceTimeout: 0.3)
        await #expect(throws: APIError.self) {
            let _: EmptyResponse = try await client.send(path: "/api/v2/slow", as: EmptyResponse.self)
        }
    }

    @MainActor
    @Test("长请求会话：资源超时不限，缓存 / Cookie / 协议注入与默认会话一致")
    func longSessionConfigurationParity() {
        let client = makeClient(resourceTimeout: 30)
        let base = client.defaultSessionConfiguration
        let long = client.longSessionConfiguration
        #expect(base.timeoutIntervalForResource == 30)
        #expect(long.timeoutIntervalForResource == .infinity)
        #expect(long.timeoutIntervalForRequest == base.timeoutIntervalForRequest)
        #expect(long.requestCachePolicy == base.requestCachePolicy)
        #expect(long.urlCache == nil && base.urlCache == nil)
        #expect(long.httpCookieStorage == nil && base.httpCookieStorage == nil)
        #expect(long.httpCookieAcceptPolicy == base.httpCookieAcceptPolicy)
        #expect(long.httpShouldSetCookies == base.httpShouldSetCookies)
        // [AnyClass] 不可整体比较：逐个会话确认 mock 协议已注入
        #expect(long.protocolClasses?.first == SlowAPIMockURLProtocol.self)
        #expect(base.protocolClasses?.first == SlowAPIMockURLProtocol.self)
    }
}

/// 慢接口 mock：独立 handler 槽位（不与其他套件的 mock 共用静态槽，套件并行时互不干扰）
nonisolated final class SlowAPIMockURLProtocol: URLProtocol {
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
