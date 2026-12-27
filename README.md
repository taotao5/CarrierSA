# CarrierSA

面向 **高通基带 iPhone（如 iPhone 17 Pro / X80 等）** 的 **5G SA 漫游增强工具**（免越狱）。

> **支持范围说明**：
> - **目前仅支持 CMHK（中国移动香港）与 CTM（澳门电讯）的内地 5G SA 漫游**（其它运营商尚未验证或不支持）。
> - **关于 VoNR**：写入后系统设置里会多出「5G 语音（Voice Over 5G Standalone）」开关，但**目前仅作为配合 `SA on Wi-Fi` 生效的前置配置项，实际 VoNR 通话当前不可用**（语音通话仍走原卡 VoLTE / 回落）。

基于原卡自身的运营商 Overlay 配置进行**无损增量增强**，无需整包替换运营商配置即可在保持原卡 **VoLTE / IMS / APN** 完整的前提下，同时解锁：

- **5G SA 国际漫游**（目前仅支持 **CMHK** 与 **CTM**）
- **SA on Wi-Fi**（连上 Wi-Fi 时保持 5G SA 驻留，不再回落 4G LTE）
- **4 目录防回写保护（`0555 + uchg`）与一键临时解锁**（方便随时切换 eSIM）
- **自动备份原 Overlay 与一键无损恢复**

## 界面预览

<p align="center">
  <img src="Docs/carriersa-home.jpg" width="300" alt="CarrierSA">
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
| `CarrierSA.ipa` | **首选**。含 App Group，优先走 `worse_query` 通道，失败自动回退 `hotd0g`。适合支持 App Group 的签名方式（付费开发者证书 / SideStore / Sideloadly 等）。 |
| `CarrierSA-hotd0g-only.ipa` | **备选**。不含 App Group，纯 `hotd0g` 通道。若使用免费 Apple ID 或爱思助手签标准版报错，请用此包。 |
| `CarrierSA-trollstore.tipa` | 适用于已安装 **TrollStore（巨魔）** 的设备，无沙盒直通，免签名。 |

自签安装后，首次打开前请到 iPhone **设置 → 通用 → VPN 与设备管理** 信任你的开发者证书。

---

## 操作方法

### 一、为当前卡槽写入 5G SA 漫游增强
1. 打开 **CarrierSA**（若使用纯 `hotd0g` 通道且提示未取得权限，点 **「选择中转文件夹」**，在“我的 iPhone”里新建并选择一个空文件夹即可就绪）。
2. 在 **「选择卡槽」** 中选中需要增强的卡（App 会自动识别当前蜂窝数据卡，只修改所选卡槽，不影响另一张卡）。
3. 确认下方 **「写入后锁定目录」** 为开启状态，点击 **「写入 卡X 5G SA 增强」**。
4. 写入成功后，**手动关机等待约 10 秒再开机**（让高通基带冷启动加载新的 `.der.pri`）。
5. 开机后进入 **设置 → 蜂窝网络 → 对应 SIM → 语音与数据**：
   - 选择 **启用 5G（5G On）**
   - 确认 **独立 5G（5G Standalone）** 与 **5G 语音（Voice Over 5G Standalone）** 已开启
   - 可拨打 `*3001#12345#*` 查看工程模式，确认在连着 Wi-Fi 的状态下仍驻留 `SA`。

### 二、切换 eSIM（如 CMHK ⇄ CMLink SG / Singtel）
由于目录处于 `0555 + uchg` 防回写保护状态，直接切 eSIM 时系统无法更新运营商配置。正确步骤为：
1. 打开 **CarrierSA**，将顶部的 **「目录防回写锁」开关打开**（4 个目录自动清 `uchg` 并恢复 `0755`，**不会删除已写好的增强补丁**）；
2. 前往系统设置切换 eSIM，等待新卡信号注册完成；
3. 回到 **CarrierSA**：
   - 如需给新卡也开启增强，直接点 **「写入 卡X 5G SA 增强」** 后关机重启；
   - 如仅切换回已配置好的卡，直接把顶部 **「目录防回写锁」** 关上重新锁住即可。

### 三、一键恢复原配置
点击 **「恢复 卡X 原始配置」**，App 会自动清除 4 个目录的 `uchg` 锁、恢复 `0755`，并用 `.carrierswitch-orig.bak` 逐字节还原原始 Overlay 文件。重启 iPhone 后完全恢复原状。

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
