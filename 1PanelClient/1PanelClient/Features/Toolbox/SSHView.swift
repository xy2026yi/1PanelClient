//
//  SSHView.swift
//  1PanelClient
//
//  SSH 管理：服务操作 / 基础配置 / 完整配置编辑
//

import SwiftUI
import Combine

// MARK: - 数据模型

struct SSHConfig: Decodable {
    let autoStart: Bool
    let isExist: Bool
    let isActive: Bool
    let port: String
    let listenAddress: String
    let passwordAuthentication: String
    let pubkeyAuthentication: String
    let permitRootLogin: String
    let useDNS: String
}

struct SSHOperateRequest: Encodable {
    let operation: String
}

struct SSHUpdateRequest: Encodable {
    let key: String
    let oldValue: String
    let newValue: String
}

struct SSHFileRequest: Encodable {
    let name: String
}

struct SSHFileUpdateRequest: Encodable {
    let key: String
    /// 授权密钥更新需要显式传空串（抓包 {"key":"authKeys","path":"","value":…}）；sshdConf 默认即可
    var path: String = ""
    let value: String
}

// MARK: - ViewModel

@MainActor
final class SSHViewModel: ObservableObject {
    /// 所属服务器（密钥/授权密钥推页入口用）
    let server: ServerConfig
    @Published var config: SSHConfig?
    @Published var isLoading = true
    @Published var isOperating = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    private let client: APIClient

    init(server: ServerConfig) {
        self.server = server
        self.client = APIClient.shared(for: server)
    }

    func loadConfig() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let resp: SSHConfig = try await client.send(path: APIEndpoint.sshSearch.path, body: EmptyBody(), as: SSHConfig.self)
            config = resp
            errorMessage = nil
        } catch {
            // 页面退出取消不是失败：保留原配置
            guard !APIError.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func operate(_ operation: String) async {
        isOperating = true
        defer { isOperating = false }
        let req = SSHOperateRequest(operation: operation)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.sshOperate.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("操作成功")
            await loadConfig()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func update(key: String, oldValue: String, newValue: String) async {
        isOperating = true
        defer { isOperating = false }
        let req = SSHUpdateRequest(key: key, oldValue: oldValue, newValue: newValue)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.sshUpdate.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("配置已更新")
            await loadConfig()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct EmptyBody: Encodable {}

// MARK: - SSH 主视图

struct SSHView: View {
    @StateObject private var vm: SSHViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isServiceExpanded = false
    @State private var editingField: SSHField?
    @State private var pendingAction: String?
    @State private var showFullConfig = false
    /// 右上角三点菜单：密钥 / 授权密钥（自终端 SSH 页三点菜单移入）
    @State private var showMenu = false
    @State private var showCerts = false
    @State private var showAuthKeys = false

    enum SSHField: Identifiable {
        case port, listenAddress
        var id: Self { self }
    }

    init(server: ServerConfig) {
        _vm = StateObject(wrappedValue: PageVMStore.shared.vm(key: ManageItem.sshService.storeKey(server: server)) {
            SSHViewModel(server: server)
        })
    }

    var body: some View {
        Group {
            if vm.isLoading && vm.config == nil {
                LoadingStateView()
            } else if let config = vm.config {
                content(config: config)
            } else if let err = vm.errorMessage {
                ContentUnavailableView {
                    Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(err)
                } actions: {
                    Button(L10n.t("重试")) { Task { await vm.loadConfig() } }
                }
            }
        }
        .navigationTitle(L10n.t("服务管理"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EllipsisMenuButton {
                    withAnimation(Motion.fast) { showMenu.toggle() }
                }
                .accessibilityLabel(L10n.t("更多操作"))
            }
        }
        .overlay(alignment: .topTrailing) {
            if showMenu {
                EllipsisMenuPopup(entries: [
                    .action(title: L10n.t("密钥"), icon: "key") { showCerts = true },
                    .action(title: L10n.t("授权密钥"), icon: "checkmark.seal") { showAuthKeys = true },
                ]) {
                    withAnimation(Motion.fast) { showMenu = false }
                }
            }
        }
        .navigationDestination(isPresented: $showCerts) {
            SSHCertsView(server: vm.server)
        }
        .navigationDestination(isPresented: $showAuthKeys) {
            SSHAuthKeysView(server: vm.server)
        }
        .refreshable { await vm.loadConfig() }
        .task { await PageVMStore.shared.autoRefresh(vm: vm) { await vm.loadConfig() } }
        .localToast(message: $vm.successMessage)
        .alert(L10n.t("提示"), isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 {
                // 自动刷新成功清 errorMessage 时，alert 收起会在视图更新内同步回调
                // set——直接写 @Published 触发 "Publishing changes from within
                // view updates"警告，推迟到下一主线程周期；比较后清除，
                // 推迟窗口内新到的错误不被误抹
                let cleared = vm.errorMessage
                DispatchQueue.main.async {
                    if vm.errorMessage == cleared { vm.errorMessage = nil }
                }
            } }
        )) {
            Button(L10n.t("好的"), role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .alert(
            pendingAction.map { sshActionDisplayName($0) } ?? "",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            )
        ) {
            Button(L10n.t("取消"), role: .cancel) { pendingAction = nil }
            Button(L10n.t("确认"), role: .destructive) {
                Haptic.warning()
                let op = pendingAction
                pendingAction = nil
                if let op { Task { await vm.operate(op) } }
            }
        } message: {
            if let action = pendingAction {
                Text(L10n.f("将对 SSH 进行 %@ 操作，是否继续？", sshActionDisplayName(action)))
            }
        }
        .sheet(item: $editingField) { field in
            switch field {
            case .port:
                SSHFieldSheet(title: L10n.t("连接端口"), value: vm.config?.port ?? "22", placeholder: "22") { newVal in
                    Task { await vm.update(key: "Port", oldValue: vm.config?.port ?? "", newValue: newVal) }
                }
            case .listenAddress:
                SSHFieldSheet(title: L10n.t("监听地址"), value: vm.config?.listenAddress ?? "", placeholder: "0.0.0.0,::") { newVal in
                    Task { await vm.update(key: "ListenAddress", oldValue: vm.config?.listenAddress ?? "", newValue: newVal) }
                }
            }
        }
    }

    private func sshActionDisplayName(_ action: String) -> String {
        switch action {
        case "stop":    return L10n.t("停止")
        case "start":   return L10n.t("启动")
        case "restart": return L10n.t("重启")
        case "enable":  return L10n.t("开启自启")
        case "disable": return L10n.t("关闭自启")
        default:        return action
        }
    }

    @ViewBuilder
    private func content(config: SSHConfig) -> some View {
        List {
            // 服务管理
            ServiceStatusCard(
                title: "SSH",
                statusText: config.isActive ? L10n.t("运行中") : L10n.t("已停止"),
                statusColor: config.isActive ? .statusRunning : .statusStopped,
                isOperating: vm.isOperating,
                isExpanded: $isServiceExpanded,
                actions: [
                    ServiceAction(
                        title: config.isActive ? L10n.t("停止") : L10n.t("启动"),
                        icon: config.isActive ? "stop.fill" : "play.fill",
                        color: config.isActive ? .orange : .green
                    ) { pendingAction = config.isActive ? "stop" : "start" },
                    ServiceAction(title: L10n.t("重启"), icon: "arrow.triangle.2.circlepath", color: .blue) {
                        pendingAction = "restart"
                    },
                    ServiceAction(title: L10n.t("配置"), icon: "doc.text", color: .indigo) {
                        showFullConfig = true
                    }
                ]
            ) {
                IconBadge(systemName: "terminal", color: .blue, size: 44)
            } extra: {
                Toggle(L10n.t("开机自启"), isOn: Binding(
                    get: { config.autoStart },
                    set: { newVal in
                        pendingAction = newVal ? "enable" : "disable"
                    }
                ))
                .disabled(vm.isOperating)
            }

            // 基础配置
            Section {
                Button { editingField = .port } label: {
                    HStack {
                        Text(L10n.t("连接端口"))
                        Spacer()
                        Text(config.port)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button { editingField = .listenAddress } label: {
                    HStack {
                        Text(L10n.t("监听地址"))
                        Spacer()
                        Text(config.listenAddress.isEmpty ? L10n.t("默认") : config.listenAddress)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Picker(L10n.t("root 用户"), selection: Binding(
                    get: { config.permitRootLogin },
                    set: { newVal in
                        Task { await vm.update(key: "PermitRootLogin", oldValue: config.permitRootLogin, newValue: newVal) }
                    }
                )) {
                    Text(L10n.t("允许 SSH 登陆")).tag("yes")
                    Text(L10n.t("禁止 SSH 登陆")).tag("no")
                    Text(L10n.t("仅允许密钥登陆")).tag("without-password")
                    Text(L10n.t("仅允许预定义命令")).tag("forced-commands-only")
                }
                .disabled(vm.isOperating)

                Toggle(L10n.t("密码认证"), isOn: Binding(
                    get: { config.passwordAuthentication == "yes" },
                    set: { newVal in
                        Task { await vm.update(key: "PasswordAuthentication", oldValue: config.passwordAuthentication, newValue: newVal ? "yes" : "no") }
                    }
                ))
                .disabled(vm.isOperating)

                Toggle(L10n.t("密钥认证"), isOn: Binding(
                    get: { config.pubkeyAuthentication == "yes" },
                    set: { newVal in
                        Task { await vm.update(key: "PubkeyAuthentication", oldValue: config.pubkeyAuthentication, newValue: newVal ? "yes" : "no") }
                    }
                ))
                .disabled(vm.isOperating)

                Toggle(L10n.t("反向解析"), isOn: Binding(
                    get: { config.useDNS == "yes" },
                    set: { newVal in
                        Task { await vm.update(key: "UseDNS", oldValue: config.useDNS, newValue: newVal ? "yes" : "no") }
                    }
                ))
                .disabled(vm.isOperating)
            } header: {
                SectionLabel(title: L10n.t("基础配置"), systemImage: "slider.horizontal.3")
            }
        }
        .navigationDestination(isPresented: $showFullConfig) {
            SSHFullConfigView(server: ServerManager.shared.current ?? ServerConfig(name: "", baseURL: "", apiKey: ""))
        }
    }
}

// MARK: - 字段编辑 Sheet

struct SSHFieldSheet: View {
    let title: String
    let value: String
    let placeholder: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(title) {
                    TextField(placeholder, text: $input)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(title == L10n.t("连接端口") ? .numberPad : .default)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { input = value }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("保存")) {
                        onSave(input)
                        dismiss()
                    }
                    .disabled(input == value)
                }
            }
        }
        .bottomSheetDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - SSH 完整配置编辑

struct SSHFullConfigView: View {
    let server: ServerConfig

    @State private var configText = ""
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var successMessage: String?
    @State private var errorMessage: String?
    /// 保存确认（与网页端一致：直接改配置文件有断服风险，先确认再提交）
    @State private var showSaveConfirm = false

    private let client: APIClient

    init(server: ServerConfig) {
        self.server = server
        self.client = APIClient.shared(for: server)
    }

    var body: some View {
        Group {
            if isLoading {
                LoadingStateView()
            } else {
                CodeEditorArea(text: $configText)
            }
        }
        .navigationTitle(L10n.t("sshd_config"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.t("保存")) {
                    showSaveConfirm = true
                }
                .disabled(isSaving || isLoading)
            }
        }
        .task { await loadConfig() }
        .localToast(message: $successMessage)
        .alert(L10n.t("SSH 配置修改"), isPresented: $showSaveConfirm) {
            Button(L10n.t("取消"), role: .cancel) { }
            Button(L10n.t("确认"), role: .destructive) {
                Haptic.warning()
                Task { await save() }
            }
        } message: {
            Text(L10n.t("直接修改配置文件可能会导致服务不可用，请谨慎操作，是否继续？"))
        }
        .alert(L10n.t("提示"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L10n.t("好的"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadConfig() async {
        isLoading = true
        let req = SSHFileRequest(name: "sshdConf")
        do {
            let resp: String = try await client.send(path: APIEndpoint.sshFile.path, body: req, as: String.self)
            configText = resp
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func save() async {
        isSaving = true
        let req = SSHFileUpdateRequest(key: "sshdConf", value: configText)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.sshFileUpdate.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("已保存")
        } catch {
            errorMessage = error.localizedDescription
        }
        isSaving = false
    }
}
