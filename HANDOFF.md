# PixelOS 17 (`pixelos-ktm`) 运维交接与全流程操作手册 (`HANDOFF.md`)

> 最后更新：**2026-12-30**  
> 目标设备：OnePlus Ace 6（`ktm` / `PLQ110` / `OP6113L1`，Qualcomm SM8750 6+2 Oryon）  
> 目标系统：PixelOS 17.2（Android 17 QPR2，`seventeen-qpr2` 分支，`CP4A.261205.010`）  
> 本地工作目录：`/home/meanlint/文档/pixelos`  
> 主下载与 OTA CDN：**Cloudflare R2** — `https://pixelos.929652.xyz/`（备用镜像：SourceForge `pixelos-ktm`）

---

## 一、仓库体系与当前生产状态

所有仓库完全独立于历史 `yaap-ktm` 组织，**上游保持 100% 零分叉**（不 fork `frameworks/base`、`vendor/lineage`、`vendor/custom`、`device/lineage/sepolicy`、`hardware/oplus`）。

| 仓库 | 分支 | 当前基线 / 关键提交 | 职责与核心改动 |
| :--- | :--- | :--- | :--- |
| `pixelos-ktm/device_oneplus_sm8750-common` | `seventeen-qpr2` | `d3dc97e`（基于 `LineageOS/lineage-24.0@847d661973`） | `libperfmgr` Power HAL + 5 套 ADPF PID 控帧（含 `persist.vendor.powerhal.disable` 无损让位开关）；Skia Graphite Vulkan 合成器（含预编译管线缓存）；Android 17 原生 Rust `mmd` 三层 ZRAM（75% 内存、`lz4` 主 + 闲时 `zstd` 重压 + 2 GiB 加密回写盘、每日 1 GiB 限写）；mTHP 64KB (`always`) + 16KB (`madvise`)；全动态分区 EROFS（`lz4hc,9` + 块级去重）；`/data` F2FS `atgc,gc_merge`；MGLRU `min_ttl_ms=1000` + `cgroup/system/memory.min=384 MiB`；`oryon` CPU 变体 + `dalvik.vm.isa.arm64.features=runtime` HWCAP（保持 `armv8-2a-dotprod` 兼容闭源 vendor 非 PAC）；12/16GB Dalvik Heap + 核心 UI `speed` AOT；`bbr3` 优先与 Wi-Fi 7 `11BE` 热点；自研 `android.hardware.health-service.oplus`（直读 `battery_soh` 与真实循环次数）；OPLUS 快充节点与 SELinux；原厂人脸解锁（禁用 `ParanoidSense`）；已合入上游 `847d661973` RKP hostname 同步；**显式修复 `TARGET_KERNEL_CLANG_AUTOFDO_PROFILE` 缺少 `android/` 前缀（已在 `17.2` 整包正式生效）** |
| `pixelos-ktm/device_oneplus_ktm` | `seventeen-qpr2` | `85e6c56`（基于 `LineageOS/lineage-24.0@1d388ce`） | `custom_ktm.mk`（已清理重复 RKP 属性）、全分区 `release-keys` 指纹对齐、单设备 `TARGET_OTA_ASSERT_DEVICE := OP6113L1`、ColorOS 16 原厂 `odm/bin/hw/ufcsd`、Ace 6 Aperture 多摄与 4K60 overlay、`PixelOSUpdaterOverlayKtm`（`net.pixelos.ota`，下载页指向 `pixelos.929652.xyz`）、`PixelOSThemingDefaultsOverlayKtm`（修复首次开机 Monet 默认 `home_wallpaper` 动态取色） |
| `pixelos-ktm/kernel_oneplus_sm8750` | `seventeen-bakasu` | `ecfd30df40` | `6.6.164-android15-8-g2d6daf0b0524`（标准 Android 15 GKI KMI 命名，无 `-4k`/`+`/`-dirty`）；Clang ThinLTO + **真 AutoFDO** (`android/gki/aarch64/afdo/kernel.afdo`) + link-time MLGO + `-mtune=oryon-1`；BakaSU v1.0.0 (`177b0144`) + SuSFS (`7717325`) + NoMount v2.4.1 (`cba19ac`) + Baseband Guard + 隐蔽加固 + BORE 6.6（内联 KMI-safe KABI 槽）+ ADIOS + BBRv3 + `fq` + NTSync + Droidspaces (`c071f8a`) + AmneziaWG + zstd 1.5.7；通过 GitHub Actions 自动同步上游（上游构建仓 `meanlint/oneplus-ace6-ktm-bakasu-kernel@a62b2fe`） |
| `pixelos-ktm/pixelos_ktm_manifest` | `seventeen-qpr2` | 本手册所在仓 | `ktm.xml`（显式补回 `remote="lineageos"` 并保持 `LineageOS/android_hardware_oplus@lineage-24.0`，避开 `PixelOS-AOSP/android_hardware_oplus` 的 `genfscon /proc/sys/walt` 冲突）、`cloud_build_pixelos.sh`（**8 项硬门禁含 AutoFDO 强制门禁 + `SKIP_SYNC=1` 断点续编 + `TheMuppets@lineage-24.0` QPR2 幂等兼容修补**）、`publish_ota_r2.sh`（`MAX_KEEP_ROMS=2`）、`gen_ota_json.py`（自动按包名识别 `17.2`/`17.0` 版本）、`aws_spot_launch.sh`、`local_verify_device.sh`、`gen_pixelos_keys.sh`、`publish_ota_sf.sh`（备用） |
| `pixelos-ktm/ota-info` | `main` | `2183898` | `ktm.json`（`version: "17.2"`）、`changelogs/ktm.md`、`web/index.html`（双语自动同步下载门户，部署到 Cloudflare R2 `https://pixelos.929652.xyz/`） |

### 当前线上正式版本
- **文件名**：`PixelOS_ktm-17.2-20261230-1115-UNOFFICIAL.zip`（Android 17 QPR2 / `CP4A.261205.010` / 安全补丁 `2026-12-05`）
- **大小**：`4,175,932,693` 字节（约 3.89 GiB）
- **SHA-256**：`ff8b32c154ee9eb8c3671af38ba93f97188682d52a4879a3113cb6d92a29e220`
- **下载门户**：`https://pixelos.929652.xyz/`
- **配套组件**（按短 commit SHA 标识）：
  - BakaSU Manager：`BakaSU_v1.0.0_35354-arm64-v8a-release_177b0144.apk`
  - NoMount Metamodule：`NoMount-v2.4.1-dev-cba19ac-918-arm64.zip`
- **实机验证状态**：`17.0 → 17.2` **无损在线流式 Virtual A/B OTA 实测一次通过**，10/10 PASS（0 崩溃、0 AVC 拒绝；含首次整包真 AutoFDO 内核、Android 17 `MemoryLimiter` 实机激活 `10G/5G` @ 16GB / `8G/4G` @ 12GB、Skia Graphite、Rust `mmd` 三层 ZRAM、mTHP 64KB、MGLRU、EROFS、F2FS、BBRv3+fq、ADIOS、BORE、SOH 96%/197 循环、音频/相机/IMS/WFD/人脸/指纹）。
- **R2 留存与 AWS 审计**：R2 桶保留 `2 / 2` 个 ROM（`17.0` `20261215-1542` + `17.2` `20261230-1115`）；AWS `ap-southeast-3` 确认 `0/0/0/0/0` 零残留。
- **固件防回滚（ARB）提示**：包内附带的 `PLQ110_16.0.10.500(CN01)` 固件中 `xbl_config` 为 **`ARB = 1`**（其余分区为 `0`），已在下载门户以中英双语标注。
- **历史 `seventeen`（17.0）分支**：3 个仓库的 `seventeen` 分支保持原样作为归档基线。

---

## 二、重装系统 / 新 btrfs 工作站恢复指南

> **重要警告：`~/.pixelos-ktm-keys/`（184 个文件，`CN=PIXELOS-KTM`）已投入生产并签发全部正式版！**  
> **新系统上绝对不要重新运行 `gen_pixelos_keys.sh`！** 一旦更换私钥，已安装用户将无法无损在线 A/B OTA 升级。请务必从备份压缩包原样恢复。

### 1. 软链接审计结论（2026-12-29）
经 `find ... -type l` 全量核查，以下目录均含 **0 个软链接**，迁入新 btrfs 分区无需手动重建任何 `ln -s`：
- `~/文档/pixelos-ktm`（含 4 个 Git 仓库与文档）
- `~/.pixelos-ktm-keys`
- `~/.ssh`、`~/.aws`、`~/.config/gh`、`~/.android`

> 备份时将私钥与凭证目录打成 `.tar.gz` 仅为了在 exFAT 移动硬盘上无损保留 Unix 权限位（`0700` / `0600`）。

### 2. 安装基础命令行工具
以 Arch Linux 为例（Ubuntu/Debian 请对应换用 `apt`）：
```bash
sudo pacman -S --needed git github-cli aws-cli-v2 android-tools openssl python rsync openssh curl tmux jq
```

### 3. 恢复私钥与凭证（保留 `0700`/`0600` 权限）
假设移动硬盘挂载在 `/run/media/$USER/Ventoy/pixelos-ktm-backup-20261229/`：
```bash
BACKUP="/run/media/$USER/Ventoy/pixelos-ktm-backup-20261229"

# 1) 校验压缩包完整性
(cd "$BACKUP/secrets" && sha256sum -c SHA256SUMS.txt)

# 2) 原样解包至 $HOME（-p 保留原始 Unix 权限位）
tar -xzpf "$BACKUP/secrets/pixelos-ktm-home-secrets-20261229.tar.gz" -C "$HOME"

# 3) 兜底确保敏感目录与私钥权限严格正确
chmod 700 "$HOME/.pixelos-ktm-keys" "$HOME/.ssh" "$HOME/.aws" 2>/dev/null || true
chmod 600 "$HOME/.pixelos-ktm-keys/"*.pk8 "$HOME/.pixelos-ktm-r2.env" \
  "$HOME/.ssh/id_ed25519_sf" "$HOME/.ssh/pixelos-ktm-builder-ap-southeast-3.pem" \
  "$HOME/.aws/credentials" "$HOME/.android/adbkey" "$HOME/.config/gh/hosts.yml" 2>/dev/null || true
```

### 4. 恢复工作目录
方式 A（推荐，直接从备份拷贝并修复 exFAT 丢失的可执行位）：
```bash
mkdir -p "$HOME/文档/pixelos-ktm"
rsync -rt "$BACKUP/workspace/" "$HOME/文档/pixelos-ktm/"
chmod +x "$HOME/文档/pixelos-ktm/pixelos_ktm_manifest/scripts/"*.sh \
         "$HOME/文档/pixelos-ktm/pixelos_ktm_manifest/scripts/gen_ota_json.py"
# 若 exFAT 导致 git 检测到 filemode 差异，可在各仓库内执行：
for d in device_oneplus_ktm device_oneplus_sm8750-common pixelos_ktm_manifest ota-info; do
  git -C "$HOME/文档/pixelos-ktm/$d" checkout -- .
done
```
方式 B（如果只想用最新远端代码）：直接从 `https://github.com/pixelos-ktm/` `git clone` 4 个仓库（`device_oneplus_ktm`、`device_oneplus_sm8750-common`、`pixelos_ktm_manifest` 的 `seventeen` 分支，以及 `ota-info` 的 `main` 分支），并从 `workspace/` 拷回顶层 `LONG_TERM_PLAN.md` 与 `FEATURES_VS_UPSTREAM.md`。

### 5. 逐项验收恢复状态
```bash
# 签名密钥 DN（必须显示 O=PIXELOS-KTM / CN=PIXELOS-KTM）
openssl x509 -in "$HOME/.pixelos-ktm-keys/releasekey.x509.pem" -noout -subject -dates

# GitHub CLI & AWS CLI
gh auth status
aws sts get-caller-identity

# Cloudflare R2 连通性与存储桶内容（确认 <= 2 个 ROM ZIP）
(
  set -a; source "$HOME/.pixelos-ktm-r2.env"; set +a
  export AWS_DEFAULT_REGION=auto
  aws s3 ls "s3://$R2_BUCKET/ktm/" --endpoint-url "$R2_ENDPOINT"
)
```

---

## 三、签名私钥安全规范（已生成，永久沿用）

- 本地路径：`~/.pixelos-ktm-keys/`（184 文件，包含 AVB、12 个基础密钥与全量 Mainline APEX 覆盖证书，`CN=PIXELOS-KTM`，非 AOSP 默认 DN）。
- **严禁提交到任何 Git 仓库**。
- 云端编译时仅上传至远程内存盘 `/dev/shm/pixelos-keys/`，构建脚本退出时 `trap EXIT` 自动 `shred` 销毁。
- **仅在从零开新组织时**才使用 `scripts/gen_pixelos_keys.sh` 生成新密钥。

---

## 四、AWS Spot 云端编译（每次编译流程）

### 0. 编译前强制前置检查
1. **检查内核上游**：对比 `meanlint/oneplus-ace6-ktm-bakasu-kernel` 与 `LineageOS/android_kernel_oneplus_sm8750` 是否有新提交；若有，先在 `pixelos-ktm/kernel_oneplus_sm8750` 触发 Actions `Sync Upstream Kernel & BakaSU Stack` 并等待全绿。
2. **检查设备树上游**：按需将 `device_oneplus_ktm`、`device_oneplus_sm8750-common` rebase 到最新 `LineageOS/lineage-24.0`。

### 1. Spot 实例选型与存储架构铁律
- 优先区域：`ap-southeast-3`（Spot 额度 64 vCPU），实例类型严格按顺序尝试：
  1. `c7i.16xlarge`（64 vCPU / 128 GiB RAM）
  2. `m7i.16xlarge`（64 vCPU / 256 GiB RAM）
  3. `m7i.12xlarge`（48 vCPU / 192 GiB RAM）
  4. `i7i.12xlarge`（48 vCPU / 384 GiB RAM + 本地 NVMe）
- **最小系统盘 + 独立外置数据盘**：
  - 实例根盘约 **30 GB gp3**（`DeleteOnTermination=true`，仅放 OS 与依赖）；
  - 源码与产物目录 `~/pixelos` 必须挂载在**同 AZ 独立创建的 550 GB gp3 外置 EBS 数据卷**（`4000 IOPS / 500 MB/s`，`DeleteOnTermination=false`），若被 Spot 回收可在同 AZ 开新机秒级挂卷续编。

```bash
bash scripts/aws_spot_launch.sh prices
bash scripts/aws_spot_launch.sh quotas ap-southeast-3
bash scripts/aws_spot_launch.sh launch ap-southeast-3 c7i.16xlarge
```

### 2. 上传密钥到远程内存盘 `/dev/shm` 并执行编译
```bash
EC2_KEY="$HOME/.ssh/pixelos-ktm-builder-ap-southeast-3.pem"
EC2_IP="<你的实例公网IP>"

ssh -i "$EC2_KEY" "ubuntu@$EC2_IP" "mkdir -p /dev/shm/pixelos-keys && chmod 700 /dev/shm/pixelos-keys"
scp -i "$EC2_KEY" -r "$HOME/.pixelos-ktm-keys/"* "ubuntu@$EC2_IP:/dev/shm/pixelos-keys/"
# 可选：若由云端直传 R2，请将最小权限 ~/.pixelos-ktm-r2.env 上传至 /dev/shm/（退出后记得 shred）
# 若走备用 SourceForge，可上传 ~/.ssh/id_ed25519_sf 到 /dev/shm/sf_key（chmod 600）
```

在实例内开 `tmux` 执行：
```bash
tmux new -s pixelos
curl -fsSL https://raw.githubusercontent.com/pixelos-ktm/pixelos_ktm_manifest/seventeen-qpr2/scripts/cloud_build_pixelos.sh \
  | bash -s -- user
```
（注：如挂卷断点续编且无需重复 `repo sync`，可在脚本前加 `SKIP_SYNC=1`。）

`cloud_build_pixelos.sh` 内置 **8 项出厂强制门禁**：
1. 内核 `.config` 关键项 + **AutoFDO `kernel.afdo` 与 `-fprofile-sample-use` 硬门禁**（`0bf8bf4`）+ `boot.img` 标准 GKI banner；
2. `ro.system.build.fingerprint` 与 `ro.vendor.build.fingerprint` 及 `release-keys` 一致性；
3. `odm/bin/hw/ufcsd`、`android.hardware.health-service.oplus`、`product/framework/ims-ext-common.jar` 存在性；
4. `system`/`system_ext`/`product` 为 `EROFS` 且 `/data` 启用 `atgc,gc_merge`；
5. `libperfmgr` Power HAL 全量 `DT_NEEDED` 依赖审计、Skia Graphite、`init.oplus_memory.rc`、`PixelOSThemingDefaultsOverlayKtm`；
6. Rust `mmd` ZRAM、`ro.lmk.*` PSI、Dalvik Heap 与 ART `runtime` HWCAP 属性；
7. 非 PAC `bionic` 安全审计（检查 `linker64`/`surfaceflinger` 无 `PAC`，避免闭源 `nrmodeswitcher` 崩溃）；
8. 上游 `check_keys.py` 全量私钥签名校验。

### 3. 省流原则与零残留销毁
- **绝不从 AWS 拉回 GB 级刷机包/镜像**（规避 \$0.09/GB 出口流量费）：编完在 EC2 上直传 Cloudflare R2 并验证 HTTP 200 / Range 206，本地仅拉回极小的 `ota_meta/` 元数据；如需本地留存大文件，一律从免费的 `https://pixelos.929652.xyz/ktm/` 下载。
- **发布校验完毕后立刻同时销毁 Spot 实例与外置 550 GB EBS 数据卷**，并用 `describe-instances` / `describe-volumes` / `describe-addresses` / `describe-snapshots` / `describe-spot-instance-requests` 确认 **0/0/0/0/0 零残留**。

---

## 五、发布到 Cloudflare R2 CDN 与 `ota-info`

### 1. 主托管：Cloudflare R2（`https://pixelos.929652.xyz/`）
> **容量硬铁律**：R2 存储桶 `pixelos-ktm` 内 **`PixelOS_ktm-*.zip` 严格不得超过 2 个**（确保永久落在 10 GB 免费额度内）。`scripts/publish_ota_r2.sh` 已内置 `MAX_KEEP_ROMS=2` 自动清理与数量断言。

```bash
# 从 ~/.pixelos-ktm-r2.env 读取凭证，并发上传 ROM、可选 5 个 Fastboot 镜像、同域 ota.json 与 changelog.md，
# 自动校验 HTTP 200 / Content-Length / Range 206，并强制只保留最新 2 个 ROM ZIP
CHANGELOG_PATH="$HOME/文档/pixelos/ota-info/changelogs/ktm.md" \
  bash scripts/publish_ota_r2.sh <PixelOS_ktm-17.2-YYYYMMDD-HHMM-UNOFFICIAL.zip> --with-images
```

若更新了双语下载门户 `ota-info/web/index.html`，同步上传至桶根目录（设为 `no-cache`）：
```bash
(
  set -a; source "$HOME/.pixelos-ktm-r2.env"; set +a
  export AWS_DEFAULT_REGION=auto
  aws s3 cp "$HOME/文档/pixelos/ota-info/web/index.html" "s3://$R2_BUCKET/index.html" \
    --endpoint-url "$R2_ENDPOINT" --content-type "text/html; charset=utf-8" --cache-control "no-cache"
)
```

随后将新的 `ktm.json` 与更新后的 `changelogs/ktm.md` 推送到 `pixelos-ktm/ota-info` `main` 分支：
```bash
cp <ota_meta>/ktm.json "$HOME/文档/pixelos/ota-info/ktm.json"
cd "$HOME/文档/pixelos/ota-info"
git add ktm.json changelogs/ktm.md web/index.html
git commit -m "ktm: Publish PixelOS 17.2 build ($(date -u +%Y-%m-%d))"
git push origin main
```

### 2. 备用托管：SourceForge（`publish_ota_sf.sh`）
仅在需要双镜像备份且 SourceForge FRS SSH 可用时执行：
```bash
SF_USER=serwelia SF_PROJECT=pixelos-ktm SF_KEY="$HOME/.ssh/id_ed25519_sf" \
  bash scripts/publish_ota_sf.sh <PixelOS_ktm-17.0-*.zip> --with-images --with-bakasu --with-nomount
```

---

## 六、刷机与实机验收（Clean Flash / 在线 OTA）

- **首次刷入**（从其他 ROM 迁移）：`fastboot flash` 5 个镜像（`boot`、`init_boot`、`vendor_boot`、`dtbo`、`recovery`）→ `fastboot reboot recovery` → Format data → `adb sideload PixelOS_ktm-17.0-*.zip`。
- **同私钥后续版本更新**：直接通过系统「设置 -> 系统 -> 系统更新（`net.pixelos.ota`）」在线流式 Virtual A/B 升级，无需清数据。
- **开机后一键自检**：
  ```bash
  bash scripts/local_verify_device.sh check
  ```
  重点确认：5G NR SA 语音通话无 `org.codeaurora.ims` 崩溃、分区指纹一致与 `release-keys`、规范 GKI `uname -r`、`ufcsd` 快充与 `health-service.oplus` SOH/循环数、原厂人脸与指纹、`Aperture` 4K60 与 165Hz 刷新率、Skia Graphite Vulkan、`libperfmgr` ADPF、Rust `mmd` 三层 ZRAM、mTHP 64KB、MGLRU、`bbr3+fq`/`adios`/`sched_bore`、AutoFDO 构建日志/镜像验证及在线 OTA 联网校验。

---

## 七、日常月度迭代流程

1. 触发 `pixelos-ktm/kernel_oneplus_sm8750` Actions `Sync Upstream Kernel & BakaSU Stack` 同步最新 LTS/ASB 内核与 BakaSU/SuSFS；
2. 将 `device_oneplus_ktm` 与 `device_oneplus_sm8750-common` 的 `seventeen` 分支 rebase 到最新 `LineageOS/lineage-24.0`；
3. 按第四、五步云端编译（沿用同一套 `~/.pixelos-ktm-keys/`）、过 8 项硬门禁（含 AutoFDO）、直传 Cloudflare R2（保持 `<= 2` 个 ROM 包）、更新 `ota-info` 与下载门户、销毁 AWS 资源确认 `0/0/0/0/0`；
4. 实机无损在线 OTA 验收后发布更新日志（对外页面与更新日志统一用构建日期如 `2026-12-15`，不使用 `v1/v2/v3` 标签）。
