#!/usr/bin/env bash
# =============================================================================
#  scaffold.sh —— 一键搭出 dsh 插件离线包的工作目录
#
#  用法：
#    bash scaffold.sh <目标目录> [插件@版本 ...]
#
#  例：
#    bash scaffold.sh D:/pkg/only-ag dsh-ag@0.1.17
#    bash scaffold.sh D:/pkg/two dsh-computer-use@0.3.1 dsh-ag@0.1.17
#    bash scaffold.sh D:/pkg/empty            # 只搭骨架，插件自己往 payload/plugins 里放
#
#  做三件事：
#    1. 把 assets/ 下的安装脚本、说明、校验脚本拷进目标目录
#    2. 对每个插件执行 npm pack → 解包到 payload/plugins/<包名>
#    3. 预装运行期依赖（跳过宿主 peer），遇到工作区私有的 devDependencies 会自动剥离再还原
#
#  需要：node / npm（只在打包机上用；离线机器不需要）
# =============================================================================
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd -W 2>/dev/null || pwd)"
ASSETS="$SKILL_DIR/assets"

die() { echo "[失败] $*" >&2; exit 1; }

TARGET="${1:-}"
[ -n "$TARGET" ] || die "用法：bash scaffold.sh <目标目录> [插件@版本 ...]"
shift || true

[ -d "$ASSETS" ] || die "找不到 assets 目录：$ASSETS"
command -v npm >/dev/null 2>&1 || die "打包机上需要 npm（离线机器不需要）"

mkdir -p "$TARGET" || die "无法创建目标目录：$TARGET"
TARGET="$(cd "$TARGET" && pwd -W 2>/dev/null || pwd)"

echo "== 1. 拷贝脚本骨架"
cp -r "$ASSETS/." "$TARGET/"
mkdir -p "$TARGET/payload/plugins" "$TARGET/payload/drivers" "$TARGET/payload/notes"
echo "   -> $TARGET"

PACKED=0
for spec in "$@"; do
  echo "== 2. 处理插件 $spec"
  work="$TARGET/_work/pack-$(echo "$spec" | tr '/@' '__')"
  mkdir -p "$work"

  tgz=$(cd "$work" && npm pack "$spec" --silent 2>/dev/null | tail -1)
  [ -n "$tgz" ] && [ -f "$work/$tgz" ] || die "npm pack 失败：$spec（包名/版本对不对？）"

  tmp="$work/unpacked"
  mkdir -p "$tmp"
  # 注意：MSYS 的 tar 会把 "D:/x.tgz" 里的 D: 当成远程主机名，必须在目录内用相对文件名
  ( cd "$work" && tar -xzf "$tgz" -C unpacked --strip-components=1 ) \
    || die "解包失败：$spec"

  name=$(node -e "console.log(require('$tmp/package.json').name)" 2>/dev/null)
  [ -n "$name" ] || die "$spec 解包后没有 package.json"

  dest="$TARGET/payload/plugins/$name"
  rm -rf "$dest" 2>/dev/null
  mkdir -p "$dest"
  cp -r "$tmp/." "$dest/"

  # 工作区发布出来的包，devDependencies 里可能有 npm 上不存在的内部包，会让 install 直接失败
  devnote=""
  if node -e "const p=require('$dest/package.json');process.exit(p.devDependencies?0:1)" 2>/dev/null; then
    cp "$dest/package.json" "$dest/package.json.orig"
    node -e "
      const fs=require('fs');
      const p='$dest/package.json';
      const j=JSON.parse(fs.readFileSync(p,'utf8'));
      delete j.devDependencies;
      fs.writeFileSync(p, JSON.stringify(j,null,2)+'\n');
    "
    devnote="（已临时剥离 devDependencies）"
  fi

  echo "   -> 预装运行期依赖$devnote"
  ( cd "$dest" && npm install --omit=dev --ignore-scripts --legacy-peer-deps \
      --no-package-lock --no-audit --no-fund >/dev/null 2>&1 )
  install_code=$?

  if [ -f "$dest/package.json.orig" ]; then
    mv "$dest/package.json.orig" "$dest/package.json"
  fi
  [ "$install_code" -eq 0 ] || die "依赖安装失败：$name（看上面 npm 的报错）"

  depcount=$(ls "$dest/node_modules" 2>/dev/null | wc -l | tr -d ' ')
  size=$(du -sh "$dest" 2>/dev/null | cut -f1)
  echo "   -> payload/plugins/$name  v$(node -e "console.log(require('$dest/package.json').version)")  ${depcount} 个依赖  ${size}"
  PACKED=$((PACKED+1))
done

echo ""
echo "== 完成，接下来："
[ "$PACKED" -eq 0 ] && echo "   1) 把插件目录放进 payload/plugins/<包名>/（目录名必须等于 package.json 的 name）"
[ "$PACKED" -gt 0 ] && echo "   1) 确认 payload/plugins 里的目录名与 package.json 的 name 一致"
echo "   2) 需要本地二进制的插件：放 payload/drivers/<目录>/ 并写 <目录>.json（格式见 SKILL.md 第 3 步）"
echo "   3) 改写 README.md 的插件表与说明；插件额外前提写进 payload/notes/<包名>.txt"
echo "   4) bash scripts/build_test.sh   （必须全绿）"
echo ""
echo "   工作目录：$TARGET"
