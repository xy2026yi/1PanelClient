//
//  CronjobTransferModelsTests.swift
//  1PanelClientTests
//
//  计划任务导入导出模型测试（样本取自 logs/可选增加-2.md 抓包 2026-09-16）：
//  导出数组解码 / 形状未定字段（apps/dbName/sourceAccounts）透传 / 编码回传
//

import Testing
import Foundation
@testable import _PanelClient

@Suite("计划任务导入导出模型")
struct CronjobTransferModelsTests {

    /// 抓包样本（null 字段原样）
    private static let capturedJSON = """
    [{"name":"echo","type":"shell","groupID":7,"specCustom":false,"spec":"30 1 3 * *",
      "executor":"","scriptMode":"input","script":"#!/bin/bash\\necho .","command":"",
      "containerName":"","user":"","url":"","scriptName":"","apps":null,"websites":null,
      "dbType":"mysql","dbName":null,"exclusionRules":"","isDir":true,"sourceDir":"",
      "retainCopies":7,"retryTimes":3,"timeout":3600,"ignoreErr":false,
      "snapshotRule":{"withImage":false,"ignoreApps":null},"secret":"","args":"",
      "sourceAccounts":null,"downloadAccount":"","alertCount":0,"alertTitle":"","alertMethod":""}]
    """

    @Test("导出数组解码（抓包样本，null 字段全兼容）")
    func decodeCapturedExport() throws {
        let items = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(Self.capturedJSON.utf8))
        #expect(items.count == 1)
        let item = items[0]
        #expect(item.name == "echo")
        #expect(item.type == "shell")
        #expect(item.spec == "30 1 3 * *")
        #expect(item.retainCopies == 7)
        #expect(item.groupID == 7)
        #expect(item.snapshotRule?.withImage == false)
        #expect(item.apps == nil && item.dbName == nil && item.sourceAccounts == nil)
    }

    @Test("快照任务提交：snapshotRule 与顶层 withImage/ignoreAppIDs 双写（抓包形状）")
    func encodeSnapshotDoubleWrite() throws {
        var req = CronjobCreateRequest()
        req.type = "snapshot"
        req.withImage = true
        req.ignoreAppIDs = [1, 2]
        req.snapshotRule = CronjobSnapshotRule(withImage: true, ignoreAppIDs: [1, 2])
        req.ignoreFiles = ["*.log", "*.log*"]
        req.exclusionRules = "*.log,*.log*"

        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any]
        #expect(obj?["withImage"] as? Bool == true)
        #expect(obj?["ignoreAppIDs"] as? [Int] == [1, 2])
        let rule = obj?["snapshotRule"] as? [String: Any]
        #expect(rule?["withImage"] as? Bool == true)
        #expect(rule?["ignoreAppIDs"] as? [Int] == [1, 2])
        #expect(obj?["ignoreFiles"] as? [String] == ["*.log", "*.log*"])
        #expect(obj?["exclusionRules"] as? String == "*.log,*.log*")
    }

    @Test("load/info 快照字段解码：snapshotRule 优先，顶层双写兜底")
    func decodeSnapshotInfo() throws {
        let json = """
        {"id":1,"name":"123124","type":"snapshot","spec":"30 1 * * 1",
         "exclusionRules":"*.log,*.log*","snapshotRule":{"withImage":true,"ignoreAppIDs":[1,2]},
         "ignoreAppIDs":[1,2],"withImage":true}
        """
        let info = try JSONDecoder().decode(CronjobInfo.self, from: Data(json.utf8))
        #expect(info.snapshotRule?.withImage == true)
        #expect(info.snapshotRule?.ignoreAppIDs == [1, 2])
        #expect(info.withImage == true)
        #expect(info.ignoreAppIDs == [1, 2])
        #expect((info.exclusionRules ?? "").split(separator: ",").count == 2)
    }

    @Test("各类型默认执行周期（对齐网页端；cronSpec 小时/分钟补零为既有格式）")
    func defaultSchedules() {
        // Shell：每月 3 日 01:30
        let shell = CreateCronjobView.defaultSchedule(for: .shell)
        #expect(shell.cronSpec == "30 01 3 * *")
        // 备份网站/备份日志/访问 URL/缓存清理/系统快照：每周一 01:30
        for t in [CronjobType.website, .log, .curl, .clean, .snapshot] {
            #expect(CreateCronjobView.defaultSchedule(for: t).cronSpec == "30 01 * * 1")
        }
        // 备份目录/切割日志/同步时间/同步 IP 组/清理日志：每天 01:30
        for t in [CronjobType.directory, .cutWebsiteLog, .ntp, .syncIpGroup, .cleanLog] {
            #expect(CreateCronjobView.defaultSchedule(for: t).cronSpec == "30 01 * * *")
        }
        // 备份应用/备份数据库：每天 02:30
        for t in [CronjobType.app, .database] {
            #expect(CreateCronjobView.defaultSchedule(for: t).cronSpec == "30 02 * * *")
        }
    }

    @Test("形状透传：字符串/数组/整数形状均不阻断解码，编码按原形状回传")
    func passthroughShapes() throws {
        let json = """
        [{"name":"t","type":"database","groupID":0,"specCustom":false,"spec":"0 2 * * *",
          "executor":"","scriptMode":"input","script":"","command":"","containerName":"",
          "user":"","url":"","scriptName":"","apps":"all","websites":["a.com"],
          "dbType":"mysql","dbName":["db1","db2"],"exclusionRules":"","isDir":false,
          "sourceDir":"","retainCopies":3,"retryTimes":0,"timeout":0,"ignoreErr":false,
          "snapshotRule":{"withImage":true,"ignoreApps":["x"]},"secret":"","args":"",
          "sourceAccounts":5,"downloadAccount":"","alertCount":0,"alertTitle":"","alertMethod":""}]
        """
        let items = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(json.utf8))
        #expect(items[0].apps?.stringValue == "all")
        #expect(items[0].websites?.arrayValue == ["a.com"])
        #expect(items[0].dbName?.arrayValue == ["db1", "db2"])
        #expect(items[0].sourceAccounts?.intValue == 5)

        // 编码保持原形状：字符串仍是字符串、数组仍是数组
        let data = try JSONEncoder().encode(items)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"apps\":\"all\""))
        #expect(text.contains("\"dbName\":[\"db1\",\"db2\"]"))
        #expect(text.contains("\"sourceAccounts\":5"))
    }

    @Test("解码 → 编码 → 解码 round-trip 稳定")
    func roundTrip() throws {
        let items = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(Self.capturedJSON.utf8))
        let data = try JSONEncoder().encode(items)
        let again = try JSONDecoder().decode([CronjobTransferItem].self, from: data)
        #expect(again == items)
    }

    @Test("通知条件透传（v2.4.0 alertTriggerMode）：旧导出无键解码 nil 且编码省略，新导出原样回传")
    func alertTriggerModePassthrough() throws {
        // 旧面板导出（v2.3.x，无 alertTriggerMode 键）不阻断解码
        let legacy = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(Self.capturedJSON.utf8))
        #expect(legacy[0].alertTriggerMode == nil)
        let legacyEncoded = String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self)
        #expect(!legacyEncoded.contains("alertTriggerMode"))

        // 新面板导出（v2.4.0，dto/cronjob.go 17 行变更新增）：导入整对象回传保留原值
        let modernJSON = Self.capturedJSON.replacingOccurrences(
            of: "\"alertCount\":0,\"alertTitle\":\"\",\"alertMethod\":\"\"}]",
            with: "\"alertCount\":3,\"alertTitle\":\"\",\"alertMethod\":\"5\",\"alertTriggerMode\":\"both\"}]")
        let modern = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(modernJSON.utf8))
        #expect(modern[0].alertTriggerMode == "both")
        let roundTrip = try JSONDecoder().decode([CronjobTransferItem].self,
                                                 from: try JSONEncoder().encode(modern))
        #expect(roundTrip[0].alertTriggerMode == "both")
    }

    @Test("访问 URL 项（面板 v2.5.1 urlItems 改对象数组）：新形状解码编码、旧字符串形状兼容、未知形状不阻断")
    func curlURLItemsShapes() throws {
        // v2.5.1 load/info：对象数组，逐地址 User-Agent（header 留空 = 不带）
        let info = try JSONDecoder().decode(CronjobInfo.self, from: Data("""
            {"id":1,"name":"curl","type":"curl","url":"https://a.com,https://b.com",
             "urlItems":[{"url":"https://a.com","header":"curl/8"},{"url":"https://b.com","header":""}]}
            """.utf8))
        #expect(info.urlItems?.count == 2)
        #expect(info.urlItems?[0].url == "https://a.com")
        #expect(info.urlItems?[0].header == "curl/8")
        #expect(info.urlItems?[1].header == "")

        // v2.4.x 字符串数组（旧面板 / 旧前端提交形态）：按无请求头兼容
        let legacy = try JSONDecoder().decode(
            CronjobInfo.self,
            from: Data(#"{"id":2,"name":"old","type":"curl","url":"https://a.com","urlItems":["https://a.com"]}"#.utf8))
        #expect(legacy.urlItems?.map(\.url) == ["https://a.com"])
        #expect(legacy.urlItems?[0].header == "")

        // 未知形状不得让整条详情解码失败（编辑页预填依赖详情）
        let odd = try JSONDecoder().decode(
            CronjobInfo.self, from: Data(#"{"id":3,"name":"odd","type":"curl","urlItems":[1,2]}"#.utf8))
        #expect(odd.urlItems == nil)

        // 提交双写（网页端 v2.5.1 同款）：url 逗号串 + urlItems 对象数组
        var req = CronjobCreateRequest()
        req.type = "curl"
        let items = [CronjobURLItem(url: "https://a.com", header: "curl/8"),
                     CronjobURLItem(url: "https://b.com", header: "")]
        req.url = items.map(\.url).joined(separator: ",")
        req.urlItems = items
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any]
        #expect(obj?["url"] as? String == "https://a.com,https://b.com")
        #expect(obj?["urlItems"] as? [[String: String]]
            == [["url": "https://a.com", "header": "curl/8"], ["url": "https://b.com", "header": ""]])
        // 行身份不进编码
        #expect(items[0] != items[1])
        #expect(CronjobURLItem(url: "https://a.com", header: "") == CronjobURLItem(url: "https://a.com", header: ""))
    }

    @Test("导出导入无损：v2.5.1 导出携带 urlItems 对象数组，导入整对象回传保留逐地址请求头")
    func transferURLItemsRoundTrip() throws {
        let exported = Self.capturedJSON
            .replacingOccurrences(of: "\"type\":\"shell\"", with: "\"type\":\"curl\"")
            .replacingOccurrences(
                of: "\"user\":\"\",\"url\":\"\",",
                with: "\"user\":\"\",\"url\":\"https://a.com\",\"urlItems\":[{\"url\":\"https://a.com\",\"header\":\"ua/1\"}],")
        let items = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(exported.utf8))
        #expect(items[0].urlItems == [CronjobURLItem(url: "https://a.com", header: "ua/1")])
        // 回传仍为对象数组（JSONEncoder 会把 / 转义成 \/，故按结构比较而非字符串包含）
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(items)) as? [[String: Any]]
        #expect(encoded?.first?["urlItems"] as? [[String: String]]
            == [["url": "https://a.com", "header": "ua/1"]])

        // 旧面板导出无该键：解码 nil、编码省略（服务端回落 url 逗号串）
        let legacy = try JSONDecoder().decode([CronjobTransferItem].self, from: Data(Self.capturedJSON.utf8))
        #expect(legacy[0].urlItems == nil)
        #expect(!String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self).contains("urlItems"))
    }
}
// 旧「iptables 链规则模型」套件已随 v2.3.0 防火墙重构移除
// （上游删除 filter/rule 系列端点与链规则模型，见 doc/references/v2.3.0-upstream-diff.md §2.1）
