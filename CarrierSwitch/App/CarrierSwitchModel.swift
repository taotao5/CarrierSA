import Foundation
import CoreTelephony
import Darwin
import SwiftUI
import UIKit

enum CarrierSlot: Int, CaseIterable, Identifiable {
    case one = 1
    case two = 2

    var id: Int { rawValue }
    var title: String { "卡\(rawValue)" }
    var linkName: String {
        switch self {
        case .one: return CSCarrier1LinkName
        case .two: return CSCarrier2LinkName
        }
    }
}

struct ModelAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private enum DefaultsKey {
    static let selectedSlot = "carrierswitch.selectedSlot.v1"
    static let lockAfterSwitch = "carrierswitch.lockAfterSwitch.v1"
}

final class CarrierSwitchModel: ObservableObject {
    @Published private(set) var status: CSWorkspaceStatus?
    @Published private(set) var overlayStatus: CSOverlayStatus?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isWorking = false
    @Published private(set) var selectedSlot: CarrierSlot = .one
    @Published private(set) var autoDetectedSlot: CarrierSlot?
    @Published private(set) var autoDetectionMessage = "正在识别当前蜂窝数据卡…"
    @Published private(set) var autoDetectionDetail = ""
    @Published var lockAfterSwitch = true
    @Published var customCarrierName = ""
    @Published var alert: ModelAlert?
    @Published var showDiagnostics = false
    @Published var showFolderPicker = false

    let isDemoMode: Bool

    private let defaults = UserDefaults.standard
    private let directory = CSCarrierBundleLinksPath
    private let telephonyInfo = CTTelephonyNetworkInfo()
    private var didStart = false
    private var statusBySlot: [Int: CSWorkspaceStatus] = [:]
    private var overlayStatusBySlot: [Int: CSOverlayStatus] = [:]
    private var slotWasManuallySelected = false
    /// Bumped by every write so a refresh that started earlier is discarded.
    private var writeGeneration = 0

    init() {
        let processArguments = ProcessInfo.processInfo.arguments
        #if DEBUG
        isDemoMode = processArguments.contains("--demo-ready") || processArguments.contains("--demo-needs-access")
        #else
        isDemoMode = false
        #endif

        if !isDemoMode {
            if let savedSlot = CarrierSlot(rawValue: defaults.integer(forKey: DefaultsKey.selectedSlot)) {
                selectedSlot = savedSlot
            }
            if defaults.object(forKey: DefaultsKey.lockAfterSwitch) != nil {
                lockAfterSwitch = defaults.bool(forKey: DefaultsKey.lockAfterSwitch)
            }
        }

        #if DEBUG
        if isDemoMode {
            installDemoStatus(needsAccess: processArguments.contains("--demo-needs-access"))
        }
        #endif
    }

    // MARK: - Derived state

    var isDirectoryLocked: Bool {
        guard let status, status.directoryReadable else { return false }
        return status.directoryMode & 0o222 == 0
    }

    var isCarrierDirsLocked: Bool {
        if let ov = overlayStatus, ov.totalDirCount > 0 {
            return ov.overlayDirLocked
        }
        return isDirectoryLocked
    }

    var carrierDirsLockDetail: String {
        if let ov = overlayStatus, ov.totalDirCount > 0 {
            if ov.lockedDirCount == 0 {
                return "已解锁（0755）· 可切 eSIM 或写入"
            }
            return "已锁 \(ov.lockedDirCount)/\(ov.totalDirCount)（0555 + uchg）· 切 eSIM 前先打开"
        }
        guard let status, status.accessReady else { return "权限就绪后可操作" }
        return isDirectoryLocked ? "已锁定 · 打开后可切 eSIM" : "已解锁 · 可切 eSIM 或写入"
    }

    func overlayDisplayName(for slot: CarrierSlot) -> String {
        if let name = overlayStatusBySlot[slot.rawValue]?.carrierName, !name.isEmpty {
            if name == "中国移动" || name == "中国移动 CMCC" { return "CMCC" }
            return name
        }
        if let target = statusBySlot[slot.rawValue]?.linkTarget, !target.isEmpty {
            return CSDisplayNameForTarget(target)
        }
        return "未检测"
    }

    func overlayStatus(for slot: CarrierSlot) -> CSOverlayStatus? {
        overlayStatusBySlot[slot.rawValue]
    }

    var accessBannerTitle: String {
        guard let status else { return "正在读取文件状态" }
        if !status.directoryExists { return "找不到 Carrier Bundles 目录" }
        return "尚未取得文件访问权限"
    }

    var accessBannerMessage: String {
        guard let status else { return "正在确认 \(selectedSlot.title) 的运营商 Overlay。" }
        if !status.directoryExists {
            return "请确认设备已插入 SIM 卡且系统已生成 Carrier Bundles 目录。"
        }
        return "App 会自动尝试 worse_query 与 hotd0g。若 hotd0g 需要中转，请选择一个“我的 iPhone”里的文件夹；App 不会修改或上传它。"
    }

    var accessRouteSummary: String {
        guard let status else { return "访问通道检测中" }
        if status.worseQueryAvailable {
            return status.accessReady ? "双通道就绪：worse_query 优先 · hotd0g 回退"
                                      : "worse_query 已启用 · hotd0g 回退"
        }
        return "hotd0g 通道 · worse_query 当前不可用"
    }

    // MARK: - Automatic data-line detection

    private func applyTelephonyDetection(_ result: [String: Any]) {
        let slotNumber = (result["slot"] as? NSNumber)?.intValue ?? 0
        let source = result["source"] as? String ?? ""
        let detail = result["detail"] as? String ?? ""
        autoDetectionDetail = detail.isEmpty ? source : "\(source): \(detail)"

        if let slot = CarrierSlot(rawValue: slotNumber) {
            let name = overlayDisplayName(for: slot)
            autoDetectedSlot = slot
            autoDetectionMessage = "数据卡：\(slot.title) · \(name)"
            applyAutoSelectedSlotIfNeeded()
            return
        }

        autoDetectedSlot = nil
        autoDetectionMessage = "未能自动识别当前蜂窝数据卡；请手动选择要修改的卡。"
    }

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        status = statusBySlot[slot.rawValue]
        overlayStatus = overlayStatusBySlot[slot.rawValue]
        customCarrierName = overlayStatus?.customCarrierName ?? ""
        if !isDemoMode { defaults.set(slot.rawValue, forKey: DefaultsKey.selectedSlot) }
    }

    private func applyAutoSelectedSlotIfNeeded() {
        guard !slotWasManuallySelected, !isWorking, let detected = autoDetectedSlot,
              detected != selectedSlot else { return }
        setSelectedSlot(detected)
    }

    // MARK: - Lifecycle and refresh

    func start() {
        if didStart { return }
        didStart = true
        if isDemoMode { return }
        refresh()
    }

    func refresh(completion: (() -> Void)? = nil) {
        if isDemoMode || isRefreshing || isWorking {
            completion?()
            return
        }
        isRefreshing = true
        let path = directory
        let generation = writeGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let first = CSInspectWorkspace(path, CSCarrier1LinkName)
            let second = CSInspectWorkspace(path, CSCarrier2LinkName)
            let ov1 = CSInspectOverlay(CSCarrierBundlesRootPath, 1)
            let ov2 = CSInspectOverlay(CSCarrierBundlesRootPath, 2)
            let telephony = CSDetectActiveDataSlot()
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }
                self.isRefreshing = false
                guard generation == self.writeGeneration else {
                    self.refresh(completion: completion)
                    return
                }
                self.statusBySlot = [1: first, 2: second]
                self.status = self.statusBySlot[self.selectedSlot.rawValue] ?? first
                self.overlayStatusBySlot = [1: ov1, 2: ov2]
                self.overlayStatus = self.overlayStatusBySlot[self.selectedSlot.rawValue]
                if self.customCarrierName.isEmpty, let existing = self.overlayStatus?.customCarrierName, !existing.isEmpty {
                    self.customCarrierName = existing
                }
                self.applyTelephonyDetection(telephony)
                self.persistDiagnostics()
                completion?()
            }
        }
    }

    @MainActor
    func refreshAsync() async {
        await withCheckedContinuation { continuation in
            refresh {
                continuation.resume()
            }
        }
    }

    // MARK: - User choices

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else { return }
        slotWasManuallySelected = true
        guard slot != selectedSlot else { return }
        setSelectedSlot(slot)
    }

    func setLockAfterSwitch(_ value: Bool) {
        lockAfterSwitch = value
        if !isDemoMode { defaults.set(value, forKey: DefaultsKey.lockAfterSwitch) }
    }

    /// Locks or unlocks all 4 Carrier Bundles directories (BundleLinks, Library,
    /// Library/Preferences, Overlay) together with 0555 + uchg / clear uchg + 0755.
    func setCarrierDirsLocked(_ locked: Bool) {
        guard !isWorking, !isRefreshing, let status, status.accessReady else { return }
        guard isCarrierDirsLocked != locked else { return }
        #if DEBUG
        if isDemoMode {
            for ov in overlayStatusBySlot.values {
                ov.overlayDirLocked = locked
                ov.lockedDirCount = locked ? ov.totalDirCount : 0
            }
            overlayStatus = overlayStatusBySlot[selectedSlot.rawValue]
            return
        }
        #endif

        let slot = selectedSlot
        isWorking = true
        writeGeneration += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CSSetCarrierDirsLocked(CSCarrierBundlesRootPath, locked, slot.rawValue)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isWorking = false
                if let nextOv = result.status {
                    self.overlayStatusBySlot[slot.rawValue] = nextOv
                    if self.selectedSlot == slot { self.overlayStatus = nextOv }
                }
                if !result.ok {
                    var msg = result.message
                    if !result.warnings.isEmpty {
                        msg += "\n\n" + result.warnings.joined(separator: "\n")
                    }
                    self.alert = ModelAlert(title: locked ? "锁定失败" : "解锁失败", message: msg)
                }
                self.refresh()
            }
        }
    }

    // MARK: - Overlay 5G SA Roaming Patch

    func applyOverlaySARoaming(for targetSlot: CarrierSlot? = nil, priSource: CSPriSource = .nonPublic) {
        guard !isWorking else { return }
        let slot = targetSlot ?? selectedSlot
        if slot != selectedSlot { setSelectedSlot(slot) }
        let lock = lockAfterSwitch
        let existingCustom = overlayStatusBySlot[slot.rawValue]?.customCarrierName?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        isWorking = true
        writeGeneration += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CSApplyOverlaySARoamingWithOptions(
                CSCarrierBundlesRootPath,
                slot.rawValue,
                lock,
                existingCustom.isEmpty ? nil : existingCustom,
                priSource
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.isWorking = false
                if let nextOv = result.status {
                    self.overlayStatusBySlot[slot.rawValue] = nextOv
                    if self.selectedSlot == slot { self.overlayStatus = nextOv }
                }
                var detail = result.message
                if !result.warnings.isEmpty {
                    detail += "\n\n注意：\n" + result.warnings.joined(separator: "\n")
                }
                self.alert = ModelAlert(title: result.ok ? "5G SA 增强已写入" : "写入失败", message: detail)
                self.persistDiagnostics()
                self.refresh()
            }
        }
    }

    func saveCustomCarrierName(_ name: String? = nil, for targetSlot: CarrierSlot? = nil) {
        guard !isWorking else { return }
        let slot = targetSlot ?? selectedSlot
        if slot != selectedSlot { setSelectedSlot(slot) }
        let lock = lockAfterSwitch
        let rawName = name ?? customCarrierName
        let customName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        isWorking = true
        writeGeneration += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CSSetOverlayCustomCarrierName(
                CSCarrierBundlesRootPath,
                slot.rawValue,
                customName.isEmpty ? nil : customName,
                lock
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.isWorking = false
                if let nextOv = result.status {
                    self.overlayStatusBySlot[slot.rawValue] = nextOv
                    if self.selectedSlot == slot {
                        self.overlayStatus = nextOv
                        self.customCarrierName = nextOv.customCarrierName ?? ""
                    }
                }
                var detail = result.message
                if !result.warnings.isEmpty {
                    detail += "\n\n注意：\n" + result.warnings.joined(separator: "\n")
                }
                self.alert = ModelAlert(
                    title: result.ok ? (customName.isEmpty ? "信号名称已还原" : "信号名称已保存") : "修改信号名称失败",
                    message: detail
                )
                self.persistDiagnostics()
                self.refresh()
            }
        }
    }

    func saveCarrierCustomization(name: String,
                                  nameChanged: Bool,
                                  indicator: String?,
                                  indicatorChanged: Bool,
                                  for targetSlot: CarrierSlot) {
        guard !isWorking else { return }
        guard nameChanged || indicatorChanged else { return }
        if targetSlot != selectedSlot { setSelectedSlot(targetSlot) }
        let lock = lockAfterSwitch
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInd = (indicator ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        isWorking = true
        writeGeneration += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var messages: [String] = []
            var warnings: [String] = []
            var allOK = true
            var latestStatus: CSOverlayStatus?

            if nameChanged {
                let r = CSSetOverlayCustomCarrierName(
                    CSCarrierBundlesRootPath,
                    targetSlot.rawValue,
                    trimmedName.isEmpty ? nil : trimmedName,
                    indicatorChanged ? false : lock
                )
                allOK = allOK && r.ok
                latestStatus = r.status ?? latestStatus
                messages.append(r.message)
                warnings.append(contentsOf: r.warnings)
            }
            if indicatorChanged && allOK {
                let r = CSSetOverlay5GIndicator(
                    CSCarrierBundlesRootPath,
                    targetSlot.rawValue,
                    trimmedInd.isEmpty ? nil : trimmedInd,
                    lock
                )
                allOK = allOK && r.ok
                latestStatus = r.status ?? latestStatus
                messages.append(r.message)
                warnings.append(contentsOf: r.warnings)
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isWorking = false
                if let nextOv = latestStatus {
                    self.overlayStatusBySlot[targetSlot.rawValue] = nextOv
                    if self.selectedSlot == targetSlot {
                        self.overlayStatus = nextOv
                        self.customCarrierName = nextOv.customCarrierName ?? ""
                    }
                }
                var detail = messages.joined(separator: "\n")
                if !warnings.isEmpty {
                    detail += "\n\n注意：\n" + warnings.joined(separator: "\n")
                }
                self.alert = ModelAlert(
                    title: allOK ? "自定义配置已保存" : "保存失败",
                    message: detail
                )
                self.persistDiagnostics()
                self.refresh()
            }
        }
    }

    func restoreOverlayBackup(for targetSlot: CarrierSlot? = nil) {
        guard !isWorking else { return }
        let slot = targetSlot ?? selectedSlot
        if slot != selectedSlot { setSelectedSlot(slot) }
        isWorking = true
        writeGeneration += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CSRestoreOverlayBackup(CSCarrierBundlesRootPath, slot.rawValue)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isWorking = false
                if let nextOv = result.status {
                    self.overlayStatusBySlot[slot.rawValue] = nextOv
                    if self.selectedSlot == slot { self.overlayStatus = nextOv }
                }
                var detail = result.message
                if !result.warnings.isEmpty {
                    detail += "\n\n注意：\n" + result.warnings.joined(separator: "\n")
                }
                self.alert = ModelAlert(title: result.ok ? "已恢复原始配置" : "恢复配置失败", message: detail)
                self.persistDiagnostics()
                self.refresh()
            }
        }
    }

    // MARK: - Access setup

    func setCarrierFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted {
            wq_hotdog_reset()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.refresh()
            }
        } else {
            alert = ModelAlert(
                title: "无法使用这个文件夹",
                message: "请选择“我的 iPhone”里的普通文件夹（不要选 iCloud 云盘外的系统目录）。建议新建一个名为 5GSA 的文件夹。"
            )
        }
    }

    // MARK: - Diagnostics

    var diagnosticsText: String {
        var lines: [String] = []
        lines.append("5GSA 诊断")
        lines.append("iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            lines.append("App \(version) (\(build))")
        }
        lines.append("")
        lines.append("CarrierBundles: \(CSCarrierBundlesRootPath)")
        lines.append("slot: \(selectedSlot.title) · \(selectedSlot.linkName)")
        lines.append("autoDetection: \(autoDetectionMessage)")
        lines.append("autoDetectionDetail: \(autoDetectionDetail)")
        lines.append("dataServiceIdentifier: \(telephonyInfo.dataServiceIdentifier ?? "—")")
        if let status {
            lines.append("accessReady: \(status.accessReady)")
            lines.append("worseQueryAvailable: \(status.worseQueryAvailable)")
            lines.append("appGroup: \(status.appGroupIdentifier ?? "—")")
            lines.append("hotdogStatus: \(status.hotdogStatus)")
            lines.append("carrierState: \(Self.carrierStateText(status.hotdogCarrierState))")
            if let error = status.accessError { lines.append("accessError: \(error)") }
        }
        for slotNum in [1, 2] {
            if let ov = overlayStatusBySlot[slotNum] {
                lines.append("")
                lines.append("— Overlay (slot \(ov.slot)\(ov.isMainlandChinaCarrier ? " · 国内卡" : " · 漫游/境外卡")) —")
                lines.append("carrierName: \(ov.carrierName ?? "—") · statusBar: \(ov.statusBarCarrierName ?? "—")")
                lines.append("baseband: \(ov.isAppleInHouseBaseband ? "Apple C-series" : "Qualcomm")")
                lines.append("overlayPath: \(ov.overlayPath ?? "—")")
                lines.append("overlayReadable: \(ov.overlayReadable) · isPatched: \(ov.isPatched) · hasBackup: \(ov.hasBackup)")
                lines.append("allowSAOnWiFi: \(ov.allowSAOnWiFi) · show5GSA: \(ov.show5GSA) · supportsVoNR: \(ov.supportsVoNR) · smsOverNR: \(ov.smsOverNR)")
                lines.append("dataIndicator5G: \(ov.dataIndicator5G ?? "默认")")
                lines.append("derPriFileName: \(ov.derPriFileName ?? "—") · ver: \(ov.derPriFileVersion ?? "—")")
                lines.append("lockedDirs: \(ov.lockedDirCount)/\(ov.totalDirCount)")
                if let err = ov.errorMessage { lines.append("overlayError: \(err)") }
            }
        }
        lines.append("")
        lines.append("— Access log (tail) —")
        let log = wq_log_text()
        lines.append(log.isEmpty ? "(empty)" : String(log.suffix(12000)))
        return lines.joined(separator: "\n")
    }

    private func persistDiagnostics() {
        guard !isDemoMode,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        var text = diagnosticsText
        if let alert {
            text += "\n\n— Last alert —\n\(alert.title)\n\(alert.message)\n"
        }
        try? text.write(to: documents.appendingPathComponent("CarrierSADiagnostics.txt"),
                        atomically: true, encoding: .utf8)
    }

    private static func carrierStateText(_ state: Int) -> String {
        switch state {
        case 0: return "missing"
        case 1: return "unchecked"
        case 2: return "ready"
        default: return "unknown"
        }
    }

    // MARK: - Simulator-only demo data

    #if DEBUG
    private func installDemoStatus(needsAccess: Bool) {
        let s1 = CSWorkspaceStatus()
        s1.linkName = CSCarrier1LinkName
        s1.directoryPath = directory
        s1.directoryExists = true
        s1.directoryReadable = !needsAccess
        s1.accessReady = !needsAccess
        s1.directoryMode = 0o755
        s1.directoryModeString = "0755"
        s1.hotdogStatus = needsAccess ? "no FileProvider carrier" : "ready (demo)"
        s1.hotdogCarrierState = needsAccess ? 0 : 2
        s1.worseQueryAvailable = true

        let ov1 = CSOverlayStatus()
        ov1.slot = 1
        ov1.carrierName = "CMHK"
        ov1.overlayPath = "/private/var/mobile/Library/Carrier Bundles/Overlay/device+carrier+45412+V53+74.0.2.plist"
        ov1.overlayExists = !needsAccess
        ov1.overlayReadable = !needsAccess
        ov1.totalDirCount = 4

        let ov2 = CSOverlayStatus()
        ov2.slot = 2
        ov2.carrierName = "CMCC"
        ov2.overlayPath = "/private/var/mobile/Library/Carrier Bundles/Overlay/device+carrier+46000+V53+74.0.2.plist"
        ov2.overlayExists = !needsAccess
        ov2.overlayReadable = !needsAccess
        ov2.totalDirCount = 4

        statusBySlot = [1: s1, 2: s1]
        overlayStatusBySlot = [1: ov1, 2: ov2]
        status = s1
        overlayStatus = ov1
        autoDetectedSlot = needsAccess ? nil : .one
        autoDetectionMessage = needsAccess ? "尚未就绪" : "当前蜂窝数据卡：卡1 · CMHK（自动识别）"
    }
    #endif
}
