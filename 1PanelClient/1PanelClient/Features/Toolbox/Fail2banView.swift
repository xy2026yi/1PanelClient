//
//  Fail2banView.swift
//  1PanelClient
//
//  Fail2ban 管理：基础配置 / 服务操作 / 白名单 / 黑名单 / 完整配置
//

import SwiftUI
import Combine

// MARK: - 数据模型

struct Fail2banBase: Decodable {
    let isEnable: Bool
    let isActive: Bool
    let isExist: Bool
    let version: String?
    let port: Int
    let maxRetry: Int
    let banTime: String
    let findTime: String
    let banAction: String
    let logPath: String
}

struct Fail2banUpdateRequest: Encodable {
    let key: String
    let value: String
}

struct Fail2banOperateRequest: Encodable {
    let operation: String
}

struct Fail2banSearchRequest: Encodable {
    let status: String
}

struct Fail2banIPRequest: Encodable {
    let operate: String
    let ips: [String]
}

struct Fail2banConfRequest: Encodable {
    let file: String
}

struct FileSearchRequest: Encodable {
    let path: String
    let expand: Bool
    let page: Int
    let pageSize: Int
    let showHidden: Bool
}

struct FileSearchResponse: Decodable {
    let path: String
    let items: [FileItem]?
}

struct FileItem: Decodable, Identifiable, Hashable {
    let path: String
    let name: String
    let isDir: Bool
    let isSymlink: Bool?
    let isHidden: Bool?
    let size: Int64?
    let modTime: String?
    let user: String?
    let group: String?
    let mode: String?
    let linkPath: String?
    /// 文件收藏 ID（files/search 返回；0/缺失 = 未收藏）
    let favoriteID: Int?

    var id: String { path }

    var isFavorite: Bool { (favoriteID ?? 0) > 0 }
}

// MARK: - ViewModel

@MainActor
final class Fail2banViewModel: ObservableObject {
    @Published var base: Fail2banBase?
    @Published var isLoading = true
    @Published var isOperating = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    /// 白名单 / 黑名单
    @Published var whitelist: [String] = []
    @Published var blacklist: [String] = []

    private let client: APIClient

    init(server: ServerConfig) {
        self.client = APIClient.shared(for: server)
    }

    var isInstalled: Bool { base?.isExist ?? false }

    func loadBase() async {
        isLoading = true
        defer { isLoading = false }
        do {
            base = try await client.send(path: APIEndpoint.fail2banBase.path, method: "GET", as: Fail2banBase.self)
            errorMessage = nil
        } catch {
            // 页面退出取消不是失败：保留原状态
            guard !APIError.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func update(key: String, value: String) async {
        isOperating = true
        errorMessage = nil
        successMessage = nil
        defer { isOperating = false }
        let req = Fail2banUpdateRequest(key: key, value: value)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.fail2banUpdate.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("配置已更新")
            await loadBase()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func operate(_ operation: String) async {
        isOperating = true
        errorMessage = nil
        successMessage = nil
        defer { isOperating = false }
        let req = Fail2banOperateRequest(operation: operation)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.fail2banOperate.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("操作成功")
            await loadBase()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadList(status: String) async {
        let req = Fail2banSearchRequest(status: status)
        do {
            let resp: [String] = try await client.send(path: APIEndpoint.fail2banSearch.path, body: req, as: [String].self)
            if status == "ignore" { whitelist = resp }
            else { blacklist = resp }
        } catch {
            // 页面退出取消不是失败：保留原快照
            guard !APIError.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func saveIPs(operate: String, ips: [String], status: String) async {
        isOperating = true
        errorMessage = nil
        successMessage = nil
        defer { isOperating = false }
        let req = Fail2banIPRequest(operate: operate, ips: ips)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.fail2banOperateSSHD.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("保存成功")
            await loadList(status: status)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Fail2ban 主视图

struct Fail2banView: View {
    @StateObject private var vm: Fail2banViewModel
    @Environment(\.dismiss) private var dismiss

    /// 安装入口（脚本库）跳转用
    private let server: ServerConfig

    @State private var activeSheet: Fail2banSheet?
    @State private var isServiceExpanded = false
    @State private var pendingAction: String?
    /// 完整配置编辑（push 进入；不再 sheet）
    @State private var showFullConfig = false

    enum Fail2banSheet: Identifiable {
        case port, maxRetry, banTime, findTime, banAction, logPath
        case whitelist, blacklist
        var id: Self { self }
    }

    init(server: ServerConfig) {
        self.server = server
        _vm = StateObject(wrappedValue: PageVMStore.shared.vm(key: ManageItem.fail2ban.storeKey(server: server)) {
            Fail2banViewModel(server: server)
        })
    }

    /// 未安装：与 FTP 未安装页同款样式，安装入口跳转脚本库
    private var notInstalledView: some View {
        VStack(spacing: 20) {
            Spacer()

            IconBadge(systemName: "lock.shield", color: .orange, size: 72, cornerRadius: Radius.large)
                .opacity(0.5)

            VStack(spacing: 8) {
                Text(L10n.f("%@未安装", "Fail2ban"))
                    .font(.headline)
                Text(L10n.f("请先安装 %@ 后再使用此功能", "Fail2ban"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            NavigationLink {
                ToolboxScriptInstallView(server: server, keyword: "fail2ban", title: "Fail2ban")
            } label: {
                Label(L10n.f("安装 %@", "Fail2ban"), systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 40)

            Spacer()
        }
        .padding()
    }

    var body: some View {
        Group {
            if vm.isLoading && vm.base == nil {
                LoadingStateView()
            } else if let base = vm.base {
                if base.isExist {
                    content(base: base)
                } else {
                    notInstalledView
                }
            } else if let err = vm.errorMessage {
                ContentUnavailableView {
                    Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(err)
                } actions: {
                    Button(L10n.t("重试")) { Task { await vm.loadBase() } }
                }
            }
        }
        .navigationTitle(L10n.t("Fail2ban"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.loadBase() }
        .task { await PageVMStore.shared.autoRefresh(vm: vm) { await vm.loadBase() } }
        .localToast(message: $vm.successMessage)
        .alert(
            pendingAction.map { fail2banActionDisplayName($0) } ?? "",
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
                Text(L10n.f("将对 Fail2ban 进行 %@ 操作，是否继续？", fail2banActionDisplayName(action)))
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .port:
                Fail2banNumberSheet(title: L10n.t("监听 SSH 端口"), value: Double(vm.base?.port ?? 22), unit: nil) { val in
                    Task { await vm.update(key: "port", value: "\(Int(val))") }
                }
            case .maxRetry:
                Fail2banNumberSheet(title: L10n.t("最大重试次数"), value: Double(vm.base?.maxRetry ?? 5), unit: nil) { val in
                    Task { await vm.update(key: "maxretry", value: "\(Int(val))") }
                }
            case .banTime:
                Fail2banTimeSheet(title: L10n.t("禁用时间"), rawValue: vm.base?.banTime ?? "600") { val in
                    Task { await vm.update(key: "bantime", value: val) }
                }
            case .findTime:
                Fail2banTimeSheet(title: L10n.t("发现周期"), rawValue: vm.base?.findTime ?? "300") { val in
                    Task { await vm.update(key: "findtime", value: val) }
                }
            case .banAction:
                Fail2banActionSheet(current: vm.base?.banAction ?? "ufw") { val in
                    Task { await vm.update(key: "banaction", value: val) }
                }
            case .logPath:
                Fail2banLogPathSheet(server: ServerManager.shared.current ?? ServerConfig(name: "", baseURL: "", apiKey: ""), currentPath: vm.base?.logPath ?? "") { val in
                    Task { await vm.update(key: "logpath", value: val) }
                }
            case .whitelist:
                Fail2banIPListView(title: L10n.t("白名单"), status: "ignore", vm: vm)
            case .blacklist:
                Fail2banIPListView(title: L10n.t("黑名单"), status: "banned", vm: vm)
            }
        }
        // 完整配置编辑（push；返回即取消，保存留在页内 toast）
        .navigationDestination(isPresented: $showFullConfig) {
            Fail2banFullConfigView(server: server)
        }
    }

    @ViewBuilder
    private func content(base: Fail2banBase) -> some View {
        List {
            serviceSection(base: base)
            configSection(base: base)
        }
    }

    // MARK: - 服务管理

    private func serviceSection(base: Fail2banBase) -> some View {
        ServiceStatusCard(
            title: "Fail2ban",
            subtitle: base.version.map { "v\($0)" },
            statusText: base.isActive ? L10n.t("运行中") : L10n.t("已停止"),
            statusColor: base.isActive ? .statusRunning : .statusStopped,
            isOperating: vm.isOperating,
            isExpanded: $isServiceExpanded,
            actions: [
                ServiceAction(
                    title: base.isActive ? L10n.t("停止") : L10n.t("启动"),
                    icon: base.isActive ? "stop.fill" : "play.fill",
                    color: base.isActive ? .orange : .green
                ) { pendingAction = base.isActive ? "stop" : "start" },
                ServiceAction(title: L10n.t("重启"), icon: "arrow.triangle.2.circlepath", color: .blue) {
                    pendingAction = "restart"
                },
                ServiceAction(title: L10n.t("白名单"), icon: "checkmark.shield", color: .green) {
                    activeSheet = .whitelist
                },
                ServiceAction(title: L10n.t("黑名单"), icon: "hand.raised", color: .red) {
                    activeSheet = .blacklist
                },
                ServiceAction(title: L10n.t("配置"), icon: "doc.text", color: .indigo) {
                    showFullConfig = true
                }
            ]
        ) {
            IconBadge(systemName: "shield.lefthalf.filled", color: .indigo, size: 44)
        } extra: {
            Toggle(L10n.t("开机自启"), isOn: Binding(
                get: { base.isEnable },
                set: { newVal in
                    pendingAction = newVal ? "enable" : "disable"
                }
            ))
            .disabled(vm.isOperating)
        }
    }

    // MARK: - 基础配置

    private func fail2banActionDisplayName(_ action: String) -> String {
        switch action {
        case "stop":    return L10n.t("停止")
        case "start":   return L10n.t("启动")
        case "restart": return L10n.t("重启")
        case "enable":  return L10n.t("开启自启")
        case "disable": return L10n.t("关闭自启")
        default:        return action
        }
    }

    private func configSection(base: Fail2banBase) -> some View {
        Section {
            configRow(title: L10n.t("监听 SSH 端口"), value: "\(base.port)") { activeSheet = .port }
            configRow(title: L10n.t("最大重试次数"), value: "\(base.maxRetry)") { activeSheet = .maxRetry }
            configRow(title: L10n.t("禁用时间"), value: base.banTime) { activeSheet = .banTime }
            configRow(title: L10n.t("发现周期"), value: base.findTime) { activeSheet = .findTime }
            configRow(title: L10n.t("禁用方式"), value: base.banAction) { activeSheet = .banAction }
            configRow(title: L10n.t("日志路径"), value: base.logPath) { activeSheet = .logPath }
        } header: {
            SectionLabel(title: L10n.t("基础配置"), systemImage: "slider.horizontal.3")
        }
    }

    private func configRow(title: String, value: String, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 数字输入 Sheet（端口 / 重试次数）

struct Fail2banNumberSheet: View {
    let title: String
    let value: Double
    let unit: String?
    let onConfirm: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(title) {
                    TextField(L10n.t(""), text: $input)
                        .keyboardType(.numberPad)
                        .font(.dataMonospacedBody)
                        .onAppear { input = "\(Int(value))" }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("保存")) {
                        if let v = Double(input) { onConfirm(v) }
                        dismiss()
                    }
                    .disabled(input.isEmpty)
                }
            }
        }
        .bottomSheetDetents([.medium])
    }
}

// MARK: - 时间输入 Sheet（禁用时间 / 发现周期）

struct Fail2banTimeSheet: View {
    let title: String
    let rawValue: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var amount: String = ""
    @State private var unit: String = ""

    /// 单位选项（形态 3）：值与展示分离，秒为缺省
    private let units: [(value: String, label: String)] = [
        ("s", L10n.t("秒")),
        ("m", L10n.t("分钟")),
        ("h", L10n.t("小时")),
        ("d", L10n.t("天")),
        ("y", L10n.t("年")),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section(title) {
                    OutlinedTextField(label: L10n.t("数值"), prompt: "600",
                                      text: $amount, keyboardType: .numberPad)
                    OutlinedPicker(label: L10n.t("单位"),
                                   options: units.map(\.value),
                                   selection: $unit,
                                   optionLabels: Dictionary(uniqueKeysWithValues:
                                       units.map { ($0.value, $0.label) }))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("保存")) {
                        onConfirm("\(amount)\(unit)")
                        dismiss()
                    }
                    .disabled(amount.isEmpty)
                }
            }
        }
        .bottomSheetDetents([.medium])
        .onAppear { parseRaw() }
    }

    private func parseRaw() {
        let chars = rawValue
        var numPart = ""
        var unitPart = "s"
        for ch in chars {
            if ch.isNumber { numPart.append(ch) }
            else if !numPart.isEmpty {
                unitPart = String(ch)
                break
            }
        }
        if numPart.isEmpty { numPart = rawValue }
        amount = numPart
        // 未知单位回落秒，避免 Picker selection 落在选项外
        unit = units.contains(where: { $0.value == unitPart }) ? unitPart : "s"
    }
}

// MARK: - 禁用方式 Sheet

struct Fail2banActionSheet: View {
    let current: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection = ""

    private let actions: [(value: String, label: String, desc: String)] = [
        ("iptables-allports", "iptables-allports", L10n.t("通过 iptables 来禁用指定的 IP 地址(所有端口)")),
        ("iptables-multiport", "iptables-multiport", L10n.t("通过 iptables 来禁用指定的 IP 地址")),
        ("firewallcmd-ipset", "firewallcmd-ipset", L10n.t("通过 firewallcmd ipset 来禁用指定的 IP 地址")),
        ("ufw", "ufw", L10n.t("通过 ufw 来禁用指定的 IP 地址")),
    ]

    var body: some View {
        NavigationStack {
            Form {
                ForEach(actions, id: \.value) { action in
                    Button {
                        selection = action.value
                        onConfirm(action.value)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(action.label).foregroundStyle(.primary)
                                Text(action.desc).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if (selection.isEmpty ? current : selection) == action.value {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(L10n.t("禁用方式"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
            }
        }
        .bottomSheetDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 日志路径 Sheet（手动输入 + 文件浏览）

struct Fail2banLogPathSheet: View {
    let server: ServerConfig
    let currentPath: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var inputPath = ""
    @State private var showFileBrowser = false

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.t("日志路径")) {
                    TextField(L10n.t("/var/log/auth.log"), text: $inputPath)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.dataMonospacedBody)
                        .onAppear { inputPath = currentPath }
                }
                Section {
                    Button {
                        showFileBrowser = true
                    } label: {
                        Label(L10n.t("从服务器选择文件"), systemImage: "folder")
                    }
                }
            }
            .navigationTitle(L10n.t("日志路径"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("保存")) {
                        onConfirm(inputPath)
                        dismiss()
                    }
                    .disabled(inputPath.isEmpty)
                }
            }
            .sheet(isPresented: $showFileBrowser) {
                FileBrowserView(server: server) { path in
                    inputPath = path
                }
            }
        }
    }
}

// MARK: - 文件浏览器

struct FileBrowserView: View {
    let server: ServerConfig
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentPath = "/"
    @State private var items: [FileItem] = []
    @State private var isLoading = false
    @State private var navigationStack: [String] = ["/"]

    private let client: APIClient

    init(server: ServerConfig, onPick: @escaping (String) -> Void) {
        self.server = server
        self.onPick = onPick
        self.client = APIClient.shared(for: server)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else {
                    List(items) { item in
                        Button {
                            if item.isDir {
                                navigationStack.append(item.path)
                                Task { await loadDir(item.path) }
                            } else {
                                onPick(item.path)
                                dismiss()
                            }
                        } label: {
                            HStack {
                                Image(systemName: item.isDir ? "folder" : "doc")
                                    .foregroundStyle(item.isDir ? .blue : .secondary)
                                Text(item.name)
                                Spacer()
                                if !item.isDir {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tertiary)
                                        .font(.caption)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(currentPath == "/" ? L10n.t("根目录") : (currentPath as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                if navigationStack.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            navigationStack.removeLast()
                            currentPath = navigationStack.last ?? "/"
                            Task { await loadDir(currentPath) }
                        } label: {
                            Label(L10n.t("返回"), systemImage: "chevron.left")
                        }
                    }
                }
            }
        }
        .task { await loadDir("/") }
    }

    private func loadDir(_ path: String) async {
        isLoading = true
        currentPath = path
        let req = FileSearchRequest(path: path, expand: true, page: 1, pageSize: 300, showHidden: true)
        do {
            let resp: FileSearchResponse = try await client.send(path: APIEndpoint.filesSearch.path, body: req, as: FileSearchResponse.self)
            items = (resp.items ?? []).sorted { a, b in
                if a.isDir != b.isDir { return a.isDir && !b.isDir }
                return a.name < b.name
            }
        } catch {
            items = []
        }
        isLoading = false
    }
}

// MARK: - 白名单 / 黑名单视图

struct Fail2banIPListView: View {
    let title: String
    let status: String
    @ObservedObject var vm: Fail2banViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var ipText = ""
    @State private var isSaving = false

    private var isWhitelist: Bool { status == "ignore" }

    /// 多行原文 → 非空行 IP 数组（保存时提交全量）
    private var ipLines: [String] {
        ipText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    OutlinedMultiLineField(
                        label: L10n.f("%@列表", isWhitelist ? L10n.t("白名单") : L10n.t("黑名单")),
                        prompt: "192.168.1.100",
                        text: $ipText)
                } footer: {
                    Text(L10n.t("每行一个 IP 或 IP 段"))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("保存")) {
                        Task {
                            isSaving = true
                            await vm.saveIPs(
                                operate: isWhitelist ? "ignore" : "banned",
                                ips: ipLines,
                                status: status
                            )
                            isSaving = false
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task {
                await vm.loadList(status: status)
                let ips = isWhitelist ? vm.whitelist : vm.blacklist
                ipText = ips.joined(separator: "\n")
            }
        }
    }
}

// MARK: - 完整配置编辑（push 进入；返回即取消）

struct Fail2banFullConfigView: View {
    let server: ServerConfig

    @State private var configText = ""
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var successMessage: String?
    /// 保存失败提示（保存前确认弹窗之后，失败必须有可见反馈）
    @State private var saveErrorMessage: String?
    /// 加载失败文案：编辑器不落地（防止把加载失败的空内容保存上去覆盖配置）
    @State private var loadErrorMessage: String?
    /// 保存前确认：直接改配置文件有风险（与 Web 端同款提示）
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
            } else if let loadError = loadErrorMessage {
                ContentUnavailableView {
                    Label(L10n.t("加载失败"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button(L10n.t("重试")) {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                CodeEditorArea(text: $configText)
            }
        }
        .navigationTitle(L10n.t("配置"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.t("保存")) {
                    showSaveConfirm = true
                }
                .disabled(isLoading || isSaving || loadErrorMessage != nil)
            }
        }
        .alert(L10n.t("Fail2ban 配置修改"), isPresented: $showSaveConfirm) {
            Button(L10n.t("取消"), role: .cancel) {}
            Button(L10n.t("确认"), role: .destructive) {
                Haptic.warning()
                Task { await save() }
            }
        } message: {
            Text(L10n.t("直接修改配置文件可能会导致服务不可用，请谨慎操作，是否继续？"))
        }
        .alert(L10n.t("提示"), isPresented: Binding(
            get: { saveErrorMessage != nil },
            set: { if !$0 { saveErrorMessage = nil } }
        )) {
            Button(L10n.t("好的"), role: .cancel) { saveErrorMessage = nil }
        } message: {
            Text(saveErrorMessage ?? "")
        }
        .localToast(message: $successMessage)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        do {
            configText = try await client.send(path: APIEndpoint.fail2banLoadConf.path, method: "GET", as: String.self)
            loadErrorMessage = nil
        } catch {
            loadErrorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func save() async {
        isSaving = true
        let req = Fail2banConfRequest(file: configText)
        do {
            let _: EmptyResponse = try await client.send(path: APIEndpoint.fail2banUpdateByConf.path, body: req, as: EmptyResponse.self)
            successMessage = L10n.t("配置已保存")
        } catch {
            saveErrorMessage = L10n.f("保存失败：%@", error.localizedDescription)
        }
        isSaving = false
    }
}
