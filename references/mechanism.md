# 机制与坑（写给下一次维护的人）

这份文档解释"为什么脚本要这么写"。脚本本身不含插件名，靠扫描目录工作；
理解下面几条，换任何插件都不会翻车。

## 一、dsh 怎么加载一个插件

```
<DSH_HOME>/profiles/<profile>/
├─ package.json          ← 加载的唯一依据
│  ├─ dependencies       ← 插件清单（出现在设置→插件里）
│  └─ dsh.profile.bundles ← 启动时按这个数组逐个加载
└─ node_modules/
   ├─ <插件名>/           ← 插件本体（含它自己的依赖）
   └─ ...
```

要点：

- `dependencies` 只影响"列表里能不能看到"，`bundles` 才决定"会不会加载"。
  只写前者 → 装完看不到插件；这是排障第一顺位。
- 插件是 **cordis 插件**：入口导出 `name` / `apply`（可选 `inject`），
  并且 `package.json` 里有 `dsh.bundle.patch` 指向一个 `cordis.patch.yml`。
  少了这些，放进 `node_modules` 也不会被当成插件。
- 插件加载发生在**客户端启动时**，所以装完必须完全退出（含托盘）再启动。

## 二、依赖解析的两层结构

`<DSH_HOME>/profiles/node_modules/` 是"父级拦截层"，宿主自己的公共包（`@deepseek-ai/dsh-*`、
cordis 等）放在这里。Node 解析时先看 `profiles/<profile>/node_modules/<插件>/node_modules`，
再往上看 `profiles/node_modules`，所以：

| 依赖类型 | 应该放哪 | 结果 |
|---|---|---|
| 插件私有依赖（zod、xlsx、patchright…） | 打进插件自己的 `node_modules` | 用插件自带的版本 |
| 宿主公共包（`@deepseek-ai/dsh-tools` 等，写在 `peerDependencies`） | **不放**，由宿主提供 | 与宿主共用一个实例 |

把 peer 打进包里 → 同一个库出现两个实例 → cordis 的服务注册/依赖注入会错乱，
症状通常是"功能静默失效"，比报错更难查。`check_payload.mjs` 专门有一条检查这个。

## 三、为什么要 `--legacy-peer-deps` 和临时删 devDependencies

- `--legacy-peer-deps`：npm 7+ 默认会把 `peerDependencies` 也装上，那正是我们**不要**的宿主包。
- 有些插件是从工作区里发出来的，`devDependencies` 里有 `workspace:*` 之类的内部包，
  npm 上根本不存在，会导致整个 `npm install` 失败。
  做法：临时删掉 `devDependencies` → 装依赖 → 把原 `package.json` 还原。
  **还原这一步不能忘**，否则包里少了字段，宿主读起来可能行为不一致。

## 四、驱动（需要本地二进制的插件）

以 `cua-driver` 为例：`dsh-computer-use` 插件本身只是"调用方"，
真正操作桌面的是 `cua-driver.exe`（Rust 写的），装在 `%USERPROFILE%\.cua-driver\packages\current`。
它必须随包分发，因为离线机器没法在线装。

驱动用 `payload/drivers/<目录>.json` 描述，脚本按描述处理，不写死任何路径或命令：

| 字段 | 用途 |
|---|---|
| `target` | 装到哪（支持 `%USERPROFILE%` 这类环境变量） |
| `exe` | 主程序名 |
| `neededBy` | 哪些插件需要它；只装了别的插件时跳过 |
| `versionArgs` / `versionMatch` / `versionExpect` | 版本自检 |
| `listToolsArgs` / `requiredTools` | 能力清单自检（缺工具说明版本不匹配） |
| `autostartEnableArgs` / `autostartKickArgs` / `autostartDisableArgs` / `stopArgs` | 登录自启与守护进程管理 |
| `files` | 必须随包携带的文件清单，校验会逐个查 |

`cua-driver` 的额外事实：
- 提供 14 个工具，关键是 `get_window_state` / `click` / `type_text` / `press_key` / `scroll` /
  `launch_app` / `start_session` / `zoom` / `move_cursor`。
- 默认开启匿名遥测（会尝试访问 GitHub），离线机上会静默失败，不影响功能；
  想去掉执行 `cua-driver.exe telemetry disable`。
- 官方 README 标注 Windows 平台为 BLOCKED（逻辑覆盖但作者没做真机验收），
  所以"能不能用"必须在目标机上实测，别只看测试绿。

## 五、踩过的坑（都已在脚本里处理，改脚本时别改回去）

1. **PowerShell 5.1 按 ANSI 读没有 BOM 的 `.ps1`**
   中文注释会被当成 ANSI 字节，把字符串截断成语法错误。
   → 三个 `.ps1` 必须存成 UTF-8 **带 BOM**。`.cmd` 相反：cmd 对 BOM 敏感，必须纯 ASCII。

2. **打包排除规则不能按目录名全局匹配**
   曾把"排除 `dist` 目录"写成全局规则，结果 `node_modules/*/dist/index.js` 这些**真实运行文件**
   被一起排除，zip 少了 453 个文件，装到离线机必然缺依赖。
   → 只排除根目录的 `dist`；并且测试里有一条"zip 文件集合必须与 MANIFEST 完全对应"兜住。

3. **删除测试目录可能被安全软件/安全策略拦截**
   拦掉之后 `rm -rf` 看着执行成功，其实没删，测试就跑在上一轮残留上 → 假通过。
   → 每轮用独立的 `_test/run-<时间戳>-<pid>` 目录，删除只做尽力清理，正确性不依赖删除成功。

4. **测试目录里有指向真实宿主 `node_modules` 的 junction**
   递归删除会顺着链接把真实依赖删掉。
   → `scripts/purge.mjs` 先只摘链接本身，再删目录树。

5. **MANIFEST.json 不能包含自己的哈希**
   做"zip 与清单一致"的比对时要单独看 MANIFEST 在不在包里，不能要求它出现在自己的文件列表里。

6. **zip 必须有单一顶层目录**
   否则用户解压时文件散落一地，双击 `install.cmd` 找不到 `payload`。

## 六、怎么确认插件真的被加载了

1. 设置 → 插件，看列表里有没有、是不是启用；
2. 看 `node_modules/<插件名>` 是不是存在且是这次拷进去的版本；
3. 跑 `verify.ps1`：它会逐项检查目录、`bundle patch`、`cordis.patch.yml`、
   profile 登记、**每个 dependencies 能否解析**、**每个 peerDependencies 能否从宿主解析**；
4. 现象对不上时，先怀疑"没重启客户端"，其次怀疑"装到了另一个 profile / 另一个 Windows 账号"。

## 七、宿主环境参考值（做判定时用）

- 宿主公共包目录：`%USERPROFILE%\.dsh\profiles\node_modules\@deepseek-ai`（约 200 个包）
- 桌面客户端 profile：`%USERPROFILE%\.dsh\profiles\desktop`
- 独立 `dsh web` 的 profile：`%USERPROFILE%\.dsh\profiles\web`（不存在时 `install.ps1` 会建）
- 测试可以用 `-DshHome <临时目录>` 完全隔离，不会碰到真实安装

## 八、打包机上两个会骗人的环境现象

1. **可执行文件在某些盘符/目录下被策略拦截，表现为退出码 5 + 零输出**
   实测：同一个 `.exe`（如 `cua-driver.exe`、`RapidOCR-json.exe`）放在某些盘（D 盘等）
   直接跑，任何子命令都是 `exit=5` 且 stdout 为空，看起来像"二进制损坏"；
   把同一份文件复制到 `%LOCALAPPDATA%\Temp\...` 再跑就正常（会打印版本/初始化信息）。
   这是终端管控/应用白名单类策略干的，与包无关。所以"exe 跑不起来"先别下结论，
   换一个目录、同一台机器再试一次；真跑不通才记 `[WARN] 未做执行级校验`。

2. **npm 可能给平台包建了空目录**
   napi-rs 的原生包（如 `@firecrawl/anydoc-win32-x64-msvc`）装在 `node_modules` 下，
   目录存在、`package.json` 也可能在，但 `.node` 文件没落盘。
   这种包 JSON 层面完全正常，装到离线机才炸。
   `scripts/check_payload.mjs` 现在会逐个检查：空依赖目录 → FAIL；
   `main` 以 `.node` 结尾 → 校验该文件真实存在。
   真缺了就用 `npm pack <平台包>@<版本>` 单独取回来手工解到那个目录。

3. **插件自己带 `.exe` 时不需要 `payload/drivers/`**
   驱动机制是给"要装到插件目录之外的公共位置"的二进制准备的。
   像 `dsh-wen` 那样把 OCR 引擎放在 `vendor/` 里、随插件目录一起拷贝的，
   打包时什么都不用做，`verify.ps1` 会列出"内置可执行文件就位"。
