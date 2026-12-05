//
//  OpenRestyManageModelsTests.swift
//  1PanelClientTests
//
//  OpenResty 管理增强模型解码测试（样本取自 doc/OpenResty增加功能.md 抓包）
//

import Testing
import Foundation
@testable import _PanelClient

@Suite("OpenResty 管理模型")
struct OpenRestyManageModelsTests {

    @Test("模块列表响应解码（含 artifacts=null / 空字符串字段）")
    func decodeModulesResponse() throws {
        let json = """
        {"code":200,"message":"","data":{
          "mirror":"http://archive.ubuntu.com/ubuntu/",
          "dynamicSupported":true,
          "modules":[
            {"name":"ngx_brotli","custom":false,"script":"","packages":"libbrotli-dev",
             "params":"--add-module=/usr/local/openresty/modules/ngx_brotli","enable":false,
             "buildMode":"dynamic","provider":"local","loadOrder":10,"buildStatus":"pending",
             "loadStatus":"disabled","artifacts":null,"lastError":""},
            {"name":"web_dav","custom":false,
             "script":"unzip -o /tmp/nginx-dav-ext-module.zip -d /tmp","packages":"",
             "params":"--with-http_dav_module --add-module=/tmp/nginx-dav-ext-module","enable":true,
             "buildMode":"dynamic","provider":"local","loadOrder":30,"buildStatus":"ready",
             "loadStatus":"enabled","artifacts":null,"lastError":""}
          ]}}
        """
        let wrapped = try JSONDecoder().decode(APIResponse<OpenRestyModulesResponse>.self, from: Data(json.utf8))
        let resp = try #require(wrapped.data)

        #expect(resp.mirror == "http://archive.ubuntu.com/ubuntu/")
        #expect(resp.dynamicSupported == true)
        #expect(resp.modules?.count == 2)

        let brotli = try #require(resp.modules?.first { $0.name == "ngx_brotli" })
        #expect(brotli.isDynamic)
        #expect(brotli.enable == false)
        #expect(brotli.buildStatus == "pending")
        #expect(brotli.artifacts == nil)
        #expect(brotli.packages == "libbrotli-dev")

        let dav = try #require(resp.modules?.first { $0.name == "web_dav" })
        #expect(dav.enable == true)
        #expect(dav.buildStatus == "ready")
        #expect(dav.script?.isEmpty == false)
    }

    @Test("构建后 artifacts 为对象数组时仍可解码（服务端 []NginxModuleArtifact）")
    func decodeModulesWithArtifactsArray() throws {
        let json = """
        {"code":200,"message":"","data":{"mirror":"","dynamicSupported":true,"modules":[
          {"name":"ngx_brotli","enable":true,"buildMode":"dynamic","buildStatus":"ready",
           "loadOrder":10,"provider":"local","params":"--add-module=x","packages":"libbrotli-dev",
           "script":"","custom":false,"loadStatus":"enabled","lastError":"",
           "artifacts":[{"name":"mod.so","path":"modules/ngx_brotli/rev1/mod.so","checksum":"abc123"}]}
        ]}}
        """
        let wrapped = try JSONDecoder().decode(APIResponse<OpenRestyModulesResponse>.self, from: Data(json.utf8))
        let data = try #require(wrapped.data)
        let module = try #require(data.modules?.first)
        #expect(module.artifacts?.count == 1)
        #expect(module.artifacts?.first?.path == "modules/ngx_brotli/rev1/mod.so")
        #expect(module.buildStatus == "ready")
    }

    @Test("单字段类型异常不拖垮整个列表（宽松解码）")
    func lenientModuleDecode() throws {
        let json = """
        {"code":200,"message":"","data":{"mirror":"","dynamicSupported":false,"modules":[
          {"name":"rtmp","loadOrder":"20","enable":false,"buildMode":"dynamic"}
        ]}}
        """
        let wrapped = try JSONDecoder().decode(APIResponse<OpenRestyModulesResponse>.self, from: Data(json.utf8))
        let data = try #require(wrapped.data)
        let module = try #require(data.modules?.first)
        // loadOrder 类型不符（字符串）→ 宽松降级为 nil，其余字段照常
        #expect(module.name == "rtmp")
        #expect(module.loadOrder == nil)
        #expect(module.isDynamic)
    }

    @Test("性能参数 scope 列表解码")
    func decodeScopeItems() throws {
        let json = """
        {"code":200,"message":"","data":[
          {"name":"server_names_hash_bucket_size","params":["512"]},
          {"name":"client_header_buffer_size","params":["32k"]},
          {"name":"client_max_body_size","params":["50m"]},
          {"name":"gzip","params":["on"]}
        ]}
        """
        let wrapped = try JSONDecoder().decode(APIResponse<[OpenRestyScopeItem]>.self, from: Data(json.utf8))
        let items = try #require(wrapped.data)
        #expect(items.count == 4)
        #expect(items[1].params?.first == "32k")
        #expect(items[3].name == "gzip")
    }

    // MARK: 性能参数表单（面板 v2.5.1 网页端 nginx/performance 表单同口径）

    private func scopeItems(_ json: String) throws -> [OpenRestyScopeItem] {
        try JSONDecoder().decode([OpenRestyScopeItem].self, from: Data(json.utf8))
    }

    /// 原 6 项均已设置的完整配置（不含三项反向代理超时）
    private var completeLegacyItems: String {
        #"""
        [
          {"name":"server_names_hash_bucket_size","params":["512"]},
          {"name":"client_header_buffer_size","params":["32k"]},
          {"name":"client_max_body_size","params":["50m"]},
          {"name":"keepalive_timeout","params":["65"]},
          {"name":"gzip_min_length","params":["1k"]},
          {"name":"gzip_comp_level","params":["2"]},
          {"name":"gzip","params":["on"]}
        ]
        """#
    }

    @Test("性能参数字段：三项反向代理超时自面板 v2.5.0 起展示，原 6 项恒展示")
    func perfFieldSupportByPanelVersion() {
        let legacyKeys = OpenRestyPerfField.all.filter { $0.isSupported(panelVersion: "v2.4.1") }.map(\.key)
        #expect(legacyKeys == ["server_names_hash_bucket_size", "client_header_buffer_size",
                               "client_max_body_size", "keepalive_timeout", "gzip_min_length", "gzip_comp_level"])
        for version in ["v2.5.0", "v2.5.1", "v2.6.0-rc1", "", nil] {
            let keys = OpenRestyPerfField.all.filter { $0.isSupported(panelVersion: version) }.map(\.key)
            // 版本取不到（空 / nil）按支持：客户端基线 v2.5.1
            #expect(keys.count == 9, "\(version ?? "nil") 应展示全部 9 项")
            #expect(Array(keys.suffix(3)) == ["proxy_connect_timeout", "proxy_send_timeout", "proxy_read_timeout"])
        }
        // v2.5.0 预发布版尚未进入 http-per 白名单
        #expect(OpenRestyPerfField.all.filter { $0.isSupported(panelVersion: "v2.5.0-rc1") }.count == 6)
    }

    @Test("载入：配置未写三项超时时预填 nginx 内置默认值 60s；页面不渲染的指令不入表单")
    func perfLoadFillsBuiltInDefaults() throws {
        let items = try scopeItems(#"""
        [
          {"name":"server_names_hash_bucket_size","params":["512"]},
          {"name":"client_header_buffer_size","params":["32k"]},
          {"name":"client_max_body_size","params":["50m"]},
          {"name":"keepalive_timeout","params":["65"]},
          {"name":"gzip_min_length","params":["1k"]},
          {"name":"gzip_comp_level","params":["2"]},
          {"name":"gzip","params":["on"]},
          {"name":"gzip_types","params":["text/plain application/json"]},
          {"name":"gzip_vary","params":["on"]}
        ]
        """#)
        let loaded = OpenRestyPerfForm.load(items, fields: OpenRestyPerfField.all)
        #expect(loaded.values["server_names_hash_bucket_size"] == "512")
        #expect(loaded.values["client_header_buffer_size"] == "32")
        #expect(loaded.baseline.suffixes["client_header_buffer_size"] == "k")
        #expect(loaded.values["gzip_types"] == nil)
        #expect(loaded.values["gzip_vary"] == nil)
        #expect(loaded.baseline.gzipOn)
        #expect(loaded.baseline.isEmpty == false)
        for key in ["proxy_connect_timeout", "proxy_send_timeout", "proxy_read_timeout"] {
            #expect(loaded.values[key] == "60")
            #expect(loaded.baseline.suffixes[key] == "s")
            #expect(loaded.baseline.timeValues[key] == "60s")
        }
        // 必填字段（原 6 项）不属于时间基线：保存时恒提交
        #expect(loaded.baseline.timeValues["keepalive_timeout"] == nil)
    }

    @Test("载入：已设置的超时按原样拆分（含复合后缀）；include 来源的指令记为只读")
    func perfLoadSourcedAndCompoundValues() throws {
        let items = try scopeItems(#"""
        [
          {"name":"client_max_body_size","params":["50m"]},
          {"name":"proxy_connect_timeout","params":["120s"]},
          {"name":"proxy_send_timeout","params":["1m30s"],"source":"/usr/local/openresty/nginx/conf/conf.d/proxy.conf"},
          {"name":"proxy_read_timeout","params":[]},
          {"name":"gzip","params":["off"]}
        ]
        """#)
        #expect(items[2].source == "/usr/local/openresty/nginx/conf/conf.d/proxy.conf")
        let loaded = OpenRestyPerfForm.load(items, fields: OpenRestyPerfField.all)
        #expect(loaded.values["proxy_connect_timeout"] == "120")
        #expect(loaded.baseline.suffixes["proxy_connect_timeout"] == "s")
        #expect(loaded.baseline.timeValues["proxy_connect_timeout"] == "120s")
        #expect(loaded.values["proxy_send_timeout"] == "1")
        #expect(loaded.baseline.suffixes["proxy_send_timeout"] == "m30s")
        #expect(loaded.baseline.timeValues["proxy_send_timeout"] == "1m30s")
        #expect(loaded.baseline.sourced["proxy_send_timeout"] == "/usr/local/openresty/nginx/conf/conf.d/proxy.conf")
        #expect(loaded.baseline.sourced["proxy_connect_timeout"] == nil)
        // 指令存在但无参数：与未写同样按内置默认值显示
        #expect(loaded.values["proxy_read_timeout"] == "60")
        #expect(loaded.baseline.timeValues["proxy_read_timeout"] == "60s")
        #expect(loaded.baseline.gzipOn == false)
    }

    @Test("提交：未改动的时间值不提交（保持默认时只有原 6 项 + gzip）；改动项带后缀提交")
    func perfParamsSkipUnchangedTimeouts() throws {
        let loaded = OpenRestyPerfForm.load(try scopeItems(completeLegacyItems), fields: OpenRestyPerfField.all)
        let untouched = try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: loaded.values, gzipOn: true)
        #expect(untouched.count == 7)
        #expect(untouched["gzip"] == "on")
        #expect(untouched["client_header_buffer_size"] == "32k")
        #expect(untouched["client_max_body_size"] == "50m")
        #expect(untouched["keepalive_timeout"] == "65")
        for key in ["proxy_connect_timeout", "proxy_send_timeout", "proxy_read_timeout"] {
            #expect(untouched[key] == nil)
        }

        var edited = loaded.values
        edited["proxy_read_timeout"] = "120"
        edited["gzip_comp_level"] = "6"
        let changed = try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: edited, gzipOn: false)
        #expect(changed["proxy_read_timeout"] == "120s")
        #expect(changed["proxy_connect_timeout"] == nil)   // 没动的仍不提交
        #expect(changed["gzip_comp_level"] == "6")
        #expect(changed["gzip"] == "off")

        // 保存后基线记为提交值：改回原值即判为有改动，重新提交
        var saved = loaded.baseline
        saved.timeValues["proxy_read_timeout"] = "120s"
        edited["proxy_read_timeout"] = "60"
        let restored = try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: saved, values: edited, gzipOn: false)
        #expect(restored["proxy_read_timeout"] == "60s")
    }

    @Test("提交校验：超时为 0 被拒；清空视为保持原值；必填项缺失报未填完；include 来源不提交")
    func perfParamsValidation() throws {
        let loaded = OpenRestyPerfForm.load(try scopeItems(completeLegacyItems), fields: OpenRestyPerfField.all)

        var zero = loaded.values
        zero["proxy_connect_timeout"] = "0"
        #expect(throws: OpenRestyPerfForm.ValidationError.invalidTimeout) {
            try OpenRestyPerfForm.params(fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: zero, gzipOn: true)
        }
        // nginx 时间不接受小数秒（网页端 parseNginxTime 同样拒收）
        var fraction = loaded.values
        fraction["proxy_read_timeout"] = "0.5"
        #expect(throws: OpenRestyPerfForm.ValidationError.invalidTimeout) {
            try OpenRestyPerfForm.params(fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: fraction, gzipOn: true)
        }
        // 配置里已有 120s 时改回默认 60s 不算「未改动」，照常提交
        var fromConfig = loaded.baseline
        fromConfig.timeValues["proxy_connect_timeout"] = "120s"
        var backToDefault = loaded.values
        backToDefault["proxy_connect_timeout"] = "60"
        #expect(try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: fromConfig, values: backToDefault, gzipOn: true)["proxy_connect_timeout"] == "60s")

        var cleared = loaded.values
        cleared["proxy_read_timeout"] = ""
        #expect(try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: cleared, gzipOn: true)["proxy_read_timeout"] == nil)

        var missing = loaded.values
        missing["client_max_body_size"] = ""
        #expect(throws: OpenRestyPerfForm.ValidationError.incomplete) {
            try OpenRestyPerfForm.params(fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: missing, gzipOn: true)
        }
        var nonNumeric = loaded.values
        nonNumeric["keepalive_timeout"] = "abc"
        #expect(throws: OpenRestyPerfForm.ValidationError.incomplete) {
            try OpenRestyPerfForm.params(fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: nonNumeric, gzipOn: true)
        }

        var sourced = loaded.baseline
        sourced.sourced["proxy_send_timeout"] = "/etc/nginx/conf.d/proxy.conf"
        var edited = loaded.values
        edited["proxy_send_timeout"] = "90"
        #expect(try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: sourced, values: edited, gzipOn: true)["proxy_send_timeout"] == nil)
    }

    @Test("gzip 由 include 文件设置：记为只读来源，保存时不提交（其余字段照常）")
    func perfGzipSourcedNotSubmitted() throws {
        // 完整配置（原 6 项齐备）+ gzip 改为由 include 文件设置
        let items = try scopeItems(completeLegacyItems.replacingOccurrences(
            of: #"{"name":"gzip","params":["on"]}"#,
            with: #"{"name":"gzip","params":["on"],"source":"/usr/local/openresty/nginx/conf/conf.d/gzip.conf"}"#))
        let loaded = OpenRestyPerfForm.load(items, fields: OpenRestyPerfField.all)
        #expect(loaded.baseline.gzipOn)
        #expect(loaded.baseline.sourced["gzip"] == "/usr/local/openresty/nginx/conf/conf.d/gzip.conf")
        // 开关被拨动也不提交：写进 nginx.conf 会与被包含文件的 gzip 指令重复；
        // 三项超时保持默认同样不提交 → 提交体只剩原 6 项
        let params = try OpenRestyPerfForm.params(
            fields: OpenRestyPerfField.all, baseline: loaded.baseline, values: loaded.values, gzipOn: false)
        #expect(params["gzip"] == nil)
        #expect(params.count == 6)
        #expect(params["client_max_body_size"] == "50m")
        #expect(params["gzip_comp_level"] == "2")

        // gzip 来自 nginx.conf 自身（source 为空）：照旧恒提交
        let own = try scopeItems(#"[{"name":"gzip","params":["off"],"source":""}]"#)
        let ownLoaded = OpenRestyPerfForm.load(own, fields: OpenRestyPerfField.all)
        #expect(ownLoaded.baseline.sourced.isEmpty)
        #expect(ownLoaded.baseline.gzipOn == false)
        #expect(try OpenRestyPerfForm.params(
            fields: [], baseline: ownLoaded.baseline, values: ownLoaded.values, gzipOn: true)["gzip"] == "on")
    }

    @Test("旧面板（v2.4.1）表单只有原 6 项：提交体不含反向代理超时键")
    func perfParamsOnLegacyPanel() throws {
        let legacyFields = OpenRestyPerfField.all.filter { $0.isSupported(panelVersion: "v2.4.1") }
        let loaded = OpenRestyPerfForm.load(try scopeItems(completeLegacyItems), fields: legacyFields)
        #expect(loaded.values.count == 6)
        #expect(loaded.baseline.timeValues.isEmpty)
        let req = OpenRestyParamsUpdateRequest(
            scope: "http-per", operate: "update",
            params: try OpenRestyPerfForm.params(fields: legacyFields, baseline: loaded.baseline, values: loaded.values, gzipOn: true))
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        let params = try #require(obj["params"] as? [String: String])
        #expect(params.count == 7)
        #expect(params["proxy_connect_timeout"] == nil)
        #expect(obj["scope"] as? String == "http-per")
        #expect(obj["operate"] as? String == "update")
    }

    @Test("HTTPS 其他设置解码与请求编码")
    func httpsConfigRoundTrip() throws {
        let json = #"{"code":200,"message":"","data":{"https":true,"sslRejectHandshake":true}}"#
        let wrapped = try JSONDecoder().decode(APIResponse<OpenRestyHTTPSConfig>.self, from: Data(json.utf8))
        let config = try #require(wrapped.data)
        #expect(config.https == true)
        #expect(config.sslRejectHandshake == true)

        // 保存请求：operate 由 HTTPS 开关决定，握手开关作为字段回传
        let disableReq = OpenRestyHTTPSUpdateRequest(operate: "disable", sslRejectHandshake: true)
        let data = try JSONEncoder().encode(disableReq)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["operate"] as? String == "disable")
        #expect(obj["sslRejectHandshake"] as? Bool == true)
    }

    @Test("模块开关请求编码（对齐服务端 NginxModuleUpdate 字段）")
    func encodeModuleUpdate() throws {
        let module = OpenRestyModule(
            name: "ngx_brotli", custom: false, script: "", packages: "libbrotli-dev",
            params: "--add-module=/usr/local/openresty/modules/ngx_brotli", enable: false,
            buildMode: "dynamic", provider: "local", loadOrder: 10, buildStatus: "pending",
            loadStatus: "disabled", artifacts: nil, lastError: ""
        )
        let req = OpenRestyModuleUpdateRequest(module: module, enable: true)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        #expect(obj["operate"] as? String == "update")
        #expect(obj["enable"] as? Bool == true)
        #expect(obj["name"] as? String == "ngx_brotli")
        #expect(obj["packages"] as? String == "libbrotli-dev")
        #expect(obj["loadOrder"] as? Int == 10)
        // 服务端不接收的字段（custom/artifacts 等）不出现在请求体
        #expect(obj["custom"] == nil)
        #expect(obj["artifacts"] == nil)
        #expect(obj["buildStatus"] == nil)
    }

    @Test("构建请求编码")
    func encodeBuildRequest() throws {
        let req = OpenRestyBuildRequest(
            taskID: "aeb601b6", mirror: "http://mirrors.aliyun.com/ubuntu/",
            modules: ["ngx_brotli", "rtmp"], force: true
        )
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        #expect(obj["force"] as? Bool == true)
        #expect((obj["modules"] as? [String])?.count == 2)
        #expect(obj["mirror"] as? String == "http://mirrors.aliyun.com/ubuntu/")
    }
}
