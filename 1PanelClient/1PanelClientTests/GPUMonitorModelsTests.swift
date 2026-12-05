//
//  GPUMonitorModelsTests.swift
//  1PanelClientTests
//
//  GPU 实时快照解码（面板 v2.5.1 环境检查 / 厂商汇总；index 数字、pid 字符串的真实形态）
//  + 环境状态判定（对齐网页端 getGPUEnvironmentState / hostEnvironmentStatus / environmentGuidance）
//

import Testing
import Foundation
@testable import _PanelClient

@Suite("GPU 监控模型")
struct GPUMonitorModelsTests {

    private func decode(_ json: String) throws -> GPULoadInfo {
        try JSONDecoder().decode(GPULoadInfo.self, from: Data(json.utf8))
    }

    /// 仅含环境块的快照（无设备）
    private func info(
        hardwareStatus: String? = "detected",
        checks: [[String: String]] = [],
        warnings: [String] = []
    ) throws -> GPULoadInfo {
        var object: [String: Any] = ["type": "nvidia"]
        if let hardwareStatus {
            object["environment"] = ["hardwareStatus": hardwareStatus, "checks": checks]
        }
        if !warnings.isEmpty {
            object["warnings"] = warnings
        }
        return try JSONDecoder().decode(GPULoadInfo.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func state(
        hardwareStatus: String? = "detected",
        checks: [[String: String]] = [],
        warnings: [String] = [],
        loadFailed: Bool = false
    ) throws -> GPUEnvironmentState {
        try info(hardwareStatus: hardwareStatus, checks: checks, warnings: warnings)
            .environmentState(loadFailed: loadFailed)
    }

    // MARK: 解码

    @Test("v2.5.1 快照：设备 / 进程 / 环境检查 / 厂商汇总全量解码")
    func decodeV251Snapshot() throws {
        let info = try decode(#"""
            {
              "collectedAt": "2026-12-05T10:00:00.123456+08:00",
              "warnings": ["nvidia-smi exited with status 9"],
              "type": "nvidia",
              "cudaVersion": "12.4",
              "driverVersion": "550.54.15",
              "gpu": [{
                "sharedMemory": false, "type": "nvidia", "index": 0,
                "productName": "NVIDIA GeForce RTX 4090", "busID": "00000000:01:00.0",
                "fanSpeed": "30 %", "temperature": "45", "performanceState": "P8",
                "powerDraw": "42.50 W", "maxPowerLimit": "450.00 W",
                "memUsed": "1024 MiB", "memTotal": "24564 MiB", "gpuUtil": "3 %",
                "computeMode": "Default", "migMode": "[N/A]",
                "processes": [{"pid": "1234", "type": "C", "processName": "python", "usedMemory": "512 MiB"}]
              }],
              "npu": [], "xpu": [],
              "environment": {
                "checkedAt": "2026-12-05T10:00:01+08:00",
                "hardwareStatus": "detected",
                "checks": [
                  {"vendor": "nvidia", "item": "driver", "status": "passed", "version": "550.54.15"},
                  {"vendor": "nvidia", "item": "toolkit", "status": "passed", "version": "1.17.5"},
                  {"vendor": "nvidia", "item": "docker", "status": "unconfigured",
                   "code": "dockerConfigMissing", "reason": "No runtimes.nvidia entry"}
                ]
              },
              "summaries": [
                {"vendor": "nvidia", "driverVersion": "550.54.15", "cudaVersion": "12.4", "cardCount": 1,
                 "memoryTotal": 25757220864, "sharedMemoryTotal": null, "memoryPartial": false},
                {"vendor": "intel", "driverVersion": "", "cudaVersion": "", "cardCount": null,
                 "memoryTotal": null, "sharedMemoryTotal": null, "memoryPartial": true}
              ]
            }
            """#)

        #expect(info.type == "nvidia")
        #expect(info.collectedAt == "2026-12-05T10:00:00.123456+08:00")
        #expect(info.warnings == ["nvidia-smi exited with status 9"])

        let device = try #require(info.gpu?.first)
        // Go 端 index 为数字、pid 为字符串：此前按 String / Int 严格解码会使整份快照失败
        #expect(device.index == "0")
        #expect(device.type == "nvidia")
        #expect(device.sharedMemory == false)
        #expect(device.displayName == "NVIDIA GeForce RTX 4090")
        #expect(device.utilPercent == 3)
        #expect(device.memUsedMiB == 1024)
        #expect(device.memTotalMiB == 24564)
        #expect(device.powerDrawW == 42.5)
        #expect(device.migMode == "[N/A]")
        let process = try #require(device.processes?.first)
        #expect(process.pid == 1234)
        #expect(process.usedMemoryMiB == 512)
        #expect(info.allDevices.count == 1)

        let environment = try #require(info.environment)
        #expect(environment.hardwareStatus == "detected")
        #expect(environment.checkedAt == "2026-12-05T10:00:01+08:00")
        #expect(environment.checks?.count == 3)
        let docker = try #require(environment.checks?.last)
        #expect(docker.vendor == "nvidia")
        #expect(docker.item == "docker")
        #expect(docker.code == "dockerConfigMissing")
        #expect(docker.reason == "No runtimes.nvidia entry")

        let summaries = try #require(info.summaries)
        #expect(summaries.count == 2)
        let nvidia = summaries[0]
        #expect(nvidia.vendor == "nvidia")
        #expect(nvidia.cardCount == 1)
        #expect(nvidia.memoryTotal == 25_757_220_864)
        #expect(nvidia.sharedMemoryTotal == nil)
        #expect(nvidia.isMeaningful)
        // 驱动检查存在但无卡的服务端占位汇总：不展示
        #expect(summaries[1].memoryPartial == true)
        #expect(!summaries[1].isMeaningful)
    }

    @Test("旧面板（≤ v2.4.x）快照：无 environment / summaries 也能解码；共享显存设备标记")
    func decodeLegacyShapes() throws {
        let info = try decode(#"""
            {
              "type": "intel",
              "gpu": [{
                "index": "0", "type": "intel", "productName": "Intel(R) UHD Graphics 630",
                "sharedMemory": true, "memUsed": "512 MiB", "memTotal": "16384 MiB",
                "processes": [{"pid": 5678, "processName": "WindowServer", "usedMemory": "12 MiB"}]
              }]
            }
            """#)
        #expect(info.environment == nil)
        #expect(info.summaries == nil)
        #expect(info.warnings == nil)
        #expect(!info.showsEnvironment)
        #expect(info.environmentState().status == .unknown)

        let device = try #require(info.gpu?.first)
        #expect(device.index == "0")
        #expect(device.sharedMemory == true)
        #expect(device.memPercent == 512.0 / 16384 * 100)
        #expect(device.processes?.first?.pid == 5678)
    }

    @Test("新增块形态异常时降级为空，不影响设备 / 进程展示")
    func malformedAddonsDegrade() throws {
        let info = try decode(#"""
            {
              "type": "nvidia", "driverVersion": "550.54.15",
              "gpu": [{"index": 0, "productName": "RTX 4090", "gpuUtil": "10 %"}],
              "collectedAt": 1730000000,
              "warnings": "oops",
              "environment": "oops",
              "summaries": [{"vendor": 1}]
            }
            """#)
        #expect(info.gpu?.first?.productName == "RTX 4090")
        #expect(info.collectedAt == nil)
        #expect(info.warnings == nil)
        #expect(info.environment == nil)
        #expect(info.summaries == nil)
    }

    // MARK: 环境状态

    @Test("状态判定：通过 / 待处理 / 未检测到 / 未知 / 检查失败")
    func environmentStatus() throws {
        #expect(try state(checks: [["vendor": "nvidia", "item": "driver", "status": "passed"]]).status == .passed)
        #expect(try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "toolkit", "status": "passed"],
            ["vendor": "nvidia", "item": "docker", "status": "passed", "code": ""],
        ]).status == .passed)

        let dockerPending = try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "docker", "status": "unconfigured"],
        ])
        #expect(dockerPending.status == .issues)
        #expect(dockerPending.issueCount == 1)

        let notDetected = try state(hardwareStatus: "not_detected")
        #expect(notDetected.status == .notDetected)
        #expect(notDetected.issueCount == 0)

        #expect(try state(hardwareStatus: "unknown").status == .unknown)
        #expect(try state(hardwareStatus: nil).status == .unknown)
        #expect(try state(loadFailed: true).status == .loadFailed)
    }

    @Test("问题数计入采集警告；非驱动且非 NVIDIA 的检查项不计入（网页端同口径）")
    func issueCounting() throws {
        let warned = try state(warnings: ["xpu-smi failed", "collect timeout"])
        #expect(warned.status == .issues)
        #expect(warned.issueCount == 2)

        let mixed = try state(checks: [
            ["vendor": "intel", "item": "driver", "status": "missing"],
            ["vendor": "intel", "item": "docker", "status": "failed"],
            ["vendor": "amd", "item": "toolkit", "status": "missing"],
            ["vendor": "nvidia", "item": "docker", "status": "passed"],
        ])
        #expect(mixed.checks.map(\.vendor) == ["intel", "nvidia"])
        #expect(mixed.issueCount == 1)
        #expect(mixed.status == .issues)
    }

    @Test("宿主机状态：可监控 / 部分可监控 / 未就绪 / 状态未知")
    func hostStatus() throws {
        let driverPassed = try state(checks: [["vendor": "nvidia", "item": "driver", "status": "passed"]])
        #expect(driverPassed.hostStatus(hasAccelerators: true) == .monitorAvailable)

        let partial = try state(checks: [
            ["vendor": "intel", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "driver", "status": "missing"],
        ])
        #expect(partial.hostStatus(hasAccelerators: true) == .monitorPartial)
        #expect(partial.hostStatus(hasAccelerators: false) == .notReady)

        let driverMissing = try state(checks: [["vendor": "nvidia", "item": "driver", "status": "missing"]])
        #expect(driverMissing.hostStatus(hasAccelerators: false) == .notReady)
        let driverUnknown = try state(checks: [["vendor": "nvidia", "item": "driver", "status": "unknown"]])
        #expect(driverUnknown.hostStatus(hasAccelerators: false) == .statusUnknown)
        #expect(try state().hostStatus(hasAccelerators: false) == .statusUnknown)
    }

    @Test("容器 GPU 支持状态：已就绪 / 未就绪 / 状态未知")
    func containerStatus() throws {
        let ready = try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "toolkit", "status": "passed"],
            ["vendor": "nvidia", "item": "docker", "status": "passed"],
        ])
        #expect(ready.containerStatus == .ready)

        let driverMissing = try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "missing"],
            ["vendor": "nvidia", "item": "toolkit", "status": "passed"],
        ])
        #expect(driverMissing.containerStatus == .notReady)

        let driverUnknown = try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "unknown"],
        ])
        #expect(driverUnknown.containerStatus == .statusUnknown)

        let toolkitUnknown = try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "toolkit", "status": "unknown"],
        ])
        #expect(toolkitUnknown.containerStatus == .statusUnknown)
    }

    @Test("处置方向：驱动优先，其次 Toolkit，再 Docker；无厂商的驱动项归为「查看详情」；全部通过为空")
    func guidance() throws {
        #expect(try state().guidance == nil)
        #expect(try state(checks: [["vendor": "nvidia", "item": "driver", "status": "passed"]]).guidance == nil)

        #expect(try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "missing"],
            ["vendor": "nvidia", "item": "toolkit", "status": "missing"],
        ]).guidance == .driver)

        #expect(try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "docker", "status": "failed"],
            ["vendor": "nvidia", "item": "toolkit", "status": "unconfigured"],
        ]).guidance == .toolkit)

        #expect(try state(checks: [
            ["vendor": "nvidia", "item": "driver", "status": "passed"],
            ["vendor": "nvidia", "item": "docker", "status": "unconfigured", "code": "dockerConfigPending"],
        ]).guidance == .docker)

        #expect(try state(checks: [["vendor": "", "item": "driver", "status": "failed"]]).guidance == .unknown)
        #expect(try state(checks: [["vendor": "nvidia", "item": "driver", "status": "unknown"]]).guidance == .unknown)
    }

    @Test("showEnvironment：枚举到硬件或存在检查项即为真；not_detected 且无检查项为假")
    func showsEnvironment() throws {
        #expect(try info(hardwareStatus: "detected").showsEnvironment)
        #expect(try info(hardwareStatus: "unknown").showsEnvironment)
        #expect(try info(hardwareStatus: "not_detected",
                         checks: [["vendor": "nvidia", "item": "driver", "status": "missing"]]).showsEnvironment)
        #expect(try info(hardwareStatus: "not_detected").showsEnvironment == false)
        #expect(try info(hardwareStatus: nil).showsEnvironment == false)
    }
}
