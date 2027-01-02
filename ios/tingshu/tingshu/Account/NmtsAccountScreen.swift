import SwiftUI
import UIKit

@MainActor
struct NmtsAccountEntry: View {
    var body: some View {
        NavigationLink { NmtsAccountScreen() } label: { Label("账户", systemImage: "person.crop.circle") }
            .accessibilityIdentifier("mine_account")
    }
}

@MainActor
struct NmtsAccountScreen: View {
    @State private var store = NmtsAccountStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            if !store.loaded {
                Section { ProgressView("正在确认账户状态…") }
            } else if store.verified, let user = store.user {
                NmtsAccountProfile(store: store, user: user)
            } else {
                NmtsAccountLogin(store: store)
            }
            if !store.message.isEmpty {
                Section { Text(store.message).foregroundStyle(store.isError ? Color.red : Color.primary)
                    .accessibilityIdentifier("account_message").accessibilityAddTraits(.updatesFrequently) }
            }
            Section {
                Button("刷新账户状态") { Task { await store.refresh() } }
                    .disabled(store.busy).accessibilityIdentifier("account_refresh")
            } footer: {
                Text("账户用于牛马听书的注册和登录。本机书架与收听记录仍按原有方式保存。")
            }
        }
        .navigationTitle("账户")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("account_screen")
        .task {
            await store.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard !Task.isCancelled else { return }
                if scenePhase == .active { await store.refresh() }
            }
        }
        .onChange(of: scenePhase) { _, next in
            if next == .active { Task { await store.refresh() } }
        }
        .onDisappear { store.clearCodes() }
    }
}

@MainActor
private struct NmtsAccountLogin: View {
    let store: NmtsAccountStore
    @State private var create = false
    @State private var name = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var code = ""
    @State private var setupKey = ""
    @State private var remember = true
    private var creating: Bool { create || store.needsSetup }

    var body: some View {
        Section {
            if !store.configured {
                Text("此版本尚未配置 NMTS 账号服务，请联系管理员。")
                    .accessibilityIdentifier("account_unconfigured")
            } else if store.needsSetup {
                Text("创建超级管理员").font(.headline)
                Text("首次使用需要管理员提供的一次性初始化密钥。").font(.footnote)
                SecureField("一次性初始化密钥", text: $setupKey).textContentType(.none)
                    .accessibilityIdentifier("account_setup_key")
            } else {
                Picker("账户操作", selection: $create) {
                    Text("登录").tag(false)
                    if store.mode != .closed { Text("注册").tag(true) }
                }.pickerStyle(.segmented).accessibilityIdentifier("account_action")
                if store.mode == .closed { Text("暂未开放新用户注册").font(.footnote) }
            }
            TextField("用户名", text: $name)
                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("account_name")
            NmtsAccountPasswordField(title: "密码", text: $password, fresh: creating, identifier: "account_password")
            if creating {
                NmtsAccountPasswordField(title: "确认密码", text: $confirmation, fresh: true, identifier: "account_confirm")
            }
            if create && !store.needsSetup && store.mode == .invite {
                TextField("邀请码", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .accessibilityIdentifier("account_invite")
            }
            Toggle("自动登录（最多 30 天）", isOn: $remember)
            Button(store.busy ? "正在处理…" : store.needsSetup ? "创建超级管理员" : create ? "注册并登录" : "登录") {
                Task {
                    if await store.authenticate(create: create, name: name, password: password, confirmation: confirmation,
                        code: code, setupKey: setupKey, remember: remember) {
                        password = ""; confirmation = ""; setupKey = ""; code = ""
                    }
                }
            }.accessibilityIdentifier("account_submit")
        } header: { Text(creating ? "创建账号" : "欢迎回来") }
        .disabled(store.busy || !store.configured)
        .onChange(of: store.mode) { _, mode in if mode == .closed { create = false } }
    }
}

@MainActor
private struct NmtsAccountPasswordField: View {
    let title: String
    @Binding var text: String
    let fresh: Bool
    let identifier: String
    @State private var visible = false
    var body: some View {
        HStack {
            Group { if visible { TextField(title, text: $text) } else { SecureField(title, text: $text) } }
                .textContentType(fresh ? .newPassword : .password)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
            Button { visible.toggle() } label: { Image(systemName: visible ? "eye.slash" : "eye") }
                .buttonStyle(.borderless).accessibilityLabel((visible ? "隐藏" : "显示") + title)
        }
    }
}

@MainActor
private struct NmtsAccountProfile: View {
    let store: NmtsAccountStore
    let user: NmtsAccountUser
    @State private var confirmLogout = false
    var body: some View {
        Section("已登录") {
            LabeledContent("用户名", value: user.name).accessibilityIdentifier("account_user")
            LabeledContent("身份", value: user.roleTitle)
            if let until = user.until { LabeledContent("有效期至", value: Date(timeIntervalSince1970: until / 1000).formatted(date: .numeric, time: .omitted)) }
            NavigationLink("修改密码") { NmtsAccountPasswordScreen(store: store) }
            NavigationLink("登录设备") { NmtsAccountDevicesScreen(store: store) }
            if user.canManage { NavigationLink("注册与邀请码管理") { NmtsAccountAdminScreen(store: store) } }
            Button("退出登录", role: .destructive) { confirmLogout = true }
                .accessibilityIdentifier("account_logout")
        }.disabled(store.busy)
        .confirmationDialog("退出当前账户？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { Task { await store.logout() } }
            Button("取消", role: .cancel) {}
        }
    }
}

@MainActor
private struct NmtsAccountPasswordScreen: View {
    let store: NmtsAccountStore
    @State private var previous = ""
    @State private var password = ""
    @State private var confirmation = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Section {
                NmtsAccountPasswordField(title: "当前密码", text: $previous, fresh: false, identifier: "account_previous")
                NmtsAccountPasswordField(title: "新密码", text: $password, fresh: true, identifier: "account_new_password")
                NmtsAccountPasswordField(title: "确认新密码", text: $confirmation, fresh: true, identifier: "account_new_confirm")
                Button("修改并重新登录") { Task {
                    if await store.changePassword(previous: previous, password: password, confirmation: confirmation) {
                        previous = ""; password = ""; confirmation = ""; dismiss()
                    }
                } }
            } footer: { Text("修改密码会退出此账户的所有设备。") }
            NmtsAccountMessage(store: store)
        }.disabled(store.busy).navigationTitle("修改密码")
        .onChange(of: store.user?.id) { _, id in if id == nil { dismiss() } }
    }
}

@MainActor
private struct NmtsAccountDevicesScreen: View {
    let store: NmtsAccountStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            ForEach(store.devices) { device in
                VStack(alignment: .leading, spacing: 6) {
                    Text(device.device + (device.current ? " · 当前设备" : ""))
                    Text("登录于 " + Date(timeIntervalSince1970: device.created / 1000).formatted()).font(.caption).foregroundStyle(.secondary)
                    if !device.current { Button("移除此设备", role: .destructive) { Task { await store.disconnect(device) } } }
                }
            }
            if store.devices.isEmpty && !store.busy { Text("没有可显示的设备，点击刷新重试") }
            Button("刷新设备") { Task { await store.loadDevices() } }
            NmtsAccountMessage(store: store)
        }.disabled(store.busy).navigationTitle("登录设备").task { await store.loadDevices() }
        .onChange(of: store.user?.id) { _, id in if id == nil { dismiss() } }
    }
}

@MainActor
private struct NmtsAccountAdminScreen: View {
    let store: NmtsAccountStore
    @State private var count = 1
    @State private var uses = 1
    @State private var days = 0
    @State private var ttl = 7
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Section("注册方式") {
                Picker("注册方式", selection: Binding(get: { store.mode }, set: { value in Task { await store.changeMode(value) } })) {
                    ForEach(NmtsAccountMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section {
                Stepper("生成数量：\(count)", value: $count, in: 1...50)
                Stepper("每码可用次数：\(uses)", value: $uses, in: 1...100)
                Stepper("邀请码有效天数：\(ttl)", value: $ttl, in: 1...3650)
                Stepper(days == 0 ? "账号期限：不限期" : "账号期限：\(days) 天", value: $days, in: 0...3650)
                Button("生成邀请码") { Task { await store.generateInvites(count: count, uses: uses, days: days, ttl: ttl) } }
            } header: { Text("邀请码") } footer: { Text("邀请码生成后只显示一次，请及时复制保存。") }
            if !store.codes.isEmpty {
                Section("新生成的邀请码") {
                    ForEach(store.codes, id: \.self) { Text($0).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                    Button("复制全部邀请码") { UIPasteboard.general.string = store.codes.joined(separator: "\n") }
                }
            }
            NmtsAccountMessage(store: store)
        }.disabled(store.busy).navigationTitle("注册与邀请码管理")
        .onDisappear { store.clearCodes() }
        .onChange(of: store.user?.id) { _, id in if id == nil { dismiss() } }
    }
}

@MainActor
private struct NmtsAccountMessage: View {
    let store: NmtsAccountStore
    var body: some View {
        if !store.message.isEmpty {
            Section { Text(store.message).foregroundStyle(store.isError ? Color.red : Color.primary) }
        }
    }
}
