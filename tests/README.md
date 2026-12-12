# 验证

在仓库根目录执行。构建时会自动运行内置的离线自测。独立的[流量回归](traffic/README.md)使用合成系统与代理数据。

```bash
bash src/build.sh "$PWD/build"
bash tests/traffic-regression.sh
```

原生 UI 测试需要已登录的 macOS 图形会话。运行时会短暂显示测试面板，使用模拟数据，不发送消息、不点击真实对话。结果保存在临时目录的 interaction-report.json。

```bash
report="$(mktemp -d)"
"build/Codex额度条.app/Contents/MacOS/CodexQuotaBar" --cost-interaction-test "$report"
cat "$report/interaction-report.json"
```
