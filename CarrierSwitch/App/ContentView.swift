import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var confirmApplySlot: CarrierSlot?
    @State private var confirmRestoreSlot: CarrierSlot?
    @State private var customizeSlot: CarrierSlot?
    @State private var renameDraft: String = ""
    @State private var originalNameDraft: String = ""
    @State private var indicatorDraft: String = ""
    @State private var originalIndicatorDraft: String = ""

    var body: some View {
        NavigationView {
            ZStack {
                AppBackground()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let status = model.status {
                            if !status.accessReady {
                                accessCard(status)
                            }

                            simCard(for: .one, accessReady: status.accessReady)
                            simCard(for: .two, accessReady: status.accessReady)
                            lockCard(accessReady: status.accessReady)
                        } else {
                            Card(padding: 18) {
                                HStack(spacing: 12) {
                                    ProgressView()
                                        .tint(Color.csAccent)
                                    Text("正在读取运营商配置…")
                                        .font(.subheadline)
                                        .foregroundColor(Color.csMuted)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    await model.refreshAsync()
                }
            }
            .navigationTitle("5GSA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("日志") {
                        model.showDiagnostics = true
                    }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Color.csAccent)
                    .accessibilityIdentifier("diagnostics-button")
                }
            }
        }
        .navigationViewStyle(.stack)
        .fileImporter(
            isPresented: $model.showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.setCarrierFolder(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    model.alert = ModelAlert(title: "无法打开文件夹选择器",
                                             message: error.localizedDescription)
                }
            }
        }
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title),
                  message: Text(alert.message),
                  dismissButton: .default(Text("知道了")))
        }
        .alert(
            "开启 \(confirmApplySlot?.title ?? "") 5G SA？",
            isPresented: Binding(
                get: { confirmApplySlot != nil },
                set: { if !$0 { confirmApplySlot = nil } }
            ),
            presenting: confirmApplySlot
        ) { slot in
            let ov = model.overlayStatus(for: slot)
            if ov?.isMainlandChinaCarrier != true && ov?.isAppleInHouseBaseband == true {
                Button("NonPublic PRI（全网通用推荐）") {
                    model.applyOverlaySARoaming(for: slot, priSource: .nonPublic)
                }
                Button("CMCC_cn PRI（内地移动 5G-A 专项）") {
                    model.applyOverlaySARoaming(for: slot, priSource: .cmcc)
                }
                Button("取消", role: .cancel) {}
            } else {
                Button("取消", role: .cancel) {}
                Button("备份并开启") {
                    model.applyOverlaySARoaming(for: slot, priSource: .nonPublic)
                }
            }
        } message: { slot in
            let ov = model.overlayStatus(for: slot)
            let fileName = (ov?.overlayPath as NSString?)?.lastPathComponent ?? "当前 Overlay"
            if ov?.isMainlandChinaCarrier == true {
                Text("检测到 \(slot.title) 为国内卡（\(fileName)），将保留原厂 PRI 与 5G-A 优化，仅备份原文件并开启 5G SA、SA on Wi-Fi 与 VoNR 开关。\n\n完成后需关机再开机生效。")
            } else if ov?.isAppleInHouseBaseband == true {
                Text("检测到苹果自研基带（\(fileName)），将无损保留原卡 VoLTE / APN 并自动备份：\n• NonPublic PRI：官方全局 SA 漫游（移动/联通/电信/出境通用）\n• CMCC_cn PRI：借用移动原厂 PRI，额外带内地移动 5G-A / CA 调优（仅限漫游中国移动）\n\n完成后需关机再开机生效。")
            } else {
                Text("保留 \(slot.title)（\(fileName)）原卡 VoLTE / APN 参数，自动备份原文件并写入 5G SA、SA on Wi-Fi、VoNR 及 NonPublicNetwork PRI。\n\n完成后需关机再开机生效。")
            }
        }
        .alert(
            "恢复 \(confirmRestoreSlot?.title ?? "") 原始配置？",
            isPresented: Binding(
                get: { confirmRestoreSlot != nil },
                set: { if !$0 { confirmRestoreSlot = nil } }
            ),
            presenting: confirmRestoreSlot
        ) { slot in
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) {
                model.restoreOverlayBackup(for: slot)
            }
        } message: { slot in
            Text("将解锁运营商目录，并用备份还原 \(slot.title) 的原始配置。重启 iPhone 后生效。")
        }
        .sheet(isPresented: $model.showDiagnostics) {
            DiagnosticsView()
        }
        .sheet(item: $customizeSlot) { slot in
            CarrierCustomizeSheet(
                slot: slot,
                currentDisplayName: model.overlayDisplayName(for: slot),
                hasCustomName: model.overlayStatus(for: slot)?.customCarrierName != nil,
                nameDraft: $renameDraft,
                indicatorDraft: $indicatorDraft,
                originalName: originalNameDraft,
                originalIndicator: originalIndicatorDraft,
                onSave: { newName, nameChanged, newIndicator, indicatorChanged in
                    customizeSlot = nil
                    model.saveCarrierCustomization(
                        name: newName,
                        nameChanged: nameChanged,
                        indicator: newIndicator,
                        indicatorChanged: indicatorChanged,
                        for: slot
                    )
                },
                onResetName: {
                    customizeSlot = nil
                    model.saveCustomCarrierName("", for: slot)
                }
            )
        }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { model.refresh() }
        }
    }

    private func simCard(for slot: CarrierSlot, accessReady: Bool) -> some View {
        let ov = model.overlayStatus(for: slot)
        let readable = accessReady && (ov?.overlayReadable ?? false)
        let patched = ov?.isPatched ?? false
        let hasBackup = ov?.hasBackup ?? false
        let displayName = model.overlayDisplayName(for: slot)
        let isBusy = model.isWorking

        let statusColor: Color = {
            if !readable { return Color.csOrange }
            return patched ? Color.csGreen : Color.csMuted
        }()

        let statusText: String = {
            if !accessReady { return "未授权访问" }
            if !readable { return "未读取到配置" }
            return patched ? "已开启 5G SA" : "未开启 5G SA"
        }()

        let overlayFileName: String? = {
            guard let path = ov?.overlayPath, !path.isEmpty else { return nil }
            return (path as NSString).lastPathComponent
        }()

        let indicatorLabel: String? = {
            switch ov?.dataIndicator5G {
            case "NRPlus": return "5G+"
            case "NRCA": return "5GA"
            case "NRUC": return "5G UC"
            case "NRUWB": return "5G UW"
            default: return nil
            }
        }()

        let detailText: String = {
            if !accessReady { return "请先在上方选择中转文件夹" }
            guard let ov, ov.overlayReadable else {
                return ov?.errorMessage ?? "未检测到 Overlay 文件"
            }
            var parts: [String] = []
            if CSIsNonPublicDerPriPath(ov.derPriFileName) {
                parts.append("NPN PRI")
            } else if CSIsCMCCDerPriPath(ov.derPriFileName) {
                parts.append("CMCC PRI (5G-A)")
            } else if let ver = ov.derPriFileVersion, !ver.isEmpty {
                parts.append("PRI \(ver)")
            }
            if ov.show5GSA {
                parts.append(ov.isMainlandChinaCarrier ? "5G SA" : "5G SA Roaming")
            }
            if ov.allowSAOnWiFi { parts.append("SA on Wi-Fi") }
            if ov.supportsVoNR { parts.append("VoNR") }
            if ov.smsOverNR { parts.append("SMS over NR") }
            if let indicatorLabel { parts.append(indicatorLabel) }
            if parts.isEmpty {
                return ov.isMainlandChinaCarrier ? "原卡配置 · 未开启 5G SA" : "原卡配置 · 未开启 5G SA Roaming"
            }
            return parts.joined(separator: " · ")
        }()

        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Text(slot.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color.csAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.csAccent.opacity(0.12))
                        )

                    Text(displayName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 8)

                    Button("更改") {
                        let curName = ov?.customCarrierName ?? ""
                        let curInd = ov?.dataIndicator5G ?? ""
                        renameDraft = curName
                        originalNameDraft = curName
                        indicatorDraft = curInd
                        originalIndicatorDraft = curInd
                        customizeSlot = slot
                    }
                    .font(.system(size: 15, weight: .regular))
                    .foregroundColor(Color.csMuted)
                    .disabled(!readable || isBusy)
                    .opacity(readable && !isBusy ? 1 : 0.4)
                    .buttonStyle(CSPlainButtonStyle())
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        StatusDot(color: statusColor)
                        Text(statusText)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(statusColor)
                    }

                    Text(detailText)
                        .font(.system(size: 13))
                        .foregroundColor(Color.csMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let overlayFileName {
                        Text(overlayFileName)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundColor(Color.csMuted.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        confirmApplySlot = slot
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy && model.selectedSlot == slot {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(0.85)
                            }
                            Text("开启 5G SA")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.csAccent)
                        )
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(!readable || isBusy)
                    .opacity(readable && !isBusy ? 1 : 0.45)
                    .accessibilityIdentifier("apply-overlay-button-\(slot.rawValue)")

                    Button {
                        confirmRestoreSlot = slot
                    } label: {
                        Text("恢复配置")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.csSecondaryButton)
                            )
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(!hasBackup || isBusy)
                    .opacity(hasBackup && !isBusy ? 1 : 0.42)
                    .accessibilityIdentifier("restore-overlay-button-\(slot.rawValue)")
                }
                .padding(.top, 2)
            }
        }
    }

    private func lockCard(accessReady: Bool) -> some View {
        let locked = model.isCarrierDirsLocked
        return Card(padding: 16) {
            VStack(spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("目录防回写锁")
                            .font(.system(size: 16, weight: .semibold))
                        Text(locked ? "已锁定 · 切 eSIM 前请先关闭" : "已解锁 · 可安全切换 eSIM")
                            .font(.system(size: 13))
                            .foregroundColor(locked ? Color.csMuted : Color.csAccent)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { model.isCarrierDirsLocked },
                        set: { model.setCarrierDirsLocked($0) }
                    ))
                    .labelsHidden()
                    .tint(Color.csAccent)
                    .disabled(!accessReady || model.isWorking || model.isRefreshing)
                    .accessibilityIdentifier("bundlelinks-lock-toggle")
                }

                Divider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("写入后自动锁定")
                            .font(.system(size: 16, weight: .semibold))
                        Text("防止系统自动覆盖已写入配置")
                            .font(.system(size: 13))
                            .foregroundColor(Color.csMuted)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { model.lockAfterSwitch },
                        set: { model.setLockAfterSwitch($0) }
                    ))
                    .labelsHidden()
                    .tint(Color.csAccent)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("lock-after-switch-toggle")
                }
            }
        }
        .opacity(accessReady ? 1 : 0.55)
    }

    private func accessCard(_ status: CSWorkspaceStatus) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.accessBannerTitle)
                        .font(.system(size: 16, weight: .semibold))
                    Text(model.accessBannerMessage)
                        .font(.system(size: 13))
                        .foregroundColor(Color.csMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Button {
                        model.showFolderPicker = true
                    } label: {
                        Text("选择中转文件夹")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.csAccent)
                            )
                    }
                    .buttonStyle(CSPlainButtonStyle())

                    Button {
                        model.refresh()
                    } label: {
                        Text("重新检测")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.csSecondaryButton)
                            )
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(model.isRefreshing)
                }
            }
        }
    }
}

private struct CarrierCustomizeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let slot: CarrierSlot
    let currentDisplayName: String
    let hasCustomName: Bool
    @Binding var nameDraft: String
    @Binding var indicatorDraft: String
    let originalName: String
    let originalIndicator: String
    let onSave: (String, Bool, String?, Bool) -> Void
    let onResetName: () -> Void

    private let indicatorOptions: [(label: String, value: String)] = [
        ("默认", ""),
        ("5G+", "NRPlus"),
        ("5GA", "NRCA"),
        ("5G UC", "NRUC"),
        ("5G UW", "NRUWB")
    ]

    private var trimmedName: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameChanged: Bool {
        trimmedName != originalName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var indicatorChanged: Bool {
        indicatorDraft != originalIndicator
    }

    var body: some View {
        NavigationView {
            ZStack {
                AppBackground()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        Card(padding: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("自定义信号名称")
                                    .font(.system(size: 16, weight: .semibold))
                                Text("当前显示：\(currentDisplayName)")
                                    .font(.caption)
                                    .foregroundColor(Color.csMuted)

                                TextField("留空还原默认（如 CMHK 5G）", text: $nameDraft)
                                    .font(.body)
                                    .textInputAutocapitalization(.never)
                                    .disableAutocorrection(true)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.csSecondaryButton)
                                    )
                            }
                        }

                        Card(padding: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("5G 图标显示")
                                    .font(.system(size: 16, weight: .semibold))

                                HStack(spacing: 8) {
                                    ForEach(indicatorOptions, id: \.value) { opt in
                                        let selected = indicatorDraft == opt.value
                                        Button {
                                            indicatorDraft = opt.value
                                        } label: {
                                            Text(opt.label)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(selected ? .white : .primary)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 36)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(selected ? Color.csAccent : Color.csSecondaryButton)
                                                )
                                        }
                                        .buttonStyle(CSPlainButtonStyle())
                                    }
                                }

                                Text("设置 DataIndicatorOverrideForNRMmwave，在接入高速 5G / NR-CA 时显示对应图标，不改动 5G SA / PRI 配置。")
                                    .font(.caption)
                                    .foregroundColor(Color.csMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if hasCustomName {
                            Button {
                                onResetName()
                            } label: {
                                Text("仅还原默认信号名称")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(Color.csOrange)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.csOrange.opacity(0.12))
                                    )
                            }
                            .buttonStyle(CSPlainButtonStyle())
                        }

                        Text("以上修改仅影响 \(slot.title) 显示，重启 iPhone 后生效。")
                            .font(.caption)
                            .foregroundColor(Color.csMuted)
                            .padding(.horizontal, 4)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("自定义 \(slot.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundColor(Color.csMuted)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(trimmedName, nameChanged, indicatorDraft, indicatorChanged)
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.csAccent)
                    .disabled(!nameChanged && !indicatorChanged)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
