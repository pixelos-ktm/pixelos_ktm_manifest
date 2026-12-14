# PixelOS 17 (`pixelos-ktm`) 跨设备交接与全流程操作手册 (`HANDOFF.md`)

> 本文档面向**执行私钥生成、AWS Spot 云端编译、SourceForge 发布与实机刷写验证的另一台工作设备**。
> 所有 GitHub 仓库、上游 LineageOS 24.0 fork、内核自动同步工作流、清单与脚本均已在 `pixelos-ktm` 组织内搭建并完成静态校验，**本手册可从第 1 步直接复制执行**。

---

## 一、已完成搭建的仓库与状态总览

所有仓库完全独立于原 `yaap-ktm` 组织（之后可随时关闭 `yaap-ktm`，零影响）：

| 仓库 | 默认分支 | 职责与核心改动 |
| :--- | :--- | :--- |
| `pixelos-ktm/device_oneplus_sm8750-common` | `seventeen` | 从 `LineageOS/lineage-24.0` 全新 fork：`TARGET_PROVIDES_FACE_UNLOCK_HAL := true` 禁用冲突的 `ParanoidSense`；保留 `overlay-custom/packages/apps/Settings` 原厂人脸录入与电池循环配置；移除 `OplusDoze` 与 `lineage-sdk`；配置 OPLUS 聚合快充节点 `/sys/class/oplus_chg/battery/fast_charge;1` + `vendor_sysfs_usb_supply` 只读 SELinux 规则；配置高级重启菜单 |
| `pixelos-ktm/device_oneplus_ktm` | `seventeen` | 从 `LineageOS/lineage-24.0` 全新 fork：`custom_ktm.mk` 继承 `vendor/custom/config/common_full_phone.mk`；对齐 `BuildSystemFingerprint`；单设备 `TARGET_OTA_ASSERT_DEVICE := OP6113L1`；内置 `LOCALVERSION=""` + `vendor/oplus/bakasu.config`；移植 ColorOS 16 原厂 `odm/bin/hw/ufcsd` 防快充锁死与 UFCS 降速；保留 Ace 6 官方 Aperture 多摄/4K60 overlay 与 PixelOS 原生高级刷新率菜单；集成 `Updater` + `PixelOSUpdaterOverlayKtm` |
| `pixelos-ktm/kernel_oneplus_sm8750` | `seventeen-bakasu` | 独立 fork + `.github/workflows/sync-upstream-bakasu.yml` 自动同步 `LineageOS` `6.6.164` + `meanlint/oneplus-ace6-ktm-bakasu-kernel`（BakaSU + SuSFS + BBG + NoMount + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7），**保留标准 GKI `CONFIG_LOCALVERSION="-android15-8-g<12位sha>"`**（彻底去除 `-4k` / `+` / `-dirty`） |
| `pixelos-ktm/pixelos_ktm_manifest` | `seventeen` | 极简 `ktm.xml`（零 QCOM-CAF 覆盖，直连 `LineageOS/android_hardware_oplus` `lineage-24.0`）、私钥生成脚本、AWS Spot / 云端编译 / PixelOS 17 OTA / 实机校验脚本与本文档 |
| `pixelos-ktm/ota-info` | `main` | PixelOS 17 原生 `net.pixelos.ota` 更新元数据仓（`ktm.json` + `changelogs/ktm.md`） |
| `pixelos-ktm/.github` | `main` | 组织主页说明 |

**上游保持 100% 零改动**：不 fork `frameworks/base`、`vendor/lineage`、`vendor/custom`、`device/lineage/sepolicy` 或 `hardware/oplus`；Play Integrity / Keybox 直接使用 PixelOS 17 原生 `SpoofManager`（Zygote `ro.appcompat_override.*` + 内置 `TrickyStoreService`）；相机直接使用 PixelOS 默认 `Aperture`（完整简体中文 + Ace 6 官方多摄与 4K60 配置）。

---

## 二、工作设备前置准备（仅需一次）

在执行构建与发布的设备上，确认已安装并登录：
- `git`、`gh`（`gh auth login`，需 `repo` 权限以推送 `ota-info` 和拉取 BakaSU Manager CI 产物）
- `openssl`、`curl`、`python3`、`rsync`、`ssh`、`sftp`、`adb`、`fastboot`
- `aws` CLI（已配置具备 `ap-southeast-3` 64 vCPU Spot 额度的凭证）
- SourceForge 账号与 SSH 私钥（例如 `~/.ssh/id_ed25519_sf`，并已在 SourceForge 创建项目 `pixelos-ktm` 或准备覆盖 `SF_PROJECT`）

克隆清单仓库到本地：
```bash
git clone -b seventeen https://github.com/pixelos-ktm/pixelos_ktm_manifest.git
cd pixelos_ktm_manifest
```

---

## 三、第一步：在安全设备上生成全新的永久 PixelOS 17 私钥（仅需一次！）

> **关键背景**：PixelOS 17（Android 17）通过 `vendor/lineage-priv/keys/keys.mk` 签发基础平台密钥与约 **75 个 Mainline APEX 覆盖证书**，而上游 `make_key.sh` 硬编码了 AOSP 默认 `CN=Android / android@android.com`（会导致 Play Integrity 掉单绿）。
> `scripts/gen_pixelos_keys.sh` 已彻底绕开该陷阱，使用自定义非 AOSP Subject DN 一次性生成全套私钥并做全量 DN 审计。

```bash
# 默认生成到 ~/.pixelos-ktm-keys/，Subject DN 为 PIXELOS-KTM（非 AOSP DN）
bash scripts/gen_pixelos_keys.sh "$HOME/.pixelos-ktm-keys"
```

**生成后务必立刻做离线加密备份**（如加密压缩后存 U 盘/密码管理器，**绝不提交到任何 Git 仓库**）：
- v1 第一版就直接用这套新私钥签发；
- 后续 v2 / v3 / … 全部沿用这套私钥，即可永久支持系统内在线 Virtual A/B OTA 升级而无需清数据。

---

## 四、第二步：启动 AWS Spot 云端编译（64 vCPU，约 45–60 分钟）

### 1. 核查 Spot 价格与额度并开机
PixelOS 17 包含 GitLab LFS 完整 Pixel GMS，源码 + 构建产物需 **>= 550 GB** 磁盘空间：
- **性价比最高**：`c7i.16xlarge`（64 vCPU / 128 GiB RAM，配合 550 GB gp3 EBS @ 4000 IOPS / 500 MB/s）或 `m7i.16xlarge`（64 vCPU / 256 GiB RAM）；
- **低回收风险（本地 NVMe）**：`i7i.12xlarge`（48 vCPU / 384 GiB RAM + 本地 NVMe）。

```bash
# 1) 查看最新 Spot 价格与中断率
bash scripts/aws_spot_launch.sh prices

# 2) 确认目标区域 Spot vCPU 额度
bash scripts/aws_spot_launch.sh quotas ap-southeast-3

# 3) 启动 Spot 实例（默认 550GB gp3，DeleteOnTermination=true）
bash scripts/aws_spot_launch.sh launch ap-southeast-3 c7i.16xlarge
```
记下输出的 `Instance ID`、`Public IP` 和 `SSH Command`（假设密钥为 `$EC2_KEY`，IP 为 `$EC2_IP`）。

### 2. 将私钥与 SourceForge 上传密钥传至远程内存盘（`/dev/shm`，不落盘！）
```bash
EC2_KEY="$HOME/.ssh/pixelos-ktm-builder-ap-southeast-3.pem"
EC2_IP="<你的实例公网IP>"

# 创建远程内存盘目录并上传全套 PixelOS 私钥
ssh -i "$EC2_KEY" "ubuntu@$EC2_IP" "mkdir -p /dev/shm/pixelos-keys && chmod 700 /dev/shm/pixelos-keys"
scp -i "$EC2_KEY" -r "$HOME/.pixelos-ktm-keys/"* "ubuntu@$EC2_IP:/dev/shm/pixelos-keys/"

# （可选）如需编完自动上传 SourceForge，同时上传 SF SSH 私钥到 /dev/shm/sf_key
scp -i "$EC2_KEY" "$HOME/.ssh/id_ed25519_sf" "ubuntu@$EC2_IP:/dev/shm/sf_key"
ssh -i "$EC2_KEY" "ubuntu@$EC2_IP" "chmod 600 /dev/shm/sf_key"
```

### 3. SSH 登录并在 `tmux` 中执行一键云端编译
```bash
ssh -i "$EC2_KEY" "ubuntu@$EC2_IP"

# 开启防断连会话
tmux new -s pixelos

# 如需自动镜像 BakaSU Manager，可先导出只读 GITHUB_TOKEN（可选）
# export GITHUB_TOKEN="ghp_..."
# 如 SourceForge 项目名不是 pixelos-ktm，可覆盖 SF_PROJECT=...

curl -fsSL https://raw.githubusercontent.com/pixelos-ktm/pixelos_ktm_manifest/seventeen/scripts/cloud_build_pixelos.sh \
  | bash -s -- user
```

脚本会自动完成：
1. 挂载 NVMe（如有）并安装 Ubuntu 24.04 构建依赖 + `git-lfs` + `repo`；
2. `repo init` PixelOS 17 (`seventeen`, `--git-lfs`) + 拉取 `pixelos-ktm/pixelos_ktm_manifest/ktm.xml`；
3. `repo sync -j8 --retry-fetches=5`（避免 AOSP 429 与 GitLab LFS 限流）；
4. 审计 `/dev/shm/pixelos-keys/*.x509.pem` 非 AOSP DN 并部署到 `vendor/lineage-priv/keys/`；
5. 执行 `breakfast ktm user && m pixelos -j$(nproc)`；
6. 自动跑完 **5 项出厂静态检查**：
   - 内核 `.config` 关键项 + `boot.img` `Linux version 6.6.164-android15-8-g...` 规范 GKI 校验；
   - `ro.system.build.fingerprint == ro.vendor.build.fingerprint` 与 `release-keys` 校验；
   - `odm/bin/hw/ufcsd` 存在性校验；
   - `product/framework/ims-ext-common.jar` 存在性校验；
   - 上游 `check_keys.py` 全量 APK/APEX 私钥签名校验；
7. 若存在 `/dev/shm/sf_key`，自动生成 PixelOS 17 OTA 元数据并上传 SourceForge；
8. 无论成功或失败，`trap EXIT` 都会自动 `shred` 销毁 `/dev/shm/pixelos-keys`、`vendor/lineage-priv/keys` 和 `/dev/shm/sf_key`。

### 4. 拉回产物并立刻销毁云端实例（防止忘关机计费！）
```bash
# 在本地工作机拉回 OTA 元数据（若云端已上传 SF）或刷机包与 fastboot 镜像
mkdir -p ~/pixelos-releases/v1
scp -i "$EC2_KEY" -r "ubuntu@$EC2_IP:~/pixelos/out/target/product/ktm/ota_meta" ~/pixelos-releases/v1/
scp -i "$EC2_KEY" \
  "ubuntu@$EC2_IP:~/pixelos/out/target/product/ktm/PixelOS_ktm-*.zip" \
  "ubuntu@$EC2_IP:~/pixelos/out/target/product/ktm/{boot,init_boot,vendor_boot,dtbo,recovery}.img" \
  ~/pixelos-releases/v1/

# 确认文件完整后，立刻销毁 Spot 实例并核查零残留 EBS 卷！
bash scripts/aws_spot_launch.sh terminate ap-southeast-3 "<Instance_ID>"
```

---

## 五、第三步：发布 OTA 元数据到 `pixelos-ktm/ota-info`

若尚未上传 SourceForge，可在本机手动运行：
```bash
SF_USER=serwelia SF_PROJECT=pixelos-ktm SF_KEY="$HOME/.ssh/id_ed25519_sf" \
  bash scripts/publish_ota_sf.sh ~/pixelos-releases/v1/PixelOS_ktm-17.0-*.zip --with-images --with-bakasu --with-nomount
```

确认 SourceForge 镜像校验通过（HTTP 200 且 `Content-Length` 匹配）后，将生成的 `ktm.json` 与更新日志推送到 `pixelos-ktm/ota-info`：
```bash
git clone https://github.com/pixelos-ktm/ota-info.git /tmp/pixelos-ota-info
cp ~/pixelos-releases/v1/ota_meta/ktm.json /tmp/pixelos-ota-info/ktm.json
# 编辑 /tmp/pixelos-ota-info/changelogs/ktm.md 写入本次更新日志
cd /tmp/pixelos-ota-info
git add ktm.json changelogs/ktm.md
git commit -m "ktm: Publish PixelOS 17 build ($(date -u +%Y-%m-%d))"
git push origin main
```

---

## 六、第四步：首次刷机（Clean Flash）与实机验收

> **注意**：从 YAAP 迁移到 PixelOS 17 + 全新签名私钥，**必须执行一次 Clean Flash（Format Data）**。刷前请务必备份重要数据。

### 1. Fastboot 刷入底包镜像 + Recovery Sideload
```bash
# 进入 fastbootd / bootloader
adb reboot bootloader

fastboot flash boot       ~/pixelos-releases/v1/boot.img
fastboot flash init_boot  ~/pixelos-releases/v1/init_boot.img
fastboot flash vendor_boot ~/pixelos-releases/v1/vendor_boot.img
fastboot flash dtbo       ~/pixelos-releases/v1/dtbo.img
fastboot flash recovery   ~/pixelos-releases/v1/recovery.img

# 重启进 PixelOS Recovery
fastboot reboot recovery
```
在 Recovery 中：
1. `Factory reset` -> `Format data/factory reset`；
2. `Apply update` -> `Apply from ADB`；
3. 电脑端执行：`adb sideload ~/pixelos-releases/v1/PixelOS_ktm-17.0-*.zip`；
4. 完成后 `Reboot system now`。

### 2. 开机后一键实机自检
开启 USB 调试后运行：
```bash
bash scripts/local_verify_device.sh check
```

逐项核对以下 **7 项验收红线**：
1. **语音通话回归（最高优先级）**：中国移动 5G NR SA 下拨出电话（保持 > 30s 不秒断）+ 他人呼入正常振铃接通，`logcat -b crash` 零 `org.codeaurora.ims` / `NoSuchMethodError`；
2. **分区指纹与内核规范**：
   - `ro.system.build.fingerprint` 与 `ro.build.fingerprint` / `ro.vendor.build.fingerprint` 完全一致；
   - `ro.build.tags=release-keys`、`ro.adb.secure=1`、`SELinux=Enforcing`；
   - `uname -r` 为规范 GKI **`6.6.164-android15-8-g2d6daf0b0524`**（无 `-4k`/`+`/`-dirty`）；
   - `/sys/kernel/security/lsm` 含 `baseband_guard`，`/dev/ntsync` 存在；
3. **快充协议与锁屏显示**：
   - `ps -A | grep ufcsd` 确认 `ufcsd` 正常运行；
   - 插原装 SUPERVOOC/UFCS 与 PD 头均正常快充，且锁屏准确显示“正在快速充电”；
   - `dmesg | grep "avc: denied"` 无 `vendor_sysfs_usb_supply` 或其他系统级拦截；
4. **人脸与指纹**：系统设置中正常录入并解锁原厂 OPLUS 人脸解锁（不与相机冲突）与超声波指纹；
5. **相机与显示**：
   - 默认 `Aperture` 简体中文界面、副摄切换与 4K 60fps 录像正常；
   - 设置 -> 显示 -> 刷新率（PixelOS 原生高级刷新率菜单）默认 120Hz 动态刷新率正常，可自由切换最高 165Hz；
6. **Play Integrity、BakaSU 与银行风控**：
   - 安装配套版本 BakaSU Manager，按需配置 SuSFS；
   - 在「设置 -> 开发者选项 -> Spoofing」导入 PIF JSON 与 Keybox（**勿与外置 `PlayIntegrityFork`/`TEESimulator` 双开**）；
   - 验证 Play Integrity 三绿（`BASIC + DEVICE + STRONG`）、Native Detector、恒生银行 (`com.hangseng.rbmobile`)；
7. **在线 OTA 验收**：设置 -> 系统 -> 系统更新（`net.pixelos.ota`）正常联网校验，无报错。

---

## 七、日常维护与后续发版同步流程（v2+）

每次准备编译新版本前，执行三步上游同步即可：
1. **触发内核自动同步**：打开 `pixelos-ktm/kernel_oneplus_sm8750` -> Actions -> 运行 `Sync Upstream Kernel & BakaSU Stack`（自动对齐最新 `LineageOS` 内核、BakaSU/SuSFS 与 GKI `CONFIG_LOCALVERSION`）；
2. **同步设备树上游**：将 `pixelos-ktm/device_oneplus_ktm` 和 `pixelos-ktm/device_oneplus_sm8750-common` 的 `seventeen` 分支 rebase 到最新 `LineageOS/lineage-24.0`；
3. **云端编译并发布**：重复第四、五步（同一套 `~/.pixelos-ktm-keys/` 私钥），手机直接在系统更新中在线流式 A/B 升级即可，无需双清！
