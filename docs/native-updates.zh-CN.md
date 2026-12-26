# D1V 原生桌面更新

## 部署与发布

后端使用 d1v_sever 的 self-hosted 部署。包含更新路由和 Compose 配置的提交合入部署分支后，在服务端仓库根目录运行 `bash deploy/self-hosted-deploy.sh --skip-migrate`。发布包由单独脚本管理，日常发版无需重启 API。

更新接口为 `https://api.d1v.ai/api/desktop/updates/{macos|windows}`。容器只读挂载宿主机 `/opt/d1v/backend-admin/desktop-updates`。按平台优先读取 `macos-stable.json` 或 `windows-stable.json`。没有清单时从 d1vai/d1vai_app 最近 100 条 GitHub Releases 查找稳定原生包，缓存五分钟。没有可用版本时返回 204。已发布清单优先于后续 GitHub 发布，每次发版都要更新清单。

1. 提升三段式版本号。Mac 修改 apple/project.yml 中的 MARKETING_VERSION 和构建号。Windows 使用 winui/scripts/release.ps1 的签名配置。商店版本仍由商店分发。未集成更新检查的旧版需手动升级一次。
2. 修改 ReleaseTour/pages.json 的中英文文案和图标。media 可省略，或填写同目录下的图片、GIF、H.264 MP4 文件名。内容随包发布。新安装记录版本，后续升级自动显示，点“开始”后记为已读。Mac 应用菜单和 Windows 账户菜单可重新查看。
3. 在对应平台安装 Python 3、requests、python-dotenv 和 OpenSSH 客户端。默认从相邻服务端仓库的 .env.production 或进程环境读取 BACKEND_ADMIN_STORAGE_PROVIDER_API_BASE_URL 和 BACKEND_ADMIN_STORAGE_PROVIDER_ADMIN_API_KEY。只在受信发布机配置，可用 --env-file 指定路径。密钥仅发送给 storage.d1v.ai 的上传接口。
4. 在 d1vai_app 根目录运行对应命令。将 USER@HOST 替换为 self-hosted 部署主机。默认构建两个架构并上传公开文件。省略 --activate 时只输出本地清单，线上版本不变。不要上传未准备公开的包。

```sh
python3 scripts/desktop_release.py macos 2.0.1 --activate USER@HOST
python scripts/desktop_release.py windows 2.0.1 --thumbprint CERT_THUMBPRINT --activate USER@HOST
```

- 默认 `forceUpdate: false`。加 `--force-update` 后，客户端在安装包校验完成后弹出必需更新提示，仍可等待正在执行的工作完成。此字段控制已启用自动更新的客户端交互，不能强制离线用户联网。
- 默认全球走 Storage。需要海外 GitHub 分流时，先用原有打包脚本生成安装包并上传到对应 GitHub 稳定标签 macos-vX.Y.Z 或 windows-vX.Y.Z。再使用 `--no-build --github` 发布同一批包。脚本匿名下载逐个核对 SHA-256。Cloudflare 的 CF-IPCountry 为 CN 时只返回 Storage 链接，其他地区返回已核验的 GitHub 链接。
- Mac 文件为 D1V-AppleSilicon.dmg、D1V-Intel.dmg，Windows 为 D1V-Setup-x64.exe、D1V-Setup-arm64.exe。不能使用 --app-only 分发。稳定通道启用时要求两个架构齐全。
- 官网 `/download/mac` 对中国大陆访客使用写死的 Storage 链接。每次激活稳定版后，把脚本输出的两个链接更新到 d1vai 仓库的 `app/routes/download_.mac.ts` 并推送，否则大陆用户仍会下载到旧版。
- 发布前用空的 `D1V_LOCAL_HOME` 启动一次应用。开发机上的 d1vd 常驻，只有全新目录才能发现首次启动的问题。
- 隔离测试可加 `--channel preview-<32位小写十六进制随机串> --arch arm64`，仅向带相应 channel 查询参数的测试构建提供更新。预览通道隔离推送范围，文件仍可公开下载。
- 激活前可备份宿主机原清单。回滚时原子恢复原清单，已下载的包仍可能安装。已升级用户需要更高版本的修复包。

## 安卓

安卓版不用这套脚本：合并到 `main` 后由 GitHub Actions 自动打包发布，接口 `/api/desktop/updates/android` 直接读取各次发布，见 `native/android/README.md` 的 Releases 一节。更新内容写在 `whats_new.json`，强制更新改 `gradle.properties` 里的 `d1vUpdateRequired`。

大陆下载：后端发现新的安卓版本后，自己下载、核对 SHA-256 并上传到 D1V Storage（链接记在宿主机 `desktop-mirrors/`）。大陆访客的更新接口和官网下载按钮返回镜像链接，GitHub 作备用；上传失败会在十分钟后重试，期间仍给 GitHub 链接。无需手动操作。

不发新版也要强制时，把接口当前返回的 JSON 存成宿主机 `desktop-updates/android-stable.json`，把 `requiredCode` 改为最低可用的版本号（code）。该文件存在时会挡住之后的新版本，用完删除。

## 验收

核对接口的 version、forceUpdate、installers、size、sha256、url。在旧版测试机检查下载、忙碌提示、取消等待、空闲重启、说明翻页和再次启动不再弹出。直装版约每四小时检查一次，更新就绪后账户上方显示入口。
