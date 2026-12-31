# 5GSA (CarrierSA)

面向 **高通基带与苹果自研基带 iPhone** 的 **5G SA 漫游增强工具**（免越狱）。

> **支持范围说明**：
> - **境外漫游 5G SA 目前已验证支持 CMHK（中国移动香港）与 CTM（澳门电讯）的内地 5G SA 漫游**；国内卡（`460xx`）自动识别并保留原厂 PRI 与 5G-A 优化，仅补开 5G SA / SA on Wi-Fi / VoNR 开关。
> - **关于 VoNR**：写入后系统设置里会多出「5G 语音（Voice Over 5G Standalone）」开关，但**境外漫游目前仅作为配合 `SA on Wi-Fi` 生效的前置配置项，实际漫游 VoNR 通话当前不可用**（语音通话仍走原卡 VoLTE / 回落）。

### 支持机型与基带类型

按本机硬件代号精确分词匹配系统 `NonPublicNetwork.bundle/*.der.pri`，双基带共存固件下自动防止串配：

| 机型系列 | 基带类型 | 支持状态 | 说明 |
| :--- | :--- | :--- | :--- |
| **iPhone 15 / 15 Plus / 15 Pro / 15 Pro Max** | 高通 X70 | 支持 | 挂载本机原厂 `NonPublicNetwork` PRI |
| **iPhone 16 / 16 Plus / 16 Pro / 16 Pro Max** | 高通 X71 | 支持 | 挂载本机原厂 `NonPublicNetwork` PRI |
| **iPhone 16e** | 苹果自研 C1 | 支持 | 动态匹配 `overrides_V59.der.pri`（含 `allow_nr_sa_roaming`） |
| **iPhone 17 / 17 Pro / 17 Pro Max** | 高通 X80 | 支持（主力实测） | 挂载本机原厂 `NonPublicNetwork` PRI |
| **iPhone 17 Air** | 苹果自研 C1X | 支持 | 动态匹配 `overrides_D23.der.pri`（含 `allow_nr_sa_roaming`，无损保留原卡 APN） |
| **iPhone 18 / 18 Pro / 18 Pro Max（非美版）** | 苹果自研 C2 | 支持 | 精确分词匹配 `overrides_V63_V64s_V68.der.pri`（含 `allow_nr_sa_roaming`） |
| **iPhone 18 Pro（美版）** | 高通 X80 | 支持 | 精确分词匹配 `overrides_V64.der.pri`（与 `V64s` 严格隔离，防串配） |
| **iPhone 14 系列** | 高通 X65 | 不支持 | 旧基带策略机制不同，单独 Overlay 挂载 NPN PRI 无法稳定生效 |

> **iOS 版本要求**：
> - **免越狱版（`worse_query` / `hotd0g`）**：需未修复对应用户域读写通道的 iOS 版本（实测支持至 **iOS 27.3.1**，其中 iOS 27.3+ 自动走 `hotd0g` 通道）。
> - **TrollStore 巨魔版**：支持所有可安装 TrollStore 的系统版本（如 iOS 15.0–16.6.1 / 17.0）。

基于原卡自身的运营商 Overlay 配置进行**无损增量增强**，无需整包替换运营商配置即可在保持原卡 **VoLTE / IMS / APN** 完整的前提下，同时解锁：

- **5G SA 国际漫游**（境外卡自动挂载官方 `NonPublicNetwork` PRI；国内卡自动保留原厂 PRI 与 5G-A 优化）
- **SA on Wi-Fi**（连上 Wi-Fi 时保持 5G SA 驻留，不再回落 4G LTE）
- **自定义信号名称 & 5G 图标显示**（点击卡片右上角「更改」可独立自定义状态栏运营商名，及切换 `5G+` / `5GA` / `5G UC` / `5G UW`）
- **4 目录防回写保护（`0555 + uchg`）与一键解锁**（方便随时切换 eSIM）
- **自动备份原 Overlay 与一键无损恢复**
- **全新 5GSA 三态高清图标（浅色 / 深色 / 着色）、零白闪启动页与 iOS 26/27 Liquid Glass 极简双卡界面**

## 界面预览

<p align="center">
  <img src="Docs/carriersa-home.jpg" width="300" alt="5GSA">
</p>

---

## 原理简述

本工具基于 `worse_query` / `hotd0g` 获取用户域运营商配置目录的读写权限，在不修改系统只读分区、不破坏苹果官方签名的前提下：

1. **保留原卡配置**：基于当前卡槽原生的 Overlay 配置进行增量修改（首次写入自动备份原文件），保留原卡 VoLTE / IMS / APN 等基础能力。
2. **解锁 5G SA 漫游与 SA on Wi-Fi**：在 Overlay 中补充 5G SA 及连 Wi-Fi 保持 SA 所需参数，并挂载系统内置的官方签名基带配置文件以解锁高通基带的 5G SA 漫游。
3. **防回写保护**：写入校验通过后对相关运营商配置目录加只读与防改保护（`0555 + uchg`），防止重启或重选网时被系统还原；支持随时一键解锁切换 eSIM 或无损恢复原配置。

---

## 安装方法

在 Releases 或自行执行 `./Scripts/build_ipa.sh` 获取安装包：

| 安装包 | 适用场景 |
| :--- | :--- |
| `CarrierSA.ipa` | **首选**。含 App Group，优先走 `worse_query` 通道，失败自动回退 `hotd0g`。推荐使用 **AltStore / SideStore**（个人 Apple ID 即可自动签出 App Group）、**Xcode** 或 **Feather / 轻松签**（带 App Group 权限的付费证书）。 |
| `CarrierSA-hotd0g-only.ipa` | **备选**。不含 App Group，纯 `hotd0g` 通道。适合 **Sideloadly / 爱思助手**（默认剥离 App Group）以及 **iOS 27.3+**（`worse_query` 已修复）用户。 |
| `CarrierSA-trollstore.tipa` | 适用于已安装 **TrollStore（巨魔）** 的设备，无沙盒直通，免签名。 |

自签安装后，首次打开前请到 iPhone **设置 → 通用 → VPN 与设备管理** 信任你的开发者证书。

---

## 操作方法

### 一、为卡槽写入 5G SA 增强
1. 打开 **5GSA**（若使用纯 `hotd0g` 通道且提示未取得权限，点 **「选择中转文件夹」**，在“我的 iPhone”里新建并选择一个空文件夹即可就绪；主界面支持下拉刷新）。
2. 主界面直接展示 **卡 1** 与 **卡 2** 各自的运营商名、已开启参数与 Overlay 文件名；确认下方 **「写入后自动锁定」** 为开启状态，直接点击对应卡片上的 **「开启 5G SA」**。
3. 如需自定义状态栏信号名称或切换高速 5G 图标（`5G+` / `5GA` / `5G UC` / `5G UW`），点击对应卡片右上角的 **「更改」** 保存即可（不改动 5G SA / PRI 配置）。
4. 写入成功后，**手动关机等待约 10 秒再开机**（让高通基带冷启动加载新的 `.der.pri`）。
5. 开机后进入 **设置 → 蜂窝网络 → 对应 SIM → 语音与数据**：
   - 选择 **启用 5G（5G On）**
   - 确认 **独立 5G（5G Standalone）** 与 **5G 语音（Voice Over 5G Standalone）** 已开启
   - 可拨打 `*3001#12345#*` 查看工程模式，确认在连着 Wi-Fi 的状态下仍驻留 `SA`。

### 二、切换 eSIM（如 CMHK ⇄ CMLink SG / Singtel）
由于目录处于 `0555 + uchg` 防回写保护状态，直接切 eSIM 时系统无法更新运营商配置。正确步骤为：
1. 打开 **5GSA**，将底部的 **「目录防回写锁」开关关闭**（4 个目录自动清 `uchg` 并恢复 `0755`，**不会删除已写好的增强补丁**）；
2. 前往系统设置切换 eSIM，等待新卡信号注册完成；
3. 回到 **5GSA** 下拉刷新：
   - 如需给新卡也开启增强，直接点对应卡片的 **「开启 5G SA」** 后关机重启；
   - 如仅切换回已配置好的卡，直接把底部 **「目录防回写锁」** 重新打开锁住即可。

### 三、一键恢复原配置
点击对应卡片上的 **「恢复配置」**，App 会自动清除 4 个目录的 `uchg` 锁、恢复 `0755`，并用 `.carrierswitch-orig.bak` 逐字节还原原始 Overlay 文件。重启 iPhone 后完全恢复原状。

---

## 常见问题与注意事项

- **关于 VoNR 开关**：写入后设置里会多出「5G 语音（Voice Over 5G Standalone）」开关，但**目前实际用不了 VoNR**，它的作用只是满足 `AllowSAOnWiFiAssociation`（连 Wi-Fi 保 SA）的前置条件；通话会自动走原卡 VoLTE / 常规回落。如遇通话异常，可手动关闭该开关测试。
- **系统大版本升级前**：建议先在 App 中点击 **「恢复原始配置」** 解锁目录并还原配置，再进行 OTA 更新。
- **免责声明**：本工具仅在本地修改用户域运营商 Overlay，无任何联网上报；修改系统配置存在短暂无服务等风险，请自行评估并承担风险。

---

## 开源协议与致谢

本项目以 **GNU General Public License v3.0 or later（GPL-3.0-or-later）** 开源发布，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

特别致谢以下开源项目与作者：

- **[campsv/CarrierSwitch](https://github.com/campsv/CarrierSwitch)** — 本项目由 `CarrierSwitch` Fork 并重构而来，感谢原作者搭建的工程框架、双卡识别、文件系统引擎与 UI 基础。
- **[biglod/iphone18promax5ga](https://github.com/biglod/iphone18promax5ga)** — 感谢作者开源的 **Overlay 原地注入、6 层 `../` 相对路径挂载官方签名 `.der.pri` 以及 `0555 + uchg` 目录防回写保护** 的核心实现思路。
- **[kolbicz/WQFiles](https://github.com/kolbicz/WQFiles)** — `Vendor/WQAccess` 文件访问层上游项目（GPL-3.0-or-later）。
- **[lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)** by Simon Münch — FileProvider / LocalStorage 通道技术（GPL-3.0-or-later）。
- **[forcequitOS/worse_query](https://github.com/forcequitOS/worse_query)** by Taj C — App Group 通道技术（GPL-3.0-or-later）。
