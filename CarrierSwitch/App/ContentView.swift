import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showOverlayApplyConfirmation = false
    @State private var showOverlayRestoreConfirmation = false

    var body: some View {
        ZStack {
            AppBackground()

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        statusBlock
                        carrierLockControl
                        slotSelector

                        if let status = model.status, !status.accessReady {
                            accessCard(status)
                        }

                        overlayActionSection
                        diagnosticsLink
                        footer.id("page-bottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                }
                .onAppear {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--demo-scroll-bottom") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                            withAnimation(.easeInOut(duration: 0.55)) {
                                proxy.scrollTo("page-bottom", anchor: .bottom)
                            }
                        }
                    }
                    #endif
                }
            }
        }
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
        .sheet(isPresented: $model.showDiagnostics) {
            DiagnosticsView()
        }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { model.refresh() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(LinearGradient(colors: [Color.csAccent, Color.csTeal],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 46, height: 46)
            .shadow(color: Color.csAccent.opacity(0.28), radius: 12, x: 0, y: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text("CarrierSA")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                Text("5G SA 漫游增强")
                    .font(.footnote)
                    .foregroundColor(Color.csMuted)
            }

            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private var statusBlock: some View {
        if let status = model.status {
            VStack(alignment: .leading, spacing: 10) {
                OverlayHeroCard(
                    slotTitle: model.selectedSlot.title,
                    carrierTitle: model.overlayDisplayName(for: model.selectedSlot),
                    overlay: model.overlayStatus,
                    accessReady: status.accessReady,
                    isLocked: model.isCarrierDirsLocked
                )
                HStack(spacing: 6) {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .foregroundColor(status.worseQueryAvailable ? Color.csAccent : Color.csMuted)
                    Text(model.accessRouteSummary)
                    Spacer(minLength: 0)
                }
                .font(.caption2.weight(.medium))
                .foregroundColor(Color.csMuted)
                .padding(.horizontal, 4)
                .padding(.top, 2)
                .accessibilityIdentifier("route-summary")
            }
        } else {
            Card {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(Color.csAccent)
                    Text("正在读取 \(model.selectedSlot.title) 的运营商 Overlay…")
                        .font(.subheadline)
                        .foregroundColor(Color.csMuted)
                }
            }
        }
    }

    private var carrierLockControl: some View {
        let ready = model.status?.accessReady ?? false
        let locked = model.isCarrierDirsLocked
        let open = !locked
        return Card(padding: 16) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((open ? Color.csGreen : Color.csOrange).opacity(0.12))
                    Image(systemName: open ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(open ? Color.csGreen : Color.csOrange)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    Text("目录防回写锁")
                        .font(.subheadline.weight(.semibold))
                    Text(model.carrierDirsLockDetail)
                        .font(.caption)
                        .foregroundColor(Color.csMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { !model.isCarrierDirsLocked },
                    set: { model.setCarrierDirsLocked(!$0) }
                ))
                .labelsHidden()
                .tint(Color.csGreen)
                .disabled(!ready || model.isWorking || model.isRefreshing)
                .accessibilityLabel("目录防回写总开关")
                .accessibilityIdentifier("bundlelinks-lock-toggle")
            }
        }
        .opacity(ready ? 1 : 0.6)
    }

    private var slotSelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选择卡槽")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("仅修改所选卡")
                    .font(.caption)
                    .foregroundColor(Color.csMuted)
            }

            HStack(spacing: 10) {
                SlotOptionCard(slot: .one,
                               carrierName: model.overlayDisplayName(for: .one),
                               isPatched: model.overlayStatus(for: .one)?.isPatched ?? false,
                               isSelected: model.selectedSlot == .one) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.selectSlot(.one)
                    }
                }
                SlotOptionCard(slot: .two,
                               carrierName: model.overlayDisplayName(for: .two),
                               isPatched: model.overlayStatus(for: .two)?.isPatched ?? false,
                               isSelected: model.selectedSlot == .two) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.selectSlot(.two)
                    }
                }
            }
            .disabled(model.isWorking)
            autoDetectionRow
        }
    }

    private var autoDetectionRow: some View {
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: model.autoDetectedSlot == nil ? "info.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(model.autoDetectedSlot == nil ? Color.csMuted : Color.csGreen)
            Text(model.autoDetectionMessage)
                .font(.caption)
                .foregroundColor(Color.csMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("auto-detection-message")
            Spacer(minLength: 4)
            if let detected = model.autoDetectedSlot, detected != model.selectedSlot {
                Button("用数据卡") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.selectSlot(detected)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(Color.csAccent)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.csAccent.opacity(0.10)))
                .buttonStyle(CSPlainButtonStyle())
                .accessibilityIdentifier("use-data-slot")
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func accessCard(_ status: CSWorkspaceStatus) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.csOrange.opacity(0.14))
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(Color.csOrange)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.accessBannerTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(model.accessBannerMessage)
                            .font(.caption)
                            .foregroundColor(Color.csMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        model.showFolderPicker = true
                    } label: {
                        Label("选择中转文件夹", systemImage: "folder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.csAccent)
                            )
                    }
                    .buttonStyle(CSPlainButtonStyle())

                    Button {
                        model.refresh()
                    } label: {
                        Label("重新检测", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(Color.csAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(model.isRefreshing)
                }

                if let error = status.accessError {
                    Text(error)
                        .font(.caption2)
                        .foregroundColor(Color.csMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var overlayActionSection: some View {
        let ov = model.overlayStatus
        let ready = (ov?.overlayReadable ?? false)
        let patched = (ov?.isPatched ?? false)
        let hasBackup = (ov?.hasBackup ?? false)
        let fileName = (ov?.overlayPath as NSString?)?.lastPathComponent ?? "未检测到 Overlay"
        let slotTitle = model.selectedSlot.title

        return VStack(alignment: .leading, spacing: 12) {
            SectionHeading("5G SA 漫游增强",
                           subtitle: "保留原卡 VoLTE / APN，挂载 NonPublic PRI")

            Card(padding: 16) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.csGreen.opacity(0.12))
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color.csGreen)
                    }
                    .frame(width: 38, height: 38)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("写入后锁定目录")
                            .font(.subheadline.weight(.semibold))
                        Text("加 0555 + uchg 防系统覆盖")
                            .font(.caption)
                            .foregroundColor(Color.csMuted)
                    }

                    Spacer(minLength: 4)

                    Toggle("", isOn: Binding(
                        get: { model.lockAfterSwitch },
                        set: { model.setLockAfterSwitch($0) }
                    ))
                    .labelsHidden()
                    .tint(Color.csGreen)
                    .accessibilityIdentifier("lock-after-switch-toggle")
                }
            }
            .opacity(model.isWorking ? 0.6 : 1)

            if let err = ov?.errorMessage, !ready, !err.isEmpty {
                Card(padding: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(Color.csOrange)
                        Text(err)
                            .font(.caption)
                            .foregroundColor(Color.csMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Button {
                showOverlayApplyConfirmation = true
            } label: {
                HStack(spacing: 10) {
                    if model.isWorking {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    } else {
                        Image(systemName: patched ? "checkmark.seal.fill" : "bolt.fill")
                            .font(.system(size: 17, weight: .bold))
                    }
                    Text(model.isWorking ? "正在处理…" : (patched ? "重新写入 \(slotTitle) 增强" : "写入 \(slotTitle) 5G SA 增强"))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                    Spacer(minLength: 0)
                    if ready && !model.isWorking {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 13, weight: .bold))
                            .opacity(0.8)
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 20)
                .frame(height: 58)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: patched
                                ? [Color(red: 0.08, green: 0.62, blue: 0.48), Color(red: 0.06, green: 0.50, blue: 0.64)]
                                : [Color.csAccent, Color.csTeal],
                            startPoint: .leading, endPoint: .trailing
                        ))
                )
                .shadow(color: Color.csAccent.opacity(ready && !model.isWorking ? 0.25 : 0),
                        radius: 16, x: 0, y: 8)
            }
            .buttonStyle(CSPlainButtonStyle())
            .disabled(!ready || model.isWorking)
            .opacity(ready && !model.isWorking ? 1 : 0.46)
            .accessibilityIdentifier("apply-overlay-button")
            .alert("写入 5G SA 漫游增强？", isPresented: $showOverlayApplyConfirmation) {
                Button("取消", role: .cancel) {}
                Button("备份并写入") { model.applyOverlaySARoaming() }
            } message: {
                Text("将保留 \(slotTitle) 当前 Overlay（\(fileName)）里的全部原卡 VoLTE / IMS / APN 参数，自动备份原文件，写入 5G SA、SA on Wi-Fi、VoNR 及 NonPublicNetwork 官方 PRI 路径。\n\n完成后需手动关机再开机生效。")
            }

            if hasBackup {
                Button {
                    showOverlayRestoreConfirmation = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("恢复 \(slotTitle) 原始配置")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundColor(Color.csOrange)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(Color.csOrange.opacity(0.11))
                    )
                }
                .buttonStyle(CSPlainButtonStyle())
                .disabled(model.isWorking)
                .accessibilityIdentifier("restore-overlay-button")
                .alert("恢复原始 Overlay？", isPresented: $showOverlayRestoreConfirmation) {
                    Button("取消", role: .cancel) {}
                    Button("恢复", role: .destructive) { model.restoreOverlayBackup() }
                } message: {
                    Text("将解锁全部运营商目录，并用备份还原 \(slotTitle) 的原始 Overlay 文件。重启 iPhone 后生效。")
                }
            }
        }
    }

    private var diagnosticsLink: some View {
        Button {
            model.showDiagnostics = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.csAccent.opacity(0.10))
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color.csAccent)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text("信息与诊断")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text("查看访问通道、Overlay 与日志")
                        .font(.caption)
                        .foregroundColor(Color.csMuted)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color.csMuted.opacity(0.7))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.csCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.csCardStroke, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CSPlainButtonStyle())
        .accessibilityIdentifier("diagnostics-button")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.vertical, 2)

            Text("切 eSIM 前先打开顶部开关解锁；修改后关机重启生效。")
                .font(.caption.weight(.medium))
                .foregroundColor(Color.csOrange)
                .fixedSize(horizontal: false, vertical: true)

            Text("/var/mobile/Library/Carrier Bundles/Overlay")
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundColor(Color.csMuted.opacity(0.8))
        }
    }
}

private struct OverlayHeroCard: View {
    let slotTitle: String
    let carrierTitle: String
    let overlay: CSOverlayStatus?
    let accessReady: Bool
    let isLocked: Bool

    private var isPatched: Bool { overlay?.isPatched ?? false }
    private var fileName: String {
        (overlay?.overlayPath as NSString?)?.lastPathComponent ?? "未检测到 Overlay"
    }

    private var pillText: String {
        guard accessReady else { return "未就绪" }
        guard overlay?.overlayReadable == true else { return "未读取" }
        return isPatched ? "5G SA 增强已生效" : "原卡未增强"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "simcard.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("\(slotTitle) · 当前配置")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    StatusDot(color: accessReady && isPatched ? .white : Color(hex: 0xffd18a))
                    Text(pillText)
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.16)))
            }
            .foregroundColor(.white.opacity(0.92))

            VStack(alignment: .leading, spacing: 4) {
                Text(carrierTitle)
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(fileName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 6) {
                heroPill("5G SA", active: overlay?.show5GSA ?? false)
                heroPill("SA on Wi-Fi", active: overlay?.allowSAOnWiFi ?? false)
                heroPill("VoNR", active: overlay?.supportsVoNR ?? false)
                heroPill("NPN PRI", active: overlay?.derPriFileName == CSNonPublicDerPriRelPath)
            }

            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(height: 1)

            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(overlay?.hasBackup == true ? "已自动备份原 Overlay" : "尚未写入增强")
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 4)
                Image(systemName: isLocked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(isLocked ? "0555 + uchg" : "0755")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            .foregroundColor(.white.opacity(0.78))
        }
        .padding(20)
        .background(
            ZStack {
                LinearGradient(
                    colors: isPatched
                        ? [Color(red: 0.06, green: 0.56, blue: 0.48), Color(red: 0.05, green: 0.43, blue: 0.66)]
                        : [Color.csAccent, Color(red: 0.25, green: 0.32, blue: 0.88)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Circle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 220, height: 220)
                    .offset(x: 140, y: -110)
                Circle()
                    .fill(Color.black.opacity(0.06))
                    .frame(width: 150, height: 150)
                    .offset(x: -160, y: 130)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        )
        .shadow(color: (isPatched ? Color.csTeal : Color.csAccent).opacity(0.24), radius: 20, x: 0, y: 10)
        .foregroundColor(.white)
    }

    private func heroPill(_ title: String, active: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 9, weight: .bold))
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(active ? 0.24 : 0.10)))
        .foregroundColor(.white.opacity(active ? 1.0 : 0.65))
    }
}

private struct SlotOptionCard: View {
    let slot: CarrierSlot
    let carrierName: String
    let isPatched: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? Color.csAccent.opacity(0.15) : Color.csMuted.opacity(0.10))
                    Image(systemName: "simcard.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(isSelected ? Color.csAccent : Color.csMuted)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 1) {
                    Text(slot.title)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundColor(.primary)
                    Text(isPatched ? "\(carrierName) · 已增强" : carrierName)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(isPatched ? Color.csGreen : (isSelected ? Color.csAccent : Color.csMuted))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(isSelected ? Color.csAccent : Color.csMuted.opacity(0.35))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(isSelected ? Color.csAccent.opacity(0.10) : Color.csCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(isSelected ? Color.csAccent.opacity(0.85) : Color.csCardStroke,
                                  lineWidth: isSelected ? 1.6 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CSPlainButtonStyle())
        .accessibilityLabel("\(slot.title)，\(carrierName)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("slot-\(slot.rawValue)")
    }
}
