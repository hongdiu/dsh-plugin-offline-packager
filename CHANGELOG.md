# 变更记录

## 1.0.0 — 2026-12-09

首个公开版本。

- 支持一次打包一个或多个 dsh 插件，插件清单靠扫描 `payload/plugins/` 得出，脚本里不写任何插件名。
- 驱动（需要装到插件目录之外的本地二进制）改为读 `payload/drivers/<目录>.json` 描述，
  字段覆盖安装位置、版本自检、工具集自检、登录自启、停止命令、必须随包的文件清单。
- 三层校验：载荷结构与依赖内嵌检查 → 在真实宿主解析链下真实 import 一次 →
  把产出的 zip 解到干净目录做冷安装并跑 `verify.ps1`。
- `verify.ps1` 能区分「profiles 层的包」与「客户端 asar 内置的 client 包」，
  后者通过注册表 `InstallLocation` / 运行中进程路径定位，装在非默认盘也能找到。
- `check_payload.mjs` 增加：空依赖目录判失败；`main` 以 `.node` 结尾时校验文件真实存在。
- 已知坑全部写进 `references/mechanism.md`，包括 zip 排除规则误伤 `node_modules/*/dist`、
  测试目录里的 junction 会删到真实依赖、`.ps1` 缺 BOM 导致语法错误等。
