import AppKit
import ServiceManagement
import SwiftUI

private struct Ink {
    let dark: Bool

    private func pair(_ night: Int, _ day: Int) -> Color {
        let rgb = dark ? night : day
        return Color(.sRGB, red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var surface: Color { pair(0x1D1B1C, 0xFFFEF9) }
    var row: Color { pair(0x2E2E2E, 0xF7F4ED) }
    var hover: Color { pair(0x393733, 0xF2F0E6) }
    var pressed: Color { pair(0x363433, 0xE4DFD7) }
    var rule: Color { pair(0x5E665B, 0xDAD4CB) }
    var primary: Color { pair(0xF8F4ED, 0x1D1B1C) }
    var secondary: Color { pair(0xE4DFD7, 0x363433) }
    var muted: Color { pair(0xBBB5AC, 0x5D655F) }
    var accent: Color { pair(0xC3B787, 0x806332) }
    var danger: Color { pair(0xF1908C, 0xAB372F) }
    var dangerSurface: Color { pair(0x3B3131, 0xF8EBE6) }
}

@MainActor
struct Panel: View {
    let model: MonitorModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied: ProbeRowID?
    @State private var copyTimer: Task<Void, Never>?
    @State private var loginStatus = SMAppService.Status.notRegistered
    @State private var loginFailure: String?

    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var refreshing: Bool {
        model.rows.values.contains { if case .loading = $0 { return true }; return false }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.statusText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.homepageError == nil ? ink.muted : ink.danger)
                Spacer()
                Button(action: model.refresh) {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !refreshing || reduceMotion)) { time in
                        let phase = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .rotationEffect(.degrees(refreshing && !reduceMotion ? phase * 360 : 0))
                    }
                    .frame(width: 26, height: 26)
                    .foregroundStyle(refreshing ? ink.accent : ink.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("刷新")
                .help("刷新")
            }
            .padding(EdgeInsets(top: 4, leading: 8, bottom: 6, trailing: 4))

            if let error = model.homepageError {
                banner(error, error: true).padding(.bottom, 6)
            }
            VStack(spacing: 6) {
                ForEach(ProbeRowID.allCases, id: \.self) { id in
                    let state = model.rows[id] ?? .empty
                    ResultRow(id: id, state: state, ink: ink, copied: copied == id) { copy(id) }
                        .onChange(of: state) { if copied == id { clearCopy() } }
                }
            }
            HStack(spacing: 8) {
                Toggle("登录时启动", isOn: Binding(get: { loginStatus == .enabled }, set: { updateLogin($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.mini)
                    .tint(ink.accent)
                Button("登录时启动") { updateLogin(loginStatus != .enabled) }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
            }
            .font(.system(size: 12))
            .foregroundStyle(ink.muted)
            .padding(EdgeInsets(top: 10, leading: 6, bottom: 2, trailing: 4))
            if let failure = loginFailure {
                banner(failure, error: true).padding(.top, 6)
            }
            if loginStatus == .requiresApproval {
                banner("请前往「系统设置 → 通用 → 登录项」允许 IProg 登录时启动。", error: false)
                    .padding(.top, 6)
            }
        }
        .padding(6)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(ink.surface)
        .onChange(of: model.openCount, initial: true) {
            loginStatus = SMAppService.mainApp.status
            loginFailure = nil
            clearCopy()
        }
        .onDisappear { clearCopy() }
    }

    private func banner(_ message: String, error: Bool) -> some View {
        Text(verbatim: message)
            .font(.system(size: error ? 12 : 11))
            .foregroundStyle(error ? ink.danger : ink.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(error ? ink.dangerSurface : ink.row, in: RoundedRectangle(cornerRadius: 8))
    }

    private func updateLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginFailure = nil
        defer { loginStatus = service.status }
        do {
            if enabled {
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    try service.register()
                }
            } else {
                try service.unregister()
            }
        } catch {
            loginFailure = "登录项更新失败：\(error.localizedDescription)"
        }
    }

    private func clearCopy() {
        copyTimer?.cancel()
        copyTimer = nil
        copied = nil
    }

    private func copy(_ id: ProbeRowID) {
        guard case let .success(ip, _) = model.rows[id] else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(ip, forType: .string) else { return }
        clearCopy()
        copied = id
        copyTimer = Task {
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            copied = nil
            copyTimer = nil
        }
    }
}

private struct ResultRow: View {
    let id: ProbeRowID
    let state: RowState
    let ink: Ink
    let copied: Bool
    let copy: () -> Void
    @State private var hovered = false

    private var title: String {
        switch id {
        case .domestic: "从国内测试"
        case .overseas: "从国外测试"
        case .google: "从谷歌测试"
        }
    }

    private var success: Bool { if case .success = state { return true }; return false }
    private var location: String {
        switch state {
        case let .success(_, location), let .loading(_, location): location
        default: ""
        }
    }

    private var rule: Color {
        if case .failure = state { return ink.danger }
        guard success else { return .clear }
        return hovered || copied ? ink.accent : ink.rule
    }

    private var stale: Bool { if case .loading(.some, _) = state { return true }; return false }

    var body: some View {
        Button(action: copy) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(title).fontWeight(.medium).fixedSize().foregroundStyle(ink.muted)
                    Spacer(minLength: 0)
                    Text(copied && success ? "已复制" : location)
                        .foregroundStyle(copied && success ? ink.accent : ink.secondary)
                        .opacity(stale ? 0.45 : 1)
                        .lineLimit(1)
                }
                .frame(minHeight: 17)
                value.frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            }
            .font(.system(size: 12))
            .padding(.vertical, 10).padding(.leading, 13).padding(.trailing, 12)
            .overlay(alignment: .leading) { Capsule().fill(rule).frame(width: 2).padding(.vertical, 9) }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(ink: ink, hovered: success && hovered))
        .disabled(!success)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint(success ? "复制 IP 地址" : "")
    }

    @ViewBuilder private var value: some View {
        switch state {
        case let .success(ip, _), let .loading(.some(ip), _):
            Text(verbatim: ip)
                .font(.system(size: ip.contains(":") ? 12 : 16, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(ink.primary).opacity(stale ? 0.45 : 1)
        case let .failure(reason):
            Text(verbatim: reason).foregroundStyle(ink.danger)
        case .loading(nil, _):
            Text("正在获取…").foregroundStyle(ink.muted)
        case .empty:
            Text("暂无结果").foregroundStyle(ink.muted)
        }
    }
}

private struct RowButtonStyle: ButtonStyle {
    let ink: Ink
    let hovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? ink.pressed : (hovered ? ink.hover : ink.row),
                        in: RoundedRectangle(cornerRadius: 8))
            .scaleEffect(configuration.isPressed ? 0.992 : 1)
    }
}
