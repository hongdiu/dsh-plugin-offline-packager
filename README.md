# dsh-plugin-offline-packager

把 DeepSeek Harness（下称 dsh）的插件，打包成**拷到没网的电脑上、解压双击就装好**的离线安装包。

生成的包不调用 npm、不访问网络 —— 因为 dsh 的插件本来就不是"装"出来的，
而是"放对位置 + 登记到一份 JSON 里"加载的。这个技能把这件事做成了可重复的流水线，
并且带三层校验（静态校验 → 真实宿主解析链加载 → 打包后冷安装自检）。

## 它解决什么问题

内网/涉密机器不能上网，`dsh plugin add` 拉不到 npm；手工拷 `node_modules` 又会漏依赖、
把宿主自己的包也拷进去导致双实例、装完插件列表里还看不到。
这套东西把每一处都固化成检查项，出问题会告诉你卡在哪一步。

## 安装这个技能

任选一种。

**方式一：让助手代劳**

把仓库地址发给 WorkBuddy，说「把这个仓库装成本地技能」。它会下载文件并放进下面的目录。

**方式二：手动放目录**

把整个仓库下载/克隆下来，把含 `SKILL.md` 的那一层放到：

```
Windows:  C:\Users\<你的账号>\.workbuddy\skills\dsh-plugin-offline-packager\
macOS/Linux:  ~/.workbuddy/skills/dsh-plugin-offline-packager/
```

放好后目录里应该直接看到 `SKILL.md`，重启 WorkBuddy 生效。

**方式三：只想要技能、不要仓库**

下载 Release 里的 zip，解压后同上处理。

## 怎么用

在对话里说人话就行：

```
把 dsh-computer-use 和 dsh-ag 做成离线安装包
给 dsh-wen 打个离线包，目标机是 Windows x64
把刚才那个包里再加一个插件，重新出包
```

它会问清插件名和版本，然后依次做：搭骨架 → `npm pack` 取包 → 预装运行期依赖 →
（需要时）收本地二进制 → 校验 → 打 `dist/<包名>-<日期>.zip` → 把 zip 解到干净目录再装一遍。

## 前置要求

| 谁 | 需要什么 |
|---|---|
| 做包的机器（打包机） | Windows + Node.js/npm。要能上网拉包 |
| 用包的机器（离线机） | Windows + 已安装 dsh 桌面客户端，且启动过一次。**不需要** Node/npm |

脚本是 PowerShell 5.1 写的（Windows 自带），`.cmd` 负责双击入口。

## 产物长什么样

```
<包名>/
├─ install.cmd / install.ps1       安装（支持 -DryRun 预演）
├─ uninstall.cmd / uninstall.ps1   卸载（-RemoveDrivers / -Purge）
├─ verify.ps1                      安装后只读自检，逐项报结论
├─ MANIFEST.json                   文件清单 + 每个文件 SHA256
├─ notes/                          单个插件的额外前提，安装时打印
└─ payload/
   ├─ plugins/<插件名>/            插件本体 + 预装好的 node_modules
   └─ drivers/<驱动>/              需要本地二进制的插件才有
```

离线机上就三句话：解压到本地磁盘 → 用装客户端的那个账号双击 `install.cmd` →
完全退出客户端（含托盘）再重启，然后跑一次 `verify.ps1`。

## 仓库结构

```
SKILL.md                 技能本体：判定表、五步流程、报错对照表、交付前自查
references/mechanism.md  为什么这么写：加载机制、依赖两层结构、踩过的坑
scripts/scaffold.sh      一键搭骨架 + 拉插件 + 预装依赖
assets/                  会被复制进每个产出包的通用脚本（安装/卸载/自检/打包/测试）
  └─ README.md           产出包的说明模板（含 {{占位符}} 是正常的，打包时替换）
```

`assets/` 里的脚本**不含任何具体插件名**：插件清单靠扫描 `payload/plugins/` 得出，
驱动靠读 `payload/drivers/<目录>.json` 描述。所以换任何插件都不用改脚本。

## 已知边界

- 只在 **Windows** 验证过。`install.ps1` / `verify.ps1` 依赖 PowerShell 与 Windows 路径约定。
- 插件带原生二进制时，npm 有时只建空目录（`@scope/pkg-win32-x64-msvc` 里没有 `.node`），
  需要 `npm pack` 单独取回；`check_payload.mjs` 会专门查这一项。
- 驱动类二进制在部分机器的特定盘符下会被终端管控拦截（退出码 5、零输出），
  这种情况 `check_drivers.mjs` 记 `[WARN]`，不会伪装成通过 —— 必须到目标机跑一次 `verify.ps1` 才算真验过。
- `.ps1` 必须存成 UTF-8 带 BOM（PowerShell 5.1 按 ANSI 读没有 BOM 的文件，中文注释会截断字符串）；
  `.cmd` 相反，必须纯 ASCII。

## 变更记录

见 [CHANGELOG.md](CHANGELOG.md)。

## License

MIT，见 [LICENSE](LICENSE)。
