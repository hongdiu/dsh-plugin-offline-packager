---
name: dsh-plugin-offline-packager
description: 把一个或多个 DeepSeek Harness（dsh）插件打成"不联网就能装"的离线安装包。当用户说要「把 X 插件做成离线包」「给离线电脑装 dsh 插件」「插件无网安装」「离线升级插件」「把插件拷到内网机器」时使用。产出是一个 zip：拷到离线机解压、双击 install.cmd 就装好，全程不调用 npm/pnpm、不访问网络。也用于在已有离线包里增删插件后重新出包。
---

# 把 dsh 插件做成离线安装包

一句话原理：**dsh 的插件不是"装"出来的，是"放对位置 + 登记到一份 JSON 里"加载的。**
所以离线安装 = 纯文件操作，只要能拿到插件的代码和它的依赖，就不需要网络。

## 一、先确认这条链路（省得白干）

dsh 启动时读 `<DSH_HOME>\profiles\<profile>\package.json`，看两处：

| 字段 | 作用 | 少写的后果 |
|---|---|---|
| `dependencies.<插件名>` | 让插件出现在插件列表里 | 列表里能看到但点了没反应 |
| `dsh.profile.bundles[]` | 让加载器在启动时真的加载它 | **插件列表里根本看不到，这是最常见的坑** |

插件代码放在 `...\profiles\<profile>\node_modules\<插件名>`。
宿主的公共包（cordis、dsh-llm、dsh-tools 等）由宿主自己提供，**不要**打进包里，否则同一个库出两个实例，会出诡异问题。

## 二、动手前的判定：这个插件能这么装吗

去插件目录看 `package.json`，逐项过：

| 检查项 | 期望 | 不满足时 |
|---|---|---|
| `name` / `version` | 有值 | 不是正常的 npm 包，先问清来源 |
| `dsh.bundle.patch` | 指向一个存在的 yml | 不是 dsh 的 bundle 插件，装进去也不会被加载 |
| `dependencies` | 每个都能装进本地 `node_modules` | 有私有源依赖时，得先在有网机器上装好再打包 |
| `peerDependencies` | 这些名字**不应**出现在包里 | 出现了就是打错了，会跟宿主撞版本 |
| 是否需要本地二进制（如驱动） | 看插件文档 | 需要就按第六节加 `payload/drivers/` |
| `dsh.client.inject`（有 UI 的插件才有） | 列出的是**客户端包**，可能在 `app.asar` 里而不在 `profiles/node_modules` | 别急着判定"缺包"，按第七节末尾的方法到 asar 里确认 |

## 三、五步流程

### 第 1 步：搭骨架 + 拉插件（一条命令）

`<skill>` 指本 skill 目录：`~/.workbuddy/skills/dsh-plugin-offline-packager`（Windows 下是
`C:\Users\<你>\.workbuddy\skills\dsh-plugin-offline-packager`）。

```bash
# 只打一个插件
bash <skill>/scripts/scaffold.sh D:/pkg/only-ag dsh-ag@0.1.17

# 打多个插件
bash <skill>/scripts/scaffold.sh D:/pkg/two dsh-computer-use@0.3.1 dsh-ag@0.1.17

# 只搭空骨架（插件目录自己往 payload/plugins 里放，比如本地已有的插件）
bash <skill>/scripts/scaffold.sh D:/pkg/custom
```

它会做三件事：把 `assets/` 的脚本拷进目标目录 → 对每个插件 `npm pack` 解包到 `payload/plugins/<包名>` →
预装运行期依赖（自动剥离会导致失败的工作区 `devDependencies`，装完还原）。

**只能打包机上用**（需要 npm）。离线机器上完全不需要 npm。

### 第 2 步：把插件变成 payload（scaffold 已代劳，手工做时看这里）

有网机器上执行（每个插件一次）：

```bash
mkdir -p payload/plugins && cd payload/plugins
npm pack <插件名>@<版本>            # 产出 xxx-y.y.y.tgz
mkdir <包名> && tar -xzf *.tgz -C <包名> --strip-components=1
cd <包名>
# 预装运行期依赖：跳过宿主 peer，避免把宿主那套打进来
npm install --omit=dev --ignore-scripts --legacy-peer-deps \
            --no-package-lock --no-audit --no-fund
```

三个易错点：

1. **目录名必须等于 `package.json` 的 `name`**。脚本按包名安装，名字对不上会装到错位置。
2. 如果 `package.json` 里有**本地工作区才有的 devDependencies**（npm 上不存在），
   `npm install` 会直接失败。临时删掉 `devDependencies` 再装，装完**还原**原文件。
3. `--legacy-peer-deps` 是必须的，否则 npm 会尝试把宿主 peer 也装进来。

### 第 3 步：需要本地二进制的插件，加驱动描述

新建 `payload/drivers/<驱动目录>/` 放二进制，再写一个同名的 `<驱动目录>.json`：

```json
{
  "id": "cua-driver",
  "title": "给人看的名字",
  "target": "%USERPROFILE%\\.cua-driver\\packages\\current",
  "exe": "cua-driver.exe",
  "neededBy": ["dsh-computer-use"],
  "versionArgs": ["--version"], "versionMatch": "cua-driver",
  "listToolsArgs": ["list-tools"],
  "requiredTools": ["工具名1", "工具名2"],
  "statusArgs": ["status"], "notRunningMatch": "is not running",
  "autostartEnableArgs": ["autostart", "enable"],
  "autostartKickArgs": ["autostart", "kick"],
  "autostartDisableArgs": ["autostart", "disable"],
  "stopArgs": ["stop"],
  "files": ["列出的文件必须都在，校验会逐个查"]
}
```

`neededBy` 决定"只装了别的插件时要不要装这个驱动"。没有驱动的包不放这个目录即可，脚本会自动跳过。

### 第 4 步：写使用说明

改 `README.md` 里三处：插件表、`payload` 结构、以及各插件自己的额外前提。
插件专属的注意事项写到 `payload/notes/<包名>.txt`，安装时会自动打印出来。

### 第 5 步：跑测试，出包

```bash
bash scripts/build_test.sh          # 全量校验 + 生成 MANIFEST + 打 dist/*.zip
bash scripts/build_test.sh --clean  # 顺带清历史临时目录
```

测试必须**全绿**才算完成。它会做：载荷结构与依赖内嵌检查 → PowerShell 语法 → 在真实宿主解析链下真的 import 一次插件 →
驱动校验 → 假 DSH 目录上的安装/重复安装/卸载演练 → 自检正反向 → 打包 → **把 zip 解到干净目录再装一遍**。

交付物只有 `dist/dsh-plugins-offline-<日期>.zip`。源码目录里的 `_work/`、`_test/`、`build_test_log.txt` 不要拷给用户。

## 四、给离线机器上的用户，就三句话

1. 解压到本地磁盘（不要在压缩包里直接运行，不要放网络共享路径）。
2. **用装客户端的那个 Windows 账号**双击 `install.cmd`（别用管理员另开账号，那会装到别人的用户目录）。
3. 装完**完全退出客户端（含托盘图标）再重启**，然后跑一次 `verify.ps1` 自检。

## 五、报错对照表

| 现象 | 原因 | 处理 |
|---|---|---|
| 装完插件列表里没有 | `dsh.profile.bundles` 没写进去，或没重启客户端 | 跑 `verify.ps1` 看这一项 |
| `宿主 peer 无法解析 xxx` | 目标机 dsh 版本太旧，没提供这个公共包 | 升级客户端后重装 |
| `依赖无法解析 xxx` | 打包时漏装了这个依赖 | 回到第 2 步补装，重跑测试 |
| 平台包只有空目录（`@xxx/xxx-win32-x64-msvc` 里没 `.node`） | npm 没把原生绑定落盘 | `npm pack <平台包>@<版本>` 单独取，手工解到该目录 |
| 插件自带的 `.exe` 跑起来退出码 5、零输出 | 部分终端管控会在特定盘符或目录拦截可执行文件（不是文件坏） | 把同一个 exe 复制到 `%LOCALAPPDATA%\Temp` 或别的盘再试；确认是环境拦截就记 `[WARN]`，别当成功 |
| 插件加载后行为异常、日志里有重复实例 | 把宿主 peer 打进包里了 | 删掉包内 `node_modules/<peer>`，重跑测试 |
| 插件列表里有，但界面（右侧栏/面板）不出现 | `dsh.client.inject` 里的客户端包缺失——插件加载本身不报错，最隐蔽 | `verify.ps1` 会逐项查（profiles 层 → asar 内置）；报缺失就升级客户端 |
| PowerShell 报一堆乱码或"字符串缺少终止符" | `.ps1` 没存成 UTF-8 **带 BOM**（PS 5.1 按 ANSI 读，中文注释会把字符串截断） | 重新加 BOM；`.cmd` 反而要保持纯 ASCII |
| 测试全绿但用户装完不生效 | 装到了另一个 profile 或另一个用户 | 用 `-DshHome` / `-Profile` 明确指定 |

## 六、交付前自查（缺一不算完）

- [ ] `bash scripts/build_test.sh` 退出码 0
- [ ] `dist/*.zip` 解开后顶层是单个目录，双击 `install.cmd` 能跑
- [ ] zip 里的文件集合与 `MANIFEST.json` 完全对应（少文件说明打包排除规则写错了）
- [ ] 包内没有残留的旧版本目录、`.bak`、测试日志
- [ ] 至少有一个插件的 `payload/notes/<包名>.txt` 写了它的额外前提（如果它确实有前提）

细节原理与踩过的坑见 `references/mechanism.md`。

## 七、这套东西验证过什么

| 场景 | 结果 |
|---|---|
| 两个插件 + 本地驱动（dsh-computer-use + dsh-ag + cua-driver） | `build_test.sh` 30 项全通，zip 冷装后自检通过 |
| 只有一个插件、没有驱动（dsh-ag） | 28 项全通，驱动环节自动 SKIP，不误报 |
| 全新目录 + `scaffold.sh` 从零搭（dsh-computer-use + 驱动） | 28 项全通 |
| 两个纯 UI/设计插件、零运行期依赖、无驱动（dsh-design-studio + dsh-ui-ux-pro-max） | 30 项全通，zip 冷装后自检通过；`verify.ps1` 能区分「profiles 层的包」与「asar 内置的 client 包」 |
| 带原生绑定 + 自带 exe、无驱动（dsh-wen + dsh-anydoc） | 30 项全通；`check_payload.mjs` 校验出空平台包与 `.node` 缺失，`verify.ps1` 报「原生绑定就位 / 内置可执行文件就位」 |

### 判断 client 注入项到底在不在（别误报）

`profiles\node_modules\@deepseek-ai` 只是**服务端**包镜像。带界面的插件，
`dsh.client.inject` 里列的 `@deepseek-ai/dsh-client-ui-*` 可能只打在客户端的
`<安装目录>\resources\app.asar` 里（路径形如 `/dsh/node_modules/@deepseek-ai/<包名>`）。

asar 的索引是**嵌套 JSON**，按 `/a/b/c` 完整路径搜不到；要搜片段 `"<包名>":{"files":`。
`verify.ps1` 的 `Find-AppAsar` / `Test-AsarHasPackage` 已实现这套探测（LOCALAPPDATA、
ProgramFiles、注册表 Uninstall 的 `InstallLocation`、运行中进程路径——装在非默认盘时只有注册表管用）。

注意"驱动执行层"这一项：如果本机杀软/应用白名单拦住驱动二进制，
`check_drivers.mjs` 会记 `[WARN] 未做执行级校验`（退出码为 0），
**不假装通过**。这种情况下必须到目标机上跑一次 `verify.ps1` 才算真验过。
