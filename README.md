# Codex 流量与额度 · macOS

在 Codex 右下角查看剩余额度、重置时间和今日外网流量。切到其他应用时自动隐藏，位置可拖动。用 Swift 和 AppKit 编写，支持浅色与深色外观。

[**下载 Mac 通用版**](https://github.com/sansanye2026-blip/CodexQuotaBar-Mac/releases/latest/download/CodexQuotaBar-Mac.zip) · [版本与校验值](https://github.com/sansanye2026-blip/CodexQuotaBar-Mac/releases) · [使用说明](docs/使用说明.md) · [Windows 独立版](https://github.com/sansanye2026-blip/CodexQuotaBar-Windows)

<p>
  <img width="182" alt="浅色额度与流量方块" src="docs/tile-light.png">
  <img width="182" alt="深色额度与流量方块" src="docs/tile-dark.png">
</p>

## 开始使用

1. 需要 macOS 13 或更高版本。先安装并登录 Codex 或包含 Codex 的 ChatGPT 桌面应用。
2. 解压下载包，将「Codex额度条.app」拖到应用程序文件夹并打开。支持 Apple 芯片和 Intel。更新时先退出旧版，替换原位置的应用，避免同时保留多个副本。
3. 切回 Codex。点百分比打开榜单，点流量看近七天明细，点底部状态重测网络。双击方块或点右上角刷新额度。右键可选择显示内容、主题和跟随目标。

此为个人开发的非官方工具，采用本地签名，未做 Apple 公证。若系统阻止打开，建议先核对下载来源和 SHA-256，或自行编译。仅点击切换模型需要授权辅助功能。登录自启可在系统设置的登录项中添加。

## 看清用量和模型差异

| 模型对比 | 用量明细 |
| --- | --- |
| ![Codex 模型对比](docs/models.png) | ![近七日流量](docs/usage.png) |

[世界排行预览](docs/world.png) · [收藏预览](docs/favorites.png)

预览图使用示例账户数据。通过 ⌘1 到 ⌘4 切换 Codex 模型、世界排行、我的收藏、用量明细。支持搜索、排序、筛选和收藏。可切换的模型取决于本机 Codex。榜单来自 [Artificial Analysis](https://artificialanalysis.ai/leaderboards/models)，评测费用与账户额度分别展示。

## 数据和隐私

- 每分钟向本机 Codex 查询额度，不发送对话。登录由 Codex 自己处理。账号返回哪些周期就显示哪些。
- 系统直连约每 5 秒采样。二猫云或 Clash Verge 的本地控制器可用时，约每 250 毫秒采集代理出站计数。排除局域网、回环与代理入口。极短连接、共享进程、系统权限与控制器状态都可能影响结果，流量数值仅供估算。
- 网络检测会访问 OpenAI 相关服务，只反映基础连通性。打开榜单时按需向数据源核对，缓存有效期为 12 小时。
- 偏好由 macOS 保存。按日汇总和榜单缓存位于本机 `~/Library/Application Support/CodexQuotaBar/`。提交问题时请勿附带账号文件、代理密钥或聊天记录。

## 从源码构建

需要包含 macOS 26 SDK 的 Xcode 或命令行工具。在仓库根目录执行以下命令。

```bash
bash src/build.sh "$PWD/build"
bash tests/traffic-regression.sh
open "build/Codex额度条.app"
```

构建脚本编译两个架构、运行内置回归并验证本地签名。[离线流量回归](tests/traffic/README.md)使用合成流量，覆盖短连接、重复记录、进程归属和极端计数。[性能与验证](docs/验证记录.md)列有实测口径与限制。
