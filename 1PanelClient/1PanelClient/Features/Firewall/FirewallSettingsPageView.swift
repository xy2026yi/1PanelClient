//
//  FirewallSettingsPageView.swift
//  1PanelClient
//
//  防火墙「设置」段内容（嵌入 FirewallView 第四段；原独立推页已并入，
//  Form 外壳与导航栏由外层 List 提供）
//

import SwiftUI
import Combine

// MARK: - 设置段（防火墙第四段）

/// 防火墙设置：禁 Ping / 面板端口白名单 / 三组防护后端。
/// 后端（系统防火墙 / 端口转发 / 容器端口防护）用下拉选择，切换需弹窗确认；
/// 错误提示与 toast 复用外层 FirewallView 的弹窗，不在此重复挂载
struct FirewallSettingsContent: View {
    @ObservedObject var vm: FirewallViewModel

    /// 待确认的后端切换（弹窗确认后才下发 select）
    @State private var pendingSwitch: BackendSwitch?
    /// 被拦截的切换（当前后端仍含运行时规则，仅提示不发请求）
    @State private var blockedSwitch: (current: String, target: String)?
    /// 停用 IPv6 支持（高危：逐子系统解绑 IPv6 族 + 移除白名单 v6 条目，先弹窗确认）
    @State private var pendingIPv6Off = false

    struct BackendSwitch: Identifiable {
        let subsystem: String
        let backend: String
        var id: String { "\(subsystem)/\(backend)" }
    }

    var body: some View {
        Group {
            // 加载失败：明确展示原因 + 重试（此前静默吞错，设置段只能看到
            // 白名单 0 / 后端选择器空置，无从分辨是请求失败还是解码失败）
            if vm.settings == nil, let err = vm.settingsErrorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(L10n.t("设置加载失败"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.semanticWarning)
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button {
                            Task { await vm.loadSettings() }
                        } label: {
                            Label(L10n.t("重试"), systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                settingsSections
            }
        }
        // 切入设置段自愈：正常随 refresh 预载，缺失（如加载竞态/失败后未重试）时补拉
        .task { if vm.settings == nil && vm.settingsErrorMessage == nil {
            await vm.loadSettings()
        } }
        // 下拉切换后端：弹窗确认（确认后 select，取消回弹为当前后端）
        .alert(L10n.t("确认"), isPresented: Binding(
            get: { pendingSwitch != nil },
            set: { if !$0 { pendingSwitch = nil } }
        )) {
            Button(L10n.t("取消"), role: .cancel) { pendingSwitch = nil }
            Button(L10n.t("确认"), role: .destructive) {
                Haptic.warning()
                guard let sw = pendingSwitch else { return }
                pendingSwitch = nil
                Task {
                    await vm.operateBackend(subsystem: sw.subsystem, backend: sw.backend,
                                            operation: "select")
                }
            }
        } message: {
            Text(L10n.f("确认切换为 %@？", pendingSwitch?.backend ?? ""))
        }
        // 切换被拦：当前后端仍含 1Panel 运行时规则，须先重置（仅提示，不发请求）
        .alert(L10n.t("重置"), isPresented: Binding(
            get: { blockedSwitch != nil },
            set: { if !$0 { blockedSwitch = nil } }
        )) {
            Button(L10n.t("好的"), role: .cancel) { blockedSwitch = nil }
        } message: {
            Text(L10n.f("当前后端 %@ 仍存在 1Panel 运行时规则，请先重置该后端，再切换到 %@。重置仅清理运行时规则，数据库策略会保留，切换后可以重新初始化。", blockedSwitch?.current ?? "", blockedSwitch?.target ?? ""))
        }
        // 停用 IPv6 支持确认（开启无确认直接执行；抓包 2026-10-21 只有停用提示文案）
        .alert(L10n.t("停用 IPv6 支持"), isPresented: $pendingIPv6Off) {
            Button(L10n.t("取消"), role: .cancel) { }
            Button(L10n.t("确认"), role: .destructive) {
                Haptic.warning()
                Task { await vm.setIPv6Enabled(false) }
            }
        } message: {
            Text(L10n.t("停用 1Panel 管理的 iptables、nftables IPv6 规则。\n隐藏容器 IPv6 端口信息。\n移除白名单中的 IPv6 规则，其余已有 IPv6 规则保留。\n不会关闭服务器的 IPv6 网络功能。\n停用后，相关 IPv6 访问限制和端口转发将不再生效。"))
        }
    }

    /// 设置段正常内容（settings 已加载时）
    @ViewBuilder
    private var settingsSections: some View {
        Section {
            // IPv6 支持（v2.4.0 顶层开关；置于禁 Ping 之上，停用需弹窗确认）
            Toggle(L10n.t("IPv6 支持"), isOn: Binding(
                get: { vm.settings?.ipv6Enabled ?? vm.systemStatus?.ipv6Enabled ?? false },
                set: { on in
                    if on {
                        Task { await vm.setIPv6Enabled(true) }
                    } else {
                        pendingIPv6Off = true
                    }
                }
            ))
            .disabled(vm.isOperating)
            Toggle(L10n.t("禁 Ping"), isOn: Binding(
                get: { vm.settings?.pingBlocked ?? vm.systemStatus?.pingBlocked ?? false },
                set: { on in
                    Task {
                        // 开 = 启用禁 ping（enableBanPing），关 = 停用（disableBanPing）
                        await vm.operateFirewall(on ? "enableBanPing" : "disableBanPing")
                    }
                }
            ))
            .disabled(vm.isOperating)
            NavigationLink {
                FirewallWhitelistView(vm: vm)
            } label: {
                HStack {
                    Text(L10n.t("面板端口白名单"))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(verbatim: "\(vm.settings?.portWhiteList?.count ?? 0)")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            SectionLabel(title: L10n.t("基础设置"), systemImage: "gearshape")
        } footer: {
            Text(L10n.t("禁 Ping 后服务器不再响应 ICMP 探测；端口白名单外的高校验规则见任务日志。"))
        }

        firewallBackendSection
    }

    /// 防火墙后端组：三组子系统后端（系统防火墙/端口转发/容器端口防护）合并为
    /// 一组展示（组名「防火墙」），各自的选择、切换确认与拦截逻辑不变
    private var firewallBackendSection: some View {
        Section {
            backendPickerRow(title: L10n.t("系统防火墙"), subsystem: "system",
                             group: vm.settings?.system)
            backendPickerRow(title: L10n.t("端口转发"), subsystem: "forwarding",
                             group: vm.settings?.forwarding)
            backendPickerRow(title: L10n.t("容器端口防护"), subsystem: "docker",
                             group: vm.settings?.docker)
        } header: {
            SectionLabel(title: L10n.t("防火墙"), systemImage: "server.rack")
        } footer: {
            // 各组当前后端不可用的原因合并展示（如「未安装 / 由发行版管控」）
            let reasons = [vm.settings?.system, vm.settings?.forwarding, vm.settings?.docker]
                .compactMap { unusableReason(group: $0) }
            if reasons.isEmpty {
                Text(L10n.t("切换防护后端将重建对应规则链，期间服务可能短暂中断"))
            } else {
                Text(reasons.joined(separator: "\n"))
            }
        }
    }

    /// 单个子系统的后端选择（形态 3 描边菜单；未安装 / 不支持的选项不展示，
    /// 当前选中不在可选列表时兜底保留，避免无效 selection）
    private func backendPickerRow(title: String, subsystem: String,
                                  group: FirewallBackendGroup?) -> some View {
        OutlinedPicker(label: title,
                       options: backendOptionKeys(group: group),
                       selection: backendBinding(subsystem: subsystem, group: group),
                       optionLabels: backendOptionLabels(group: group))
            .disabled(vm.isOperating)
    }

    /// 可选后端键：可用选项 + 当前选中兜底（去重）
    private func backendOptionKeys(group: FirewallBackendGroup?) -> [String] {
        var keys = (group?.options ?? [])
            .filter { $0.installed == true && $0.supported != false }
            .compactMap { $0.name }
        if let selected = group?.selected, !selected.isEmpty,
           !(group?.options ?? []).contains(where: { $0.name == selected && $0.installed == true && $0.supported != false }) {
            keys.insert(selected, at: 0)
        }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }

    private func backendOptionLabels(group: FirewallBackendGroup?) -> [String: String] {
        var labels: [String: String] = [:]
        for option in group?.options ?? [] {
            if let name = option.name { labels[name] = name.uppercased() }
        }
        if let selected = group?.selected { labels[selected] = selected.uppercased() }
        return labels
    }

    /// 选择值真源是服务端的 group.selected；用户改选仅触发确认弹窗，不直接落状态。
    /// 当前后端仍含运行时规则（settings options 中当前 name 的 initialized=true）
    /// 时不发请求，改弹「请先重置」提示（服务端此时返回 409 FW_BACKEND_CLEANUP_REQUIRED）
    private func backendBinding(subsystem: String, group: FirewallBackendGroup?) -> Binding<String> {
        Binding<String>(
            get: { group?.selected ?? "" },
            set: { chosen in
                guard let group, !chosen.isEmpty, chosen != group.selected else { return }
                if group.currentInitialized {
                    blockedSwitch = (current: group.current ?? group.selected ?? "", target: chosen)
                    return
                }
                pendingSwitch = BackendSwitch(subsystem: subsystem, backend: chosen)
            }
        )
    }

    /// 当前选中项不可用时给出原因（如「未安装 / 由发行版管控」）
    private func unusableReason(group: FirewallBackendGroup?) -> String? {
        guard let group, let selected = group.selected else { return nil }
        guard let option = (group.options ?? []).first(where: { $0.name == selected }) else {
            return nil
        }
        let reason = option.supportReason ?? option.message ?? ""
        return reason.isEmpty ? nil : L10n.f("%@：%@", selected.uppercased(), reason)
    }
}
