#!/usr/bin/env bash
# =============================================================================
#  DeepSeek Harness 离线插件包 全量测试
#
#  覆盖：
#    1. 载荷结构 / JSON 合法性 / 依赖内嵌完整性
#    2. PowerShell 脚本语法
#    3. 插件在真实宿主解析链下的加载与解析优先级
#    4. 驱动可执行性与工具集覆盖（本包无驱动时自动跳过）
#    5. 假 DSH 目录上的安装演练（DryRun / 真实安装 / 重复安装幂等）
#    6. 安装后自检 verify.ps1（正向：应通过）
#    7. 卸载演练 + 自检负向验证（卸载后应报错）
#    8. MANIFEST.json 生成
#    9. 交付 zip 打包 + 从 zip 解出的副本做冷安装验收
#
#  用法： bash scripts/build_test.sh          正常跑（每轮用独立临时目录）
#        bash scripts/build_test.sh --clean  先清历史临时目录再跑
#  日志： build_test_log.txt
# =============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -W 2>/dev/null || pwd)"
cd "$ROOT" || exit 1
# 交付 zip 的顶层目录名/文件名都跟着本目录走，换包不用改脚本
TOP="$(basename "$ROOT")"
LOG="$ROOT/build_test_log.txt"
: > "$LOG"
exec > >(tee -a "$LOG") 2>&1

PASS=0
FAIL=0
FAILED_NAMES=()

ok()   { PASS=$((PASS+1)); printf '  [PASS] %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  [FAIL] %s\n' "$1"; }
info() { printf '    ..   %s\n' "$1"; }
title(){ printf '\n============================================================\n %s\n============================================================\n' "$1"; }

check_eq() { # check_eq 描述 期望 实际
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 $2，实际 $3）"; fi
}

# 测试目录里含指向真实宿主 node_modules 的 junction，删除必须"先摘链接再删目录"。
# 另外本机可能有安全删除策略拦截大批量删除，所以删除只做尽力而为：
# 测试正确性不依赖删除成功——每轮都用独立的 RUN 目录。
purge() {
  node scripts/purge.mjs "$1" >/dev/null 2>&1
  if [ -E "$1" ]; then info "未能清掉（删除策略拦截），已用新目录规避：$1"; fi
  return 0
}

PS_EXE="powershell"
command -v pwsh >/dev/null 2>&1 && PS_EXE="pwsh"

# --clean：先把历史 run-* / load-* 目录删掉再跑（占磁盘时用；删不掉也不影响结果）
if [ "${1:-}" = "--clean" ]; then
  for d in "$ROOT"/_test/run-* "$ROOT"/_test/load-*; do
    [ -e "$d" ] && purge "$d"
  done
fi

title "0. 环境"
info "工作目录 : $ROOT"
info "PowerShell: $PS_EXE"
info "node      : $(node -v 2>/dev/null || echo '缺失')"

# 每轮用独立目录，不依赖"能删干净"（安全删除策略可能拦截大批量删除）
RUN="$ROOT/_test/run-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$RUN"
info "本轮目录  : $RUN"

# 载荷里有哪些插件（脚本本身不写死插件名，一律从这里取）
PAYLOAD_PLUGINS=$(node -e '
const fs=require("fs"),path=require("path");
const dir="payload/plugins";
const out=[];
if (fs.existsSync(dir)) {
  for (const d of fs.readdirSync(dir,{withFileTypes:true})) {
    if (!d.isDirectory()) continue;
    const p=path.join(dir,d.name,"package.json");
    if (fs.existsSync(p)) out.push(JSON.parse(fs.readFileSync(p,"utf8")).name||d.name);
  }
}
console.log(out.join(" "));
')
info "载荷插件  : ${PAYLOAD_PLUGINS:-（空）}"

# ---------------------------------------------------------------- 1. 结构
title "1. 载荷结构与依赖完整性"
if node scripts/check_payload.mjs; then ok "载荷结构校验通过"; else bad "载荷结构校验失败"; fi

# ---------------------------------------------------------------- 2. PS 语法
title "2. PowerShell 脚本语法"
for f in install.ps1 uninstall.ps1 verify.ps1; do
  # Windows PowerShell 5.1 用 ANSI 读取无 BOM 的 .ps1，中文注释会截断字符串导致语法错误
  bom=$(head -c 3 "$ROOT/$f" | od -An -tx1 | tr -d ' \n')
  if [ "$bom" = "efbbbf" ]; then ok "$f 带 UTF-8 BOM"; else bad "$f 缺少 UTF-8 BOM（PS 5.1 会乱码）"; fi
done
out=$("$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/scripts/check_syntax.ps1" 2>&1)
if [ $? -eq 0 ]; then
  ok "四个脚本语法解析通过"
else
  bad "存在语法错误"
  printf '%s\n' "$out" | sed 's/^/       /'
fi

# ---------------------------------------------------------------- 3. 加载测试
title "3. 插件在宿主解析链下加载"
if node scripts/check_load.mjs; then ok "加载与解析优先级校验通过"; else bad "加载校验失败"; fi

# ---------------------------------------------------------------- 4. 驱动
title "4. 驱动载荷与可执行性"
if node scripts/check_drivers.mjs; then ok "驱动校验通过"; else bad "驱动校验失败"; fi

# ---------------------------------------------------------------- 5. 安装演练
title "5. 假 DSH 目录上的安装演练"
FAKE="$RUN/fakedsh"
mkdir -p "$FAKE/profiles/desktop/node_modules"
cat > "$FAKE/profiles/desktop/package.json" <<'JSON'
{
  "name": "dsh-profile-desktop",
  "private": true,
  "dependencies": {
    "ds-harness-remote": "^0.6.0"
  },
  "dsh": {
    "profile": {
      "bundles": [
        "@deepseek-ai/dsh-base",
        "@deepseek-ai/dsh-web-app",
        "ds-harness-remote"
      ]
    }
  }
}
JSON
# 让假 profile 也能解析宿主 peer：把真实宿主 @deepseek-ai 镜像过来
HOST_NM="${DSH_PROFILES_NM:-C:/Users/Administrator/.dsh/profiles/node_modules}"
if [ -d "$HOST_NM/@deepseek-ai" ]; then
  node -e "
    const fs=require('fs'),path=require('path');
    const dst='$FAKE/profiles/node_modules/@deepseek-ai';
    fs.mkdirSync(path.dirname(dst),{recursive:true});
    // 上一轮残留的 junction 会让 symlink 报 EEXIST，先清掉
    fs.rmSync(dst,{recursive:false,force:true});
    fs.symlinkSync('$HOST_NM/@deepseek-ai',dst,'junction');
  " && info "已镜像宿主包用于 peer 解析"
else
  info "未找到宿主包目录，peer 解析会被跳过/标记失败"
fi

info "5.1 DryRun 不应写任何文件"
"$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/install.ps1" -DshHome "$FAKE" -SkipDrivers -DryRun >/dev/null 2>&1
dirty=0
for p in $PAYLOAD_PLUGINS; do [ -d "$FAKE/profiles/desktop/node_modules/$p" ] && dirty=1; done
if [ "$dirty" = "1" ]; then bad "DryRun 竟然写了文件"; else ok "DryRun 未落盘"; fi

info "5.2 真实安装"
if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/install.ps1" -DshHome "$FAKE" -SkipDrivers >/dev/null 2>&1; then
  ok "install.ps1 执行成功"
else
  bad "install.ps1 执行失败"
fi
for p in $PAYLOAD_PLUGINS; do
  if [ -f "$FAKE/profiles/desktop/node_modules/$p/package.json" ]; then ok "$p 已落盘"; else bad "$p 未落盘"; fi
done

FAKE="$FAKE" PAYLOAD_PLUGINS="$PAYLOAD_PLUGINS" node -e '
const fs=require("fs");
const m=JSON.parse(fs.readFileSync(process.env.FAKE+"/profiles/desktop/package.json","utf8"));
const b=m.dsh.profile.bundles;
const names=process.env.PAYLOAD_PLUGINS.split(/\s+/).filter(Boolean);
const missing=names.filter(n=>!m.dependencies[n] || !b.includes(n));
// 原有条目必须原样保留
const preserved=b.includes("@deepseek-ai/dsh-base") && b.includes("ds-harness-remote") && !!m.dependencies["ds-harness-remote"];
if (missing.length || !preserved) console.log("清单异常：缺 " + missing.join(",") + " 保留=" + preserved + " " + JSON.stringify({deps:m.dependencies,bundles:b}));
process.exit(missing.length||!preserved?1:0);
' && ok "清单登记正确且原有条目保留" || bad "清单登记不正确"
ls "$FAKE/profiles/desktop/"package.json.bak.* >/dev/null 2>&1 && ok "改写前已备份 package.json" || bad "缺少 package.json 备份"

info "5.3 重复安装应幂等"
"$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/install.ps1" -DshHome "$FAKE" -SkipDrivers >/dev/null 2>&1
FAKE="$FAKE" node -e '
const fs=require("fs");
const b=JSON.parse(fs.readFileSync(process.env.FAKE+"/profiles/desktop/package.json","utf8")).dsh.profile.bundles;
const dup = b.length !== new Set(b).size;
console.log((dup?"DUP":"OK")+" "+b.length);
process.exit(dup?1:0);
' && ok "二次安装未产生重复 bundle 条目" || bad "二次安装产生了重复条目"
archived=0
for p in $PAYLOAD_PLUGINS; do ls -d "$FAKE/profiles/desktop/node_modules/$p.bak."* >/dev/null 2>&1 && archived=1; done
[ "$archived" = "1" ] && ok "覆盖前旧目录已归档" || bad "覆盖时没有归档旧目录"

# ---------------------------------------------------------------- 6. 自检
title "6. verify.ps1 正向自检"
if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/verify.ps1" -DshHome "$FAKE" >/tmp/verify_fake.log 2>&1; then
  ok "verify.ps1 在正确安装后通过"
else
  bad "verify.ps1 在正确安装后仍报错"
  sed 's/^/       /' /tmp/verify_fake.log | tail -30
fi

# ---------------------------------------------------------------- 7. 卸载
title "7. 卸载演练与负向自检"
if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/uninstall.ps1" -DshHome "$FAKE" -Purge >/dev/null 2>&1; then
  ok "uninstall.ps1 执行成功"
else
  bad "uninstall.ps1 执行失败"
fi
left=0
for p in $PAYLOAD_PLUGINS; do [ -d "$FAKE/profiles/desktop/node_modules/$p" ] && left=1 && bad "卸载后 $p 目录仍在"; done
[ "$left" = "0" ] && ok "插件目录已全部删除"
FAKE="$FAKE" PAYLOAD_PLUGINS="$PAYLOAD_PLUGINS" node -e '
const fs=require("fs");
const m=JSON.parse(fs.readFileSync(process.env.FAKE+"/profiles/desktop/package.json","utf8"));
const names=process.env.PAYLOAD_PLUGINS.split(/\s+/).filter(Boolean);
const gone = names.every(n=>!m.dependencies[n] && !m.dsh.profile.bundles.includes(n));
const kept = m.dsh.profile.bundles.includes("@deepseek-ai/dsh-base") && m.dependencies["ds-harness-remote"];
console.log((gone&&kept)?"CLEAN":"DIRTY "+JSON.stringify({deps:m.dependencies,bundles:m.dsh.profile.bundles}));
process.exit((gone&&kept)?0:1);
' && ok "卸载后清单干净、无关条目保留" || bad "卸载后清单不正确"

if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$ROOT/verify.ps1" -DshHome "$FAKE" >/dev/null 2>&1; then
  bad "卸载后 verify.ps1 竟仍通过（检查逻辑失效）"
else
  ok "卸载后 verify.ps1 正确报错"
fi

# ---------------------------------------------------------------- 8. 清单
title "8. 生成 MANIFEST.json"
if node scripts/make_manifest.mjs; then ok "MANIFEST.json 已生成"; else bad "MANIFEST.json 生成失败"; fi
node -e '
const m=require("./MANIFEST.json");
const ok = m.fileCount>0 && m.files.every(f=>/^[0-9a-f]{64}$/.test(f.sha256));
process.exit(ok?0:1);
' && ok "MANIFEST 内容合法" || bad "MANIFEST 内容异常"

# ---------------------------------------------------------------- 9. 打包
title "9. 交付 zip 打包与冷安装验收"
rm -f "$ROOT"/dist/*.zip 2>/dev/null
PKG_OUT=$(python scripts/make_package.py 2>&1)
if [ $? -eq 0 ]; then
  ok "zip 打包成功"
  info "$(printf '%s' "$PKG_OUT" | tail -1)"
else
  bad "zip 打包失败"
  printf '%s\n' "$PKG_OUT" | sed 's/^/       /'
fi
ZIP=$(ls "$ROOT"/dist/*.zip 2>/dev/null | head -1)
if [ -n "$ZIP" ] && [ -s "$ZIP" ]; then ok "dist 下存在非空 zip"; else bad "dist 下没有 zip"; fi

info "9.1 zip 内容与 MANIFEST 一致"
ZIP="$ZIP" TOP="$TOP" node -e '
const { execFileSync } = require("child_process");
const fs = require("fs");
const zip = process.env.ZIP;
// 用 python 读 zip 清单，避免依赖 unzip
const list = execFileSync("python", ["-c",
  "import zipfile,sys,json;print(json.dumps(zipfile.ZipFile(sys.argv[1]).namelist()))", zip],
  { encoding: "utf8" });
const names = JSON.parse(list).map(n => n.replace(new RegExp("^" + process.env.TOP.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "(\\/(?=.)|$)"), ""));
const manifest = JSON.parse(fs.readFileSync("MANIFEST.json", "utf8")).files.map(f => f.path);
const missing = manifest.filter(p => !names.includes(p));
const hasManifest = names.includes("MANIFEST.json");
// MANIFEST.json 无法包含自身哈希，比对时单独看它在不在包里
const extra = names.filter(n => n && n !== "MANIFEST.json" && !manifest.includes(n));
if (missing.length) console.log("MANIFEST 有而 zip 缺：" + missing.slice(0, 5).join(", "));
if (extra.length) console.log("zip 有而 MANIFEST 无：" + extra.slice(0, 5).join(", "));
if (!hasManifest) console.log("zip 里没有 MANIFEST.json");
process.exit(missing.length || extra.length || !hasManifest ? 1 : 0);
' && ok "zip 文件集合与 MANIFEST 完全对应" || bad "zip 与 MANIFEST 不一致"

info "9.2 解到干净目录，按用户实际操作跑安装"
CHK="$RUN/pkgcheck"
mkdir -p "$CHK"
python -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$ZIP" "$CHK"
UNP="$CHK/$TOP"
[ -f "$UNP/install.ps1" ] && ok "解压后顶层目录结构正确" || bad "解压后找不到 install.ps1"

COLD="$CHK/dshhome"
mkdir -p "$COLD/profiles/desktop/node_modules"
cat > "$COLD/profiles/desktop/package.json" <<'JSON'
{
  "name": "dsh-profile-desktop",
  "private": true,
  "dependencies": {
    "ds-harness-remote": "^0.6.0"
  },
  "dsh": {
    "profile": {
      "bundles": [
        "@deepseek-ai/dsh-base",
        "ds-harness-remote"
      ]
    }
  }
}
JSON
if [ -d "$HOST_NM/@deepseek-ai" ]; then
  node -e "
    const fs=require('fs'),path=require('path');
    const dst='$COLD/profiles/node_modules/@deepseek-ai';
    fs.mkdirSync(path.dirname(dst),{recursive:true});
    // 上一轮残留的 junction 会让 symlink 报 EEXIST，先清掉
    fs.rmSync(dst,{recursive:false,force:true});
    fs.symlinkSync('$HOST_NM/@deepseek-ai',dst,'junction');
  "
fi
if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$UNP/install.ps1" -DshHome "$COLD" -SkipDrivers >/tmp/pkg_install.log 2>&1; then
  ok "从解压副本安装成功"
else
  bad "从解压副本安装失败"
  sed 's/^/       /' /tmp/pkg_install.log | tail -20
fi
for p in $PAYLOAD_PLUGINS; do
  if [ -f "$COLD/profiles/desktop/node_modules/$p/package.json" ]; then ok "冷装后 $p 就位"; else bad "冷装后 $p 缺失"; fi
done
if "$PS_EXE" -NoProfile -ExecutionPolicy Bypass -File "$UNP/verify.ps1" -DshHome "$COLD" >/tmp/pkg_verify.log 2>&1; then
  ok "冷装后 verify.ps1 通过"
else
  bad "冷装后 verify.ps1 未通过"
  sed 's/^/       /' /tmp/pkg_verify.log | tail -20
fi

# ---------------------------------------------------------------- 汇总
title "测试结果"
echo "  通过 $PASS 项，失败 $FAIL 项"
if [ "$FAIL" -gt 0 ]; then
  echo "  失败项："
  for n in "${FAILED_NAMES[@]}"; do echo "   - $n"; done
  echo ""
  echo "  详细日志：$LOG"
  exit 1
fi
echo "  全部通过。日志：$LOG"
exit 0
