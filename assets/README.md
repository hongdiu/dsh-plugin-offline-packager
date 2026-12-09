# {{包名}} —— DeepSeek Harness 离线插件包

把下面这些 DeepSeek Harness 插件打成**不联网也能装**的一包：

<!-- 插件表：打包时按 payload/plugins 实际内容填写 -->
| 插件 | 版本 | 作用 |
|---|---|---|
| `{{插件名}}` | `{{版本}}` | {{一句话说明}} |

<!-- 没有驱动就把这段删掉 -->
附带 **{{驱动名}} {{版本}}**（{{平台}}）——`{{依赖它的插件}}` 真正干活用的底层引擎，
离线机器没法在线装，所以一起打进来。

安装过程**不调用 npm / pnpm，不访问网络**，只是把文件放到 dsh 约定的位置并改一份 JSON。

---

## 1. 包内清单

```
{{包名}}/
├─ install.cmd                     ← 双击这个装（推荐）
├─ install.ps1                     ← 真正的安装逻辑，带参数可精细控制
├─ uninstall.cmd / uninstall.ps1    ← 卸载
├─ verify.ps1                      ← 安装后自检（只读，不改文件）
├─ README.md                       ← 本文件
├─ MANIFEST.json                   ← 文件清单 + 每个文件的 SHA256（可校验完整性）
├─ notes/                          ← 单个插件的额外说明，安装时会打印
└─ payload/
   ├─ plugins/
   │  └─ {{插件名}}/               ← 插件本体 + 内嵌 node_modules（依赖已装好）
   └─ drivers/                     ← 需要本地二进制的插件才有
      └─ {{驱动目录}}/
```

插件目录里的 `node_modules/` 是**打包时预装好的运行期依赖**。
宿主自己提供的包（cordis、dsh-llm、dsh-tools 等）没有打进去，运行时自动用宿主那一份，避免版本冲突。

### 拷到离线机器的是哪个文件

源码目录里还有打包用的中间目录（`_work/`、`_test/`）和测试日志，**不要整个拷**。
真正要带走的是：

```
dist/{{包名}}-{{日期}}.zip     ← 约 {{大小}}，解压后约 {{解压大小}}
```

zip 内顶层就是 `{{包名}}/` 一个目录，解压不会散落一地。
解压后按第 3 节装即可；包里已包含 `MANIFEST.json`，可用第 10 节的命令核对完整性。

---

## 2. 装之前确认三件事

1. **目标机器上已安装 DeepSeek Harness 桌面客户端，并且至少启动过一次**
   （脚本要往它的 profile 目录写文件，profile 目录是首次启动才生成的）。
2. **用装客户端的那个 Windows 账号运行**，不要用管理员另开一个账号——
   客户端的数据在 `%USERPROFILE%\.dsh`，换账号就装到别人家里去了。
3. 整个 `{{包名}}` 文件夹**解压到本地磁盘**再装（不要在压缩包里直接运行，
   也不要在网络共享路径里运行）。

---

## 3. 安装

### 方式一：双击

双击 `install.cmd`，看完全部输出再关窗口。

### 方式二：命令行（推荐，能看到参数效果）

```powershell
# 进到解压目录
cd D:\{{包名}}

# 先预演，不写任何文件
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -DryRun

# 正式安装：payload 里的全部插件 + 它声明的驱动，装进桌面客户端的 profile
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

### 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-DshHome <路径>` | `%DSH_HOME%` 或 `%USERPROFILE%\.dsh` | dsh 数据目录，装在别处时用 |
| `-Profile <名称>` | `desktop` | 桌面客户端用 `desktop`；独立 `dsh web` 用 `web` |
| `-Plugin <名称>` | 全部 | 只装指定插件，可写多个；不填或 `all` 表示 `payload\plugins` 里的全部 |
| `-SkipDrivers` | 否 | 不装驱动（只装插件本体） |
| `-NoDriverAutostart` | 否 | 装驱动但不登记登录自启动 |
| `-DryRun` | 否 | 只打印操作，不落盘 |

**插件清单不写死**：脚本扫描 `payload\plugins` 下每个带 `package.json` 的目录，
从里面读包名和版本。所以这个包装了哪些插件，就装哪些插件，不需要改脚本。

---

## 4. 安装到底改了什么

| 动作 | 落点 |
|---|---|
| 拷插件代码 | `%USERPROFILE%\.dsh\profiles\<profile>\node_modules\<插件名>`（`payload\plugins` 里有几个就拷几个） |
| 登记依赖 | profile 的 `package.json` → `dependencies` 里加对应条目 |
| 登记加载 | profile 的 `package.json` → `dsh.profile.bundles` 里加插件名（**这一步决定插件会不会真被加载**） |
| 装驱动 | 由 `payload\drivers\<驱动名>.json` 的 `target` 决定（本包见第 1 节） |
| 驱动自启动 | 当前用户登录时拉起驱动守护进程（由驱动描述里的 `autostartEnableArgs` 决定） |

改 `package.json` 前会先备份成 `package.json.bak.<时间戳>`；
如果目标目录已存在旧版本，会改名成 `<插件名>.bak.<时间戳>` 再放新的，不会直接删。

---

## 5. 装完必须做的一步

**完全退出 DeepSeek Harness（含右下角托盘图标），再重新启动。**

插件是在客户端启动时按 profile 清单加载的，不重启看不到。

重启后：

1. 设置 → 插件，应能看到上表里的插件，且为启用状态；
2. 在对话里让它调用一次该插件的工具，确认链路通；
3. 跑一次自检：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

自检会逐项检查：插件目录、`bundle patch` 声明、profile 登记、**每个依赖能否解析**、
驱动能否执行、驱动是否提供插件需要的工具、守护进程状态。

---

## 6. 各插件自己的额外前提

<!-- 这一节按插件实际情况写；也可以只在 payload/notes/<包名>.txt 里写，安装时会打印 -->
{{插件特定前提}}

---

## 7. 卸载

```powershell
# 卸插件，目录改名为 .removed.<时间戳> 留档
.\uninstall.ps1

# 连驱动一起卸（注销自启动、停守护进程、删驱动目录）
.\uninstall.ps1 -RemoveDrivers

# 彻底删掉插件目录，不留备份
.\uninstall.ps1 -Purge -RemoveDrivers
```

同样需要重启客户端生效。

---

## 8. 常见问题

**Q：脚本说“profile 目录不存在”**
客户端还没启动过，或 `-DshHome` 指错了。先启动一次客户端再装；
一个机器上有多个数据目录时用 `-DshHome` 明确指定。

**Q：装完插件列表里没有**
九成是没重启，或 `dsh.profile.bundles` 没写进去。跑 `verify.ps1` 看“profile bundles 已启用”这一项。

**Q：提示 `宿主 peer 无法解析 @deepseek-ai/xxx`**
客户端版本太旧，宿主没提供插件需要的公共包。升级 DeepSeek Harness 后重装。

**Q：以后能在线升级吗**
能。这包只是把在线安装的结果“照抄”到本机；之后在插件页里正常升级会走 dsh 自己的
pnpm 流程（那时需要网络）。反过来，离线升级 = 拿新版本的包重新跑一次 `install.ps1`。

**Q：会不会影响我原来的插件**
只会新增对应的 `dependencies` 和 `dsh.profile.bundles` 条目，其他条目原样保留；
每次改写前都有 `package.json.bak.<时间戳>` 可以回退。

---

## 9. 给维护者：这个包是怎么做出来的

```bash
# 0) 一条命令搭骨架 + 拉插件 + 预装依赖（在有网的打包机上）
bash scaffold.sh D:/pkg/{{包名}} {{插件名}}@{{版本}}

# 1) 补驱动（有本地二进制的插件才需要）
#    二进制放 payload/drivers/<目录>/，同目录写 <目录>.json 描述

# 2) 改 README 的插件表 / 结构 / 额外前提，写 payload/notes/<包名>.txt

# 3) 校验 + 重算清单 + 打交付 zip
bash scripts/build_test.sh
```

`scripts/build_test.sh` 会做结构校验、JSON 合法性、PowerShell 语法检查、
插件的真实加载测试、驱动的工具集校验、假 DSH 目录上的安装/重复安装/卸载演练、
重算 `MANIFEST.json`，最后打 `dist/{{包名}}-{{日期}}.zip`，
并把 zip **解到干净目录再装一遍**做冷安装验收。

---

## 10. 完整性核对（可选，U 盘拷贝后建议做一次）

在解压后的目录里执行，逐个比对 `MANIFEST.json` 里记录的 SHA256：

```powershell
$root = $PWD
$m = Get-Content .\MANIFEST.json -Raw | ConvertFrom-Json
$bad = 0
foreach ($f in $m.files) {
  $p = Join-Path $root ($f.path -replace '/', '\')
  if (-not (Test-Path -LiteralPath $p)) { Write-Host "缺失 $($f.path)"; $bad++; continue }
  if ((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash -ne $f.sha256.ToUpper()) {
    Write-Host "损坏 $($f.path)"; $bad++
  }
}
Write-Host "核对 $($m.fileCount) 个文件，异常 $bad 个"
```

输出 `异常 0 个` 说明文件在传输中没被破坏。
