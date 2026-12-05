# 1PanelClient

Unofficial third-party iOS client for [1Panel](https://1panel.cn) — the open-source Linux server management panel.
（[1Panel](https://1panel.cn) 的非官方第三方 iOS 客户端 — 开源 Linux 服务器运维管理面板。）

> 本项目为独立开发的第三方客户端，仅通过 1Panel 开放 API 与用户自行部署的面板通信，与 1Panel 项目及其开发商无关联，亦未获其背书。

原生 Swift + SwiftUI 构建，通过 1Panel v2 OpenAPI 远程管理服务器：多服务器 / 多节点管理、应用商店、网站与 SSL 证书、数据库、Docker 容器与终端、计划任务、防火墙 / WAF、监控告警等 19 个管理模块，并附带桌面小组件与应用锁。

## 面板版本适配 / Panel Version Compatibility

当前适配的 1Panel 面板版本为 v2.5.1 **（防火墙模块基于 v2.3.0 重构后 API，v2.4.0 进一步移除规则同步/纳管；KVM 虚拟机自 v2.5.0 起改走社区版接口，更低版本面板上 KVM 不可用；vLLM 实例监控随面板迁入专业版，客户端已下线；v2.3.0 以下面板进入防火墙页会提示升级）**。

接口请求与页面显示均基于该版本抓包对齐；面板版本过高或过低时，接口字段口径可能不一致，导致数据显示异常或部分功能不可用。遇到显示 / 功能问题时，请先确认服务端面板版本是否为适配版本。

各版本对应关系（Release 说明首行与 AltStore 更新弹窗也会标注适配面板版本）：

| 客户端版本 | 适配面板版本 | 备注 |
|---|---|---|
| v0.1.x | v2.2.5 | |
| v0.2.0 – v0.2.1 | v2.3.1 | |
| v0.2.2 – v0.2.3 | v2.3.2 | |
| v0.2.4 | v2.3.2 | 面板 v2.3.2 系列最后一版 |
| v0.2.5 | v2.4.0 – v2.4.1 | |
| v0.2.6 | v2.4.0 – v2.4.1 | 新增账号密码引导登录 |
| v0.2.7 | v2.4.1 | 创建网站新增运行环境类型；运行环境支持 Java/.NET；日志记录三段合一并支持清空/导出 |
| v0.2.8 | v2.5.1 | 现行（KVM 虚拟机适配社区版接口（数量上限提示 / 一键启用 libvirt）；计划任务访问 URL 支持逐地址 User-Agent；GPU 环境检查；飞书频道内置托管与旧插件切换；OpenResty 性能调整新增反向代理超时；应用图标外链不透传面板凭据；接口密钥「永不过期」修复；同步长请求超时修复（证书申请 / 模块安装等不再被 30 秒截断）；本地化遗漏修复） |

This client is currently aligned with 1Panel **v2.5.1** (the firewall module targets the v2.3.0+ rebuilt API without rule sync/adopt; KVM uses the community-edition API since v2.5.0 and is unavailable on older panels; vLLM instance monitoring was moved into the Pro edition upstream and has been removed from the client; panels older than v2.3.0 are prompted to upgrade when opening the firewall page).
Requests and UI are aligned against this version via packet captures; if the panel version is newer or older, API field shapes may differ, causing display issues or unavailable features. Each release's notes (and the AltStore update prompt) state the panel version it targets.

## 文档 / Documentation

- 中文文档：[docs/README-CN.md](docs/README-CN.md)
- English docs: [docs/README-EN.md](docs/README-EN.md)
- 功能列表：[docs/FEATURES.md](docs/FEATURES.md)

## 声明 / Statement

**此项目使用 Vibe Coding 随手开发的，本人完全不会代码，功能也尚未经过完整测试与验收。如需下载使用，请务必留意数据安全并谨慎评估，重要数据建议提前备份。如果你有实际使用需求，更推荐选择同类中成熟优秀的开源项目，或直接使用官方 App，它们在稳定性、安全性和后续维护上都更有保障。另外，本项目可能随时停止维护，请勿将其用于关键场景。**

**This project was hastily developed using Vibe Coding. I have absolutely no coding skills, and its functionality has not yet undergone complete testing and acceptance. If you wish to download and use it, please pay close attention to data security and carefully evaluate the project. It is strongly recommended to back up important data in advance. If you have actual usage needs, it is highly recommended to choose a mature and excellent open-source project in the same category, or directly use the official app, as they offer better guarantees in terms of stability, security, and subsequent maintenance. Furthermore, this project may cease maintenance at any time; please do not use it for critical scenarios.**

## 快速开始

```bash
git clone https://github.com/xy2026yi/1PanelClient.git
cd 1PanelClient
```

用 Xcode 26+ 打开 `1PanelClient/1PanelClient.xcodeproj`，连接真机 Build & Run；或使用 `build-ipa.sh` 打包未签名 IPA。详见上方文档。

## 侧载安装 / Sideload

每次 Release 附带未签名 IPA，可用 [AltStore](https://altstore.io) / [SideStore](https://sidestore.io) / Sideloadly 用你自己的 Apple ID 重签安装。

**AltStore / SideStore 一键更新**：在「源 / Sources」中添加以下地址，之后每次发版刷新即可收到更新提示：

```
https://github.com/xy2026yi/1PanelClient/releases/latest/download/altstore.json
```

注意事项：

- 免费 Apple ID 签名有效期 7 天、最多同时 3 个应用，到期需连接 AltServer 重新签名；付费开发者账号有效期为 1 年
- 侧载版不含桌面小组件（App 内功能不受影响）
- 需要 iOS 26.5+

## License

本项目基于 [GPL-3.0](LICENSE) 许可发布。

1Panel 本体（[1Panel-dev/1Panel](https://github.com/1Panel-dev/1Panel)）同样采用 GPL-3.0。

本项目使用 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（MIT License）。
