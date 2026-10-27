//
//  AppStoreTab.swift
//  1PanelClient
//
//  应用商店：搜索应用、查看详情、安装应用、忽略升级
//

import SwiftUI
import Combine

struct AppStoreTab: View {
    @ObservedObject var manager: ServerManager
    @StateObject private var vm: AppStoreViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var showMenu = false
    /// 同步本地任务的进度页（taskID 非空时 push TaskProgressView）
    @State private var syncTaskID: String?


    init(manager: ServerManager) {
        self.manager = manager
        let server = manager.current ?? ServerConfig(name: "", baseURL: "", apiKey: "")
        _vm = StateObject(wrappedValue: PageVMStore.shared.vm(
            key: PageVMStore.pageKey("appStore", server: server)) {
            AppStoreViewModel(server: server)
        })
    }

    var body: some View {
        storeRootContent
        .task { await PageVMStore.shared.autoRefresh(vm: vm) { await vm.refresh() } }
    }

    /// 列表根内容（不含 NavigationStack/task），供外层复用
    var storeRootContent: some View {
        VStack(spacing: 0) {
            // 类别筛选条放在分支外常驻：选中类别无应用时仍能切回「全部」（空 key 无法筛选，剔除）
            if !vm.tags.isEmpty {
                ChipsFilterBar(
                    items: vm.tags
                        .filter { !($0.key ?? "").isEmpty }
                        .map { .init(id: $0.key ?? "", title: $0.displayName) },
                    allID: "",
                    selectedID: $vm.selectedTagKey
                )
            }

            if vm.isLoading && vm.apps.isEmpty {
                LoadingStateView()
            } else if let err = vm.errorMessage, !err.isEmpty, vm.apps.isEmpty {
                LoadErrorStateView(message: err) {
                    Task { await vm.refresh() }
                }
            } else if vm.apps.isEmpty {
                if !vm.selectedTagKey.isEmpty && searchText.isEmpty {
                    ContentUnavailableView(
                        L10n.t("该类别暂无应用"),
                        systemImage: "square.grid.2x2"
                    )
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            } else {
                appList
            }
        }
        .searchIconMode(
            text: $searchText,
            isSearching: $isSearching,
            title: L10n.t("应用商店"),
            prompt: L10n.t("搜索应用商店")
        )
        .toolbar {
            // 同步菜单：仅非搜索态显示
            if !isSearching {
                ToolbarItem(placement: .topBarTrailing) {
                    EllipsisMenuButton(isLoading: vm.isSyncing) {
                        withAnimation(Motion.fast) { showMenu.toggle() }
                    }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if showMenu {
                EllipsisMenuPopup(entries: [
                    .action(title: L10n.t("更新远程"), icon: "arrow.trianglehead.2.clockwise.rotate.90", isDisabled: vm.isSyncing) {
                        Task { await vm.syncRemote() }
                    },
                    .action(title: L10n.t("同步本地"), icon: "arrow.trianglehead.2.clockwise.rotate.90", isDisabled: vm.isSyncing) {
                        Task {
                            if let taskID = await vm.syncLocal() {
                                syncTaskID = taskID
                            }
                        }
                    },
                ]) {
                    withAnimation(Motion.fast) { showMenu = false }
                }
            }
        }
        .toastOverlay(message: $vm.toastMessage)
        .navigationDestination(isPresented: Binding(
            get: { syncTaskID != nil },
            set: { if !$0 { syncTaskID = nil } }
        )) {
            if let taskID = syncTaskID {
                TaskProgressView(taskID: taskID, title: L10n.t("同步本地应用")) { isDone in
                    Task { await vm.refresh() }
                    if isDone {
                        syncTaskID = nil
                        return true
                    }
                    return false
                }
            }
        }
        .onChange(of: searchText) { _, newValue in
            Task { await vm.search(query: newValue) }
        }
        .onChange(of: vm.selectedTagKey) { _, _ in
            // 切换类别：沿用当前搜索词重查
            Task { await vm.search(query: searchText) }
        }
        .alert(L10n.t("提示"), isPresented: $vm.showAlert) {
            Button(L10n.t("好的"), role: .cancel) {}
        } message: {
            Text(vm.alertMessage)
        }
    }

    private var appList: some View {
        List {
            // 推荐区
            let recommended = vm.apps.filter { ($0.recommend ?? 0) > 0 }
            if !recommended.isEmpty {
                Section {
                    ForEach(recommended) { app in
                        NavigationLink {
                            AppStoreDetailView(appKey: app.key ?? "", vm: vm)
                        } label: {
                            AppStoreRow(app: app, highlightRecommend: true)
                        }
                    }
                } header: {
                    Label(L10n.t("推荐"), systemImage: "star.fill")
                }
            }

            // 全部应用
            Section {
                ForEach(vm.apps.filter { ($0.recommend ?? 0) == 0 }) { app in
                    NavigationLink {
                        AppStoreDetailView(appKey: app.key ?? "", vm: vm)
                    } label: {
                        AppStoreRow(app: app, highlightRecommend: false)
                    }
                }
            } header: {
                Label(L10n.t("全部应用"), systemImage: "square.grid.2x2")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await vm.refresh()
        }
    }
}

// MARK: - 应用商店详情页

struct AppStoreDetailView: View {
    let appKey: String
    @ObservedObject var vm: AppStoreViewModel
    @EnvironmentObject private var safari: InAppSafariPresenter
    @State private var detail: AppStoreDetail?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                LoadingStateView()
            } else if let detail {
                detailContent(detail)
            } else {
                ContentUnavailableView(L10n.t("加载失败"), systemImage: "exclamationmark.triangle.fill")
            }
        }
        .navigationTitle(detail?.name ?? L10n.t("应用详情"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let d = detail, d.installed != true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("安装")) {
                        vm.showInstallSheet(for: d)
                    }
                    .bold()
                }
            }
        }
        .task { await loadDetail() }
    }

    @ViewBuilder
    private func detailContent(_ detail: AppStoreDetail) -> some View {
        List {
            // 概览
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        AppIconView(
                            appID: nil,
                            baseURL: ServerManager.shared.current?.baseURL ?? "",
                            appKey: detail.key,
                            fallbackIcon: "app.dashed",
                            fallbackColor: .accentColor,
                            size: 56,
                            cornerRadius: Radius.medium
                        )
                        VStack(alignment: .leading) {
                            Text(detail.name ?? "")
                                .font(.title3.bold())
                            Text(detail.type ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if detail.installed == true {
                            StatusBadge(text: L10n.t("已安装"), color: .statusRunning)
                        }
                    }

                    if let desc = detail.shortDescZh ?? detail.shortDescEn, !desc.isEmpty {
                        Text(desc)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            // 最新版本
            if let latest = detail.latestVersion, !latest.isEmpty {
                Section(L10n.t("最新版本")) {
                    HStack {
                        Image(systemName: "tag")
                            .foregroundStyle(.tint)
                        Text(latest)
                            .font(.subheadline.monospaced())
                    }
                }
            }

            // 相关链接（应用页面固定展示，其余链接存在才显示）
            Section(L10n.t("相关链接")) {
                if let url = URL(string: "https://apps.fit2cloud.com/1panel/\(appKey)") {
                    Button {
                        safari.open(url)
                    } label: {
                        Label(L10n.t("应用页面"), systemImage: "arrow.up.right.square")
                    }
                }
                if let website = detail.website, let url = URL(string: website) {
                    Button {
                        safari.open(url)
                    } label: {
                        Label(L10n.t("官方网站"), systemImage: "globe")
                    }
                }
                if let doc = detail.document, let url = URL(string: doc) {
                    Button {
                        safari.open(url)
                    } label: {
                        Label(L10n.t("文档"), systemImage: "book")
                    }
                }
                if let github = detail.github, let url = URL(string: github) {
                    Button {
                        safari.open(url)
                    } label: {
                        Label(L10n.t("GitHub"), systemImage: "network")
                    }
                }
            }

            // 描述
            if let readme = detail.readMe, !readme.isEmpty {
                Section(L10n.t("介绍")) {
                    Text(readme)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            // 标签
            if let tags = detail.tags, !tags.isEmpty {
                Section(L10n.t("标签")) {
                    FlowingTags(tags: tags.compactMap { $0.name })
                }
            }
        }
        .navigationDestination(isPresented: $vm.showInstall) {
            if let installDetail = vm.installDetail {
                AppInstallView(detail: installDetail, vm: vm)
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        do {
            let path = APIEndpoint.appsStoreDetail.path.replacingOccurrences(of: ":key", with: appKey)
            let resp: AppStoreDetail = try await vm.client.send(
                path: path, method: "GET", as: AppStoreDetail.self
            )
            self.detail = resp
        } catch {
            self.detail = nil
        }
        isLoading = false
    }
}

// MARK: - 安装页（参数表单）

struct AppInstallView: View {
    let detail: AppStoreDetail
    @ObservedObject var vm: AppStoreViewModel
    @Environment(\.dismiss) private var dismiss

    // 基础
    @State private var installName = ""
    @State private var selectedVersion = ""
    @State private var loadError: String?
    @State private var appDetail: AppDetail?
    @State private var isLoadingDetail = true
    @State private var paramValues: [String: String] = [:]
    /// 向导分页：0 基础（名称/版本）1 应用参数 2 高级设置（默认收起）
    @State private var installPage = 0
    private let installPageNames = [L10n.t("基础"), L10n.t("参数"), L10n.t("高级")]
    private let installTotalPages = 3

    // 高级设置（默认值参考抓包日志；向导第 3 页默认收起）
    @State private var advancedEnabled = false
    @State private var containerName = ""
    @State private var allowPort = true
    @State private var specifyIP = ""
    @State private var restartPolicy = "always"
    @State private var cpuQuota = 0
    @State private var memoryLimit = 0
    /// 内存单位（K/M/G，随请求提交）
    @State private var memoryUnit = "M"
    @State private var pullImage = true
    @State private var editCompose = false
    @State private var customCompose = ""
    /// 默认编排原文（「已修改」判定基线）
    @State private var composeOrigin = ""
    @State private var showComposeEditor = false

    /// Compose 入口行摘要：已修改/未修改 · 行数
    private var composeSummary: String {
        let modified = customCompose != composeOrigin
        let lines = customCompose.split(whereSeparator: \.isNewline).count
        return L10n.f("%@ · %ld 行",
                      modified ? L10n.t("已修改") : L10n.t("未修改"), lines)
    }

    // 安装结果（进度视图）；成功路径走任务进度页 + installCompleted 通知，
    // 此 alert 仅承载提交失败
    @State private var showProgress = false
    @State private var installTaskID = ""
    @State private var showResultAlert = false
    @State private var resultMessage = ""

    private let restartPolicies = ["no", "always", "on-failure", "unless-stopped"]

    /// CPU 核心数 String ↔ Int（描边框接收 String；非法输入回落 0，0 = 不限制）
    private var cpuQuotaText: Binding<String> {
        Binding<String>(get: { String(cpuQuota) }, set: { cpuQuota = Int($0) ?? 0 })
    }

    /// 内存限制 String ↔ Int（数值为整数，单位随「内存单位」菜单提交；非法输入回落 0，0 = 不限制）
    private var memoryLimitText: Binding<String> {
        Binding<String>(get: { String(memoryLimit) }, set: { memoryLimit = Int($0) ?? 0 })
    }

    var body: some View {
        Group {
            if isLoadingDetail {
                LoadingStateView()
            } else if let appDetail {
                installForm(appDetail)
            } else {
                ContentUnavailableView {
                    Label(L10n.t("无法加载安装参数"), systemImage: "exclamationmark.triangle.fill")
                } description: {
                    Text(loadError ?? L10n.t("请稍后重试，或尝试其他版本"))
                } actions: {
                    Button(L10n.t("重试")) {
                        Task { await loadDetail() }
                    }
                }
            }
        }
        .navigationTitle(L10n.f("安装 %@", detail.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showComposeEditor) {
            FullscreenTextEditorSheet(title: "docker-compose.yml",
                                      text: $customCompose, monospaced: true)
        }
        .task { await loadDetail() }
        .navigationDestination(isPresented: $showProgress) {
            TaskProgressView(
                taskID: installTaskID,
                title: L10n.f("安装 %@", detail.name ?? ""),
                onComplete: { isDone in
                    if isDone {
                        // 通知 AppsTab 延时关闭商店并刷新列表
                        NotificationCenter.default.post(name: .installCompleted, object: nil)
                    }
                    // 完成与「后台运行」都收安装表单：留在表单可再次点安装产生重复任务
                    // 分步收栈（同网站/WAF 安装流程）：进度页由 TaskProgressView
                    // 自行 dismiss，这里稍后收安装表单，AppsTab 最后收商店页——
                    // 多层 isPresented 目标同帧拆除会触发
                    // NavigationRequestObserver「每帧多次更新」警告
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        vm.showInstall = false
                    }
                    // false：进度页统一由 TaskProgressView 自行 dismiss（含「后台运行」）
                    return false
                }
            )
        }
        .alert(L10n.t("提示"), isPresented: $showResultAlert) {
            Button(L10n.t("好的"), role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
    }

    @ViewBuilder
    private func installForm(_ appDetail: AppDetail) -> some View {
        VStack(spacing: 0) {
            // 步骤指示：标题下方横贯（段线 + 页名居中）
            HStack(spacing: 10) {
                ForEach(0..<installTotalPages, id: \.self) { i in
                    VStack(spacing: 4) {
                        Capsule()
                            .fill(i <= installPage ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(height: 4)
                            .frame(maxWidth: .infinity)
                        Text(installPageNames[i])
                            .font(.caption2.weight(i == installPage ? .bold : .regular))
                            .foregroundStyle(i <= installPage ? Color.accentColor : .secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 6)
            .animation(.easeInOut(duration: 0.22), value: installPage)
        .modifier(WizardDiscardGuard(page: installPage))

            Form {
                Group {
                    switch installPage {
                    case 0: basicPage(appDetail)
                    case 1: paramsPage(appDetail)
                    default: advancedPage(appDetail)
                    }
                }
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)))
            }
        }
        // 底部固定导航：不随内容滚动
        .safeAreaInset(edge: .bottom, spacing: 0) {
            installBottomBar
        }
        .animation(.easeInOut(duration: 0.22), value: installPage)
    }

    // MARK: 第 1 页 基础：名称 / 版本

    private func basicPage(_ appDetail: AppDetail) -> some View {
        Group {
            Section {
                OutlinedTextField(label: L10n.t("名称"), prompt: detail.key ?? "app",
                                  text: $installName)
            } footer: {
                Text(L10n.t("名称只能包含小写字母、数字和连字符"))
            }
            if let versions = detail.versions, !versions.isEmpty {
                Section {
                    OutlinedPicker(label: L10n.t("版本"), options: versions,
                                   selection: $selectedVersion)
                        .onChange(of: selectedVersion) { _, newValue in
                            Task { await loadDetailForVersion(newValue) }
                        }
                }
            }
        }
    }

    // MARK: 第 2 页 参数：动态表单

    private func paramsPage(_ appDetail: AppDetail) -> some View {
        let fields = appDetail.params?.formFields ?? []
        return Group {
            if fields.isEmpty {
                Section {
                    Text(L10n.t("该应用无可配置参数，可直接进入下一步"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                        if let envKey = field.envKey {
                            // service 类型字段由系统自动填充（DB_HOST 等），不展示给用户
                            if (field.type ?? "text") == "service" {
                                EmptyView()
                            } else if (field.type ?? "text") == "apps" {
                                ParamFieldRow(
                                    field: field,
                                    value: Binding(
                                        get: { paramValues[envKey] ?? "" },
                                        set: { newValue in
                                            paramValues[envKey] = newValue
                                            // 数据库类型变更时自动获取可用服务并填充子字段
                                            Task { await fetchDbServices(dbType: newValue, childEnvKey: field.child?.envKey) }
                                        }
                                    )
                                )
                            } else {
                                ParamFieldRow(
                                    field: field,
                                    value: Binding(
                                        get: { paramValues[envKey] ?? "" },
                                        set: { paramValues[envKey] = $0 }
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 第 3 页 高级设置（默认收起）

    private func advancedPage(_ appDetail: AppDetail) -> some View {
        Group {
            Section {
                Toggle(L10n.t("高级设置"), isOn: $advancedEnabled)
            } footer: {
                Text(L10n.t("容器名、资源限制、重启规则等进阶项"))
            }

            if advancedEnabled {
                Section(L10n.t("容器")) {
                    OutlinedTextField(label: L10n.t("容器名称"), prompt: L10n.t("留空则自动生成"),
                                      text: $containerName)
                    Toggle(L10n.t("端口外部访问"), isOn: $allowPort)
                    if allowPort {
                        OutlinedTextField(label: L10n.t("绑定主机 IP"), prompt: L10n.t("留空则全部 IP"),
                                          text: $specifyIP, keyboardType: .decimalPad)
                    }
                    OutlinedPicker(label: L10n.t("重启规则"), options: restartPolicies,
                                   selection: $restartPolicy)
                }

                Section {
                    OutlinedUnitField(label: L10n.t("CPU核心数"), unit: L10n.t("核"),
                                      text: cpuQuotaText, range: 0...1024)
                    OutlinedUnitField(label: L10n.t("内存"), unit: "",
                                      text: memoryLimitText, range: 0...9_999_999)
                    OutlinedPicker(label: L10n.t("内存单位"), options: ["K", "M", "G"],
                                   selection: $memoryUnit,
                                   optionLabels: ["K": "KB", "M": "MB", "G": "GB"])
                } footer: {
                    Text(L10n.t("填 0 表示不限制"))
                }

                Section(L10n.t("镜像与编排")) {
                    Toggle(L10n.t("拉取镜像"), isOn: $pullImage)
                    Toggle(L10n.t("编辑 docker-compose.yml"), isOn: $editCompose)
                        .onChange(of: editCompose) { _, isOn in
                            if isOn && customCompose.isEmpty {
                                customCompose = appDetail.dockerCompose ?? ""
                                composeOrigin = customCompose
                            }
                        }
                }

                // 开关只管「是否自定义」；内容编辑走入口行 → 全屏编辑器
                //（内嵌全文会推走其余参数，且表单滚动与编辑器滚动双层嵌套）
                if editCompose {
                    Section {
                        Button {
                            showComposeEditor = true
                        } label: {
                            // plain 样式命中区只有文字部分，补全行矩形命中
                            HStack {
                                Text(L10n.t("docker-compose.yml"))
                                Spacer()
                                Text(composeSummary)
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
                    } footer: {
                        Text(L10n.t("编辑后将使用自定义内容覆盖默认编排文件"))
                    }
                }
            }
        }
    }

    // MARK: 底部固定导航

    private var installBottomBar: some View {
        let isLast = installPage == installTotalPages - 1
        return HStack(spacing: 12) {
            if installPage > 0 {
                Button(L10n.t("返回")) {
                    withAnimation { installPage -= 1 }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.secondary.opacity(0.4))
                )
            }
            Button {
                if isLast {
                    Task { await performInstall() }
                } else {
                    withAnimation { installPage += 1 }
                }
            } label: {
                if vm.isInstalling {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    Text(isLast ? L10n.t("安装") : L10n.t("下一步"))
                        .bold()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(installName.isEmpty || vm.isInstalling)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func loadDetail() async {
        isLoadingDetail = true
        loadError = nil
        // 名称默认为应用 key
        if installName.isEmpty { installName = detail.key ?? "" }
        // 版本默认为最新版
        if selectedVersion.isEmpty { selectedVersion = detail.latestVersion ?? "" }
        await loadDetailForVersion(selectedVersion)
        // 加载应用设置，用其 InstallAllowPort 作为「端口外部访问」默认值
        await vm.loadAppStoreConfig()
        allowPort = vm.appStoreConfig?.isInstallAllowPort ?? true
        isLoadingDetail = false
    }

    private func loadDetailForVersion(_ version: String) async {
        guard !version.isEmpty else {
            loadError = L10n.t("未找到可用版本")
            return
        }
        // type=app 用于安装新应用（通过 doc/1panel_install_new_app.py 验证）
        let path = APIEndpoint.appsDetailApp.path
            .replacingOccurrences(of: ":id", with: String(detail.id))
            .replacingOccurrences(of: ":version", with: version)
        do {
            let resp: AppDetail = try await vm.client.send(
                path: path, method: "GET", as: AppDetail.self
            )
            self.appDetail = resp
            if let fields = resp.params?.formFields {
                for f in fields {
                    if let key = f.envKey, let def = f.default {
                        // random=true 的字段在表单加载时即生成「默认值_6位随机」并回填可见
                        // （对齐网页端：真实值所见即所得；原先提交时静默拼接会导致
                        // 眼睛看到的密码与实际创建的不一致）
                        paramValues[key] = f.random == true
                            ? def.stringValue + "_" + randomSuffix()
                            : def.stringValue
                    }
                }
                // 对 apps 类型字段（数据库服务选择），自动获取服务并填充子字段
                for f in fields where (f.type ?? "") == "apps" {
                    if let key = f.envKey, let defaultVal = paramValues[key], !defaultVal.isEmpty {
                        await fetchDbServices(dbType: defaultVal, childEnvKey: f.child?.envKey)
                    }
                }
            }
            // 初始化自定义 compose 为默认值（同时记录未修改基线，防开关一开误报已修改）
            if customCompose.isEmpty {
                customCompose = resp.dockerCompose ?? ""
                composeOrigin = customCompose
            }
        } catch let err as APIError {
            loadError = err.errorDescription ?? L10n.t("服务器返回错误，该应用可能尚未同步安装文件")
            self.appDetail = nil
        } catch {
            loadError = error.localizedDescription
            self.appDetail = nil
        }
    }

    /// 获取数据库服务列表并自动填充子字段（如 PANEL_DB_HOST）
    private func fetchDbServices(dbType: String, childEnvKey: String?) async {
        guard !dbType.isEmpty, let childKey = childEnvKey else { return }
        let path = APIEndpoint.appsServices.path.replacingOccurrences(of: ":type", with: dbType)
        do {
            let services: [AppServiceItem] = try await vm.client.send(
                path: path, method: "GET", as: [AppServiceItem].self
            )
            // 自动选择第一个运行中的服务
            let selected = services.first(where: { ($0.status ?? "").lowercased() == "running" }) ?? services.first
            if let svc = selected {
                paramValues[childKey] = svc.value ?? svc.label ?? ""
            }
        } catch {
            // 静默忽略，不影响表单加载
        }
    }

    private func performInstall() async {
        guard let appDetail = appDetail else { return }

        // 判断是否为数据库关联应用（包含 type=apps 字段）
        let hasDbField = (appDetail.params?.formFields ?? []).contains { ($0.type ?? "") == "apps" }

        // random=true 的字段已在表单加载时生成「默认值_随机后缀」并回填可见，
        // 提交按表单值原样发送（对齐网页端；不再提交时二次拼接避免双重后缀）

        // 构建 params：保留原始类型（number → Int，text → String）
        var params: [String: AnyCodableValue] = [:]
        for (k, v) in paramValues {
            if let intVal = Int(v) {
                params[k] = .int(intVal)
            } else {
                params[k] = .string(v)
            }
        }
        // 数据库关联应用的 format/collation（网页端始终携带）
        let dbFormat = hasDbField ? "utf8mb4" : ""
        if !params.keys.contains(where: { $0 == "format" }) {
            params["format"] = .string(dbFormat)
        }
        if !params.keys.contains(where: { $0 == "collation" }) {
            params["collation"] = .string("")
        }

        let compose = editCompose ? customCompose : (appDetail.dockerCompose ?? "")
        let taskID = UUID().uuidString
        let req = AppInstallCreateRequest(
            appDetailId: appDetail.id,
            params: params,
            name: installName,
            advanced: advancedEnabled,
            cpuQuota: cpuQuota,
            memoryLimit: memoryLimit,
            memoryUnit: memoryUnit,
            containerName: containerName,
            allowPort: allowPort,
            editCompose: editCompose,
            dockerCompose: compose,
            version: selectedVersion.isEmpty ? (detail.latestVersion ?? "") : selectedVersion,
            appID: "",
            pullImage: pullImage,
            taskID: taskID,
            gpuConfig: false,
            specifyIP: specifyIP,
            format: dbFormat,
            collation: "",
            restartPolicy: restartPolicy,
            pushNode: false,
            nodes: []
        )

        vm.isInstalling = true
        defer { vm.isInstalling = false }

        do {
            let _: EmptyResponse = try await vm.client.send(
                path: APIEndpoint.appsInstall.path,
                body: req,
                as: EmptyResponse.self
            )
            // 跳转到进度视图
            installTaskID = taskID
            showProgress = true
        } catch let err as APIError {
            resultMessage = L10n.f("安装失败：%@", err.errorDescription ?? L10n.t("未知错误"))
            showResultAlert = true
        } catch {
            resultMessage = L10n.f("安装失败：%@", error.localizedDescription)
            showResultAlert = true
        }
    }

    /// 生成 6 位随机后缀（字母+数字，与网页端行为一致）
    private func randomSuffix() -> String {
        let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        return String((0..<6).compactMap { _ in chars.randomElement() })
    }
}

// MARK: - 参数表单字段行（描边包裹式）

/// 应用安装参数行：文本/数字/密码/选择统一为描边包裹样式（见 OutlinedField）
struct ParamFieldRow: View {
    let field: AppFormField
    @Binding var value: String

    /// 选项值 → 显示名（select/apps 的显示名与值分离；服务端数据可能重复，后者覆盖）
    private var optionLabels: [String: String] {
        (field.values ?? []).reduce(into: [:]) { map, item in
            map[item.actualValue] = item.displayLabel
        }
    }

    var body: some View {
        switch field.type ?? "text" {
        case "number":
            OutlinedTextField(label: field.displayLabel, text: $value,
                              keyboardType: .numberPad)
        case "password":
            OutlinedPasswordField(label: field.displayLabel, text: $value)
        case "select", "apps":
            OutlinedPicker(label: field.displayLabel,
                           options: (field.values ?? []).map(\.actualValue),
                           selection: $value,
                           optionLabels: optionLabels)
        default:
            OutlinedTextField(label: field.displayLabel, text: $value)
        }
    }
}

// MARK: - 应用商店列表行

struct AppStoreRow: View {
    let app: AppStoreApp
    var highlightRecommend: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(
                appID: nil,
                baseURL: ServerManager.shared.current?.baseURL ?? "",
                appKey: app.key,
                fallbackIcon: app.typeIcon,
                fallbackColor: .blue,
                size: 44,
                cornerRadius: 10
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.name ?? "")
                        .font(.body.bold())
                    if highlightRecommend {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }

                if let desc = app.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    StatusBadge(text: app.typeDisplayName, color: .blue, backgroundOpacity: 0.1)

                    if app.installed == true {
                        StatusBadge(text: L10n.t("已安装"), color: .statusRunning)
                    }
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 流式标签布局

struct FlowingTags: View {
    let tags: [String]

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                StatusBadge(text: tag, color: .secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var width: CGFloat = 0
        var height: CGFloat = 0
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if lineWidth + size.width > maxWidth {
                width = max(width, lineWidth)
                height += lineHeight + spacing
                lineWidth = size.width + spacing
                lineHeight = size.height
            } else {
                lineWidth += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
        }
        width = max(width, lineWidth)
        height += lineHeight
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = bounds.minX
        var y: CGFloat = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.minX + maxWidth {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - ViewModel

@MainActor
final class AppStoreViewModel: ObservableObject {
    @Published var apps: [AppStoreApp] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    // 类别筛选（GET /api/v2/apps/tags，筛选传 key）
    @Published var tags: [AppTagInfo] = []
    /// 当前筛选类别（空串 = 全部）
    @Published var selectedTagKey = ""

    // 安装相关
    @Published var showInstall = false
    @Published var installDetail: AppStoreDetail?
    @Published var isInstalling = false
    @Published var installSuccess = false

    // 同步
    @Published var isSyncing = false

    // 应用商店设置（安装时读取 allowPort 默认值）
    @Published var appStoreConfig: AppStoreConfig?

    // 提示
    @Published var showAlert = false
    @Published var alertMessage = ""
    /// 轻提示（短暂显示后自动消失，如远程同步完成）
    @Published var toastMessage: String?
    private var toastTask: Task<Void, Never>?

    let client: APIClient

    init(server: ServerConfig) {
        self.client = APIClient.shared(for: server)
    }

    func refresh() async {
        async let list: () = search(query: "")
        async let tagList: () = loadTags()
        _ = await (list, tagList)
    }

    /// 加载应用类别（筛选条数据源；失败静默，筛选条不展示）
    func loadTags() async {
        guard tags.isEmpty else { return }
        do {
            tags = try await client.send(
                path: APIEndpoint.appsTags.path,
                method: APIEndpoint.appsTags.method,
                as: [AppTagInfo].self
            )
        } catch {
            guard !APIError.isCancellation(error) else { return }
            tags = []
        }
    }

    func search(query: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let req = AppSearchRequest(
            name: query, page: 1, pageSize: 200,
            recommend: false, resource: "", showCurrentArch: false,
            tags: selectedTagKey.isEmpty ? [] : [selectedTagKey],
            type: ""
        )
        do {
            let resp: AppSearchResponse = try await client.send(
                path: APIEndpoint.appsStoreSearch.path,
                body: req,
                as: AppSearchResponse.self
            )
            self.apps = resp.items ?? []
        } catch let err as APIError {
            self.errorMessage = err.errorDescription
            self.apps = []
        } catch {
            self.errorMessage = error.localizedDescription
            self.apps = []
        }
    }

    func showInstallSheet(for detail: AppStoreDetail) {
        installDetail = detail
        installSuccess = false
        showInstall = true
    }

    // MARK: - 应用商店设置（安装时读取 allowPort 默认值）

    /// 加载应用商店设置（GET /api/v2/core/settings/apps/store/config）
    func loadAppStoreConfig() async {
        do {
            let resp: AppStoreConfig = try await client.send(
                path: APIEndpoint.appStoreSettingConfig.path,
                method: APIEndpoint.appStoreSettingConfig.method,
                as: AppStoreConfig.self
            )
            self.appStoreConfig = resp
        } catch {
            // 静默失败：加载设置失败不应阻塞安装流程，沿用表单默认值
        }
    }

    func installApp(req: AppInstallCreateRequest) async {
        isInstalling = true
        installSuccess = false
        defer { isInstalling = false }

        do {
            let _: EmptyResponse = try await client.send(
                path: APIEndpoint.appsInstall.path,
                body: req,
                as: EmptyResponse.self
            )
            installSuccess = true
            showToast(L10n.t("安装请求已提交，应用正在后台部署中…"))
        } catch let err as APIError {
            showAlert(message: L10n.f("安装失败：%@", err.errorDescription ?? L10n.t("未知错误")))
        } catch {
            showAlert(message: L10n.f("安装失败：%@", error.localizedDescription))
        }
    }

    // MARK: - 同步应用商店

    /// 更新远程应用（从远程商店拉取最新应用列表到本地）。
    /// 服务端立即受理且不产生可轮询的任务进度：提交成功即 toast 轻提示，不等待完成
    func syncRemote() async {
        isSyncing = true
        defer { isSyncing = false }

        do {
            let _: EmptyResponse = try await client.send(
                path: APIEndpoint.appsSyncRemote.path,
                body: ReqWithTaskID(taskID: UUID().uuidString),
                timeout: 120,  // 服务端外网拉远程商店列表，弱网可超默认超时
                as: EmptyResponse.self
            )
            showToast(L10n.t("远程应用同步已发起"))
        } catch let err as APIError {
            showAlert(message: L10n.f("同步失败：%@", err.errorDescription ?? L10n.t("未知错误")))
        } catch {
            showAlert(message: L10n.f("同步失败：%@", error.localizedDescription))
        }
    }

    /// 同步本地应用（将本地已安装应用状态同步到面板），返回任务 ID 供进度页轮询
    func syncLocal() async -> String? {
        isSyncing = true
        defer { isSyncing = false }

        let taskID = UUID().uuidString
        do {
            let _: EmptyResponse = try await client.send(
                path: APIEndpoint.appsSyncLocal.path,
                body: ReqWithTaskID(taskID: taskID),
                as: EmptyResponse.self
            )
            return taskID
        } catch let err as APIError {
            showAlert(message: L10n.f("同步失败：%@", err.errorDescription ?? L10n.t("未知错误")))
            return nil
        } catch {
            showAlert(message: L10n.f("同步失败：%@", error.localizedDescription))
            return nil
        }
    }

    // MARK: - 忽略升级

    func ignoreUpgrade(appID: Int, appDetailID: Int?, scope: String = "version") async {
        let req = AppIgnoreUpgradeRequest(
            appID: appID,
            scope: scope,
            appDetailID: scope == "version" ? appDetailID : nil
        )
        do {
            let _: EmptyResponse = try await client.send(
                path: APIEndpoint.appsInstalledIgnore.path,
                body: req,
                as: EmptyResponse.self
            )
            showToast(L10n.t("已忽略该版本升级"))
        } catch let err as APIError {
            showAlert(message: L10n.f("操作失败：%@", err.errorDescription ?? L10n.t("未知错误")))
        } catch {
            showAlert(message: L10n.f("操作失败：%@", error.localizedDescription))
        }
    }

    private func showAlert(message: String) {
        alertMessage = message
        showAlert = true
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { self?.toastMessage = nil }
        }
    }
}
