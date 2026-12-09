#!/usr/bin/env node
/**
 * check_payload.mjs —— 离线包载荷结构校验（通用版，不写死插件名）
 *
 * 校验目标（任一不满足即退出码 1）：
 *   1. 必需文件齐全（脚本、README、至少一个插件、驱动描述与文件）
 *   2. 所有 JSON 可解析，YAML patch 非空
 *   3. 插件 package.json 声明了 dsh.bundle.patch，且被指向的文件真实存在
 *   4. 插件入口文件存在（main 字段，或 index.js / lib/index.js）
 *   5. 插件 dependencies 里每个包都能在自带的 node_modules 里找到
 *   6. 宿主提供的 peerDependencies 没有被误打进包里（否则运行时会双实例）
 *   7. 驱动描述 payload/drivers/<id>.json 里列出的文件都在目录里
 */
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
let pass = 0
let fail = 0
const failures = []

function ok(what, detail = '') {
  pass++
  console.log(`  [PASS] ${what}${detail ? '  ' + detail : ''}`)
}
function bad(what, detail = '') {
  fail++
  failures.push(`${what}${detail ? ' — ' + detail : ''}`)
  console.log(`  [FAIL] ${what}${detail ? '  ' + detail : ''}`)
}
function readJson(p) {
  return JSON.parse(fs.readFileSync(p, 'utf8'))
}
function exists(p) {
  return fs.existsSync(p) && fs.statSync(p).size > 0
}

/**
 * 列出 node_modules 下真正装了的包目录（含 @scope/name）。
 * 跳过 .bin 之类的点目录与散装文件。
 */
function listInstalledPackages(nm) {
  const out = []
  if (!fs.existsSync(nm)) return out
  for (const d of fs.readdirSync(nm, { withFileTypes: true })) {
    if (!d.isDirectory() || d.name.startsWith('.')) continue
    const p = path.join(nm, d.name)
    if (d.name.startsWith('@')) {
      for (const s of fs.readdirSync(p, { withFileTypes: true })) {
        if (s.isDirectory()) out.push(path.join(p, s.name))
      }
    } else {
      out.push(p)
    }
  }
  return out
}

console.log('== 1. 必需文件')
for (const rel of ['install.cmd', 'install.ps1', 'uninstall.cmd', 'uninstall.ps1', 'verify.ps1', 'README.md']) {
  if (exists(path.join(root, rel))) ok(rel)
  else bad(`缺少或为空：${rel}`)
}

console.log('== 2. 插件清单与依赖')
const pluginRoot = path.join(root, 'payload/plugins')
const plugins = []
const meta = {}
if (!fs.existsSync(pluginRoot)) {
  bad('缺少 payload/plugins 目录')
} else {
  for (const d of fs.readdirSync(pluginRoot, { withFileTypes: true })) {
    if (!d.isDirectory()) continue
    if (fs.existsSync(path.join(pluginRoot, d.name, 'package.json'))) plugins.push(d.name)
  }
  if (plugins.length === 0) bad('payload/plugins 下没有任何插件')
  else ok('扫到插件', plugins.join(', '))
}

for (const dirName of plugins) {
  const dir = path.join(pluginRoot, dirName)
  let pkg
  try {
    pkg = readJson(path.join(dir, 'package.json'))
    ok(`${dirName}: package.json 可解析`, `v${pkg.version}`)
  } catch (e) {
    bad(`${dirName}: package.json 解析失败`, e.message)
    continue
  }
  meta[dirName] = pkg
  const name = String(pkg.name || dirName)

  if (name !== dirName) bad(`${dirName}: 包名与目录名不一致`, name)
  else ok(`${dirName}: 包名与目录名一致`)

  const patchRel = pkg.dsh?.bundle?.patch
  if (!patchRel) {
    bad(`${dirName}: 缺少 dsh.bundle.patch 声明`)
  } else {
    const patchPath = path.join(dir, patchRel)
    if (exists(patchPath)) {
      ok(`${dirName}: bundle patch 存在`, patchRel)
      const text = fs.readFileSync(patchPath, 'utf8')
      if (/^\s*-\s*(insert|id):/m.test(text)) ok(`${dirName}: patch 含 insert 条目`)
      else bad(`${dirName}: patch 内容不像 loader patch 条目`)
    } else {
      bad(`${dirName}: bundle patch 文件缺失或为空`, patchRel)
    }
  }

  // 入口文件：优先 package.json 的 main，其次常见约定
  const candidates = [pkg.main, 'index.js', 'lib/index.js'].filter(Boolean)
  const entry = candidates.find((c) => exists(path.join(dir, c)))
  if (entry) ok(`${dirName}: 入口文件存在`, entry)
  else bad(`${dirName}: 找不到入口文件`, candidates.join(' / '))

  const deps = Object.keys(pkg.dependencies ?? {})
  for (const dep of deps) {
    const depPkg = path.join(dir, 'node_modules', dep, 'package.json')
    if (fs.existsSync(depPkg)) {
      ok(`${dirName}: 依赖已内嵌 ${dep}`, readJson(depPkg).version)
    } else {
      bad(`${dirName}: 依赖未内嵌 ${dep}`, '离线机器上会解析失败')
    }
  }

  for (const peer of Object.keys(pkg.peerDependencies ?? {})) {
    if (fs.existsSync(path.join(dir, 'node_modules', peer))) {
      bad(`${dirName}: peer 被误打包 ${peer}`, '会与宿主实例冲突')
    } else {
      ok(`${dirName}: peer 交给宿主 ${peer}`)
    }
  }

  // 原生绑定：npm 有时只建了个空目录（平台包没落盘），JSON 层面看不出来，装到离线机会直接跑挂。
  const nm = path.join(dir, 'node_modules')
  for (const pkgDir of listInstalledPackages(nm)) {
    const rel = path.relative(dir, pkgDir)
    const entries = fs.readdirSync(pkgDir)
    if (entries.length === 0) {
      bad(`${dirName}: 依赖目录是空的 ${rel}`, '平台包未落盘，离线机会缺二进制')
      continue
    }
    let depPkg
    try {
      depPkg = readJson(path.join(pkgDir, 'package.json'))
    } catch {
      continue
    }
    const main = String(depPkg.main ?? '')
    if (main.endsWith('.node')) {
      if (exists(path.join(pkgDir, main))) {
        ok(`${dirName}: 原生绑定就位 ${rel}`, `${(fs.statSync(path.join(pkgDir, main)).size / 1048576).toFixed(1)} MB`)
      } else {
        bad(`${dirName}: 原生绑定缺失 ${rel}`, main)
      }
    }
  }
}

console.log('== 3. 驱动载荷')
const driverRoot = path.join(root, 'payload/drivers')
const driverSpecs = []
if (!fs.existsSync(driverRoot)) {
  console.log('  [SKIP] payload/drivers 不存在（这个包不需要本地驱动）')
} else {
  for (const f of fs.readdirSync(driverRoot, { withFileTypes: true })) {
    if (!f.isFile() || !f.name.endsWith('.json')) continue
    const specPath = path.join(driverRoot, f.name)
    let spec
    try {
      spec = readJson(specPath)
    } catch (e) {
      bad(`驱动描述解析失败 ${f.name}`, e.message)
      continue
    }
    const id = spec.id || f.name.replace(/\.json$/, '')
    driverSpecs.push({ id, spec })
    const dirName = f.name.replace(/\.json$/, '')
    const dir = path.join(driverRoot, dirName)
    if (!fs.existsSync(dir)) {
      bad(`驱动 ${id}: 描述存在但目录缺失`, dirName)
      continue
    }
    if (!spec.target) bad(`驱动 ${id}: 描述缺少 target`)
    else ok(`驱动 ${id}: 声明安装位置`, spec.target)
    const files = Array.isArray(spec.files) && spec.files.length ? spec.files : null
    if (files) {
      for (const rel of files) {
        const p = path.join(dir, rel)
        if (exists(p)) ok(`驱动 ${id}: ${rel}`, `${(fs.statSync(p).size / 1048576).toFixed(1)} MB`)
        else bad(`驱动 ${id}: 文件缺失 ${rel}`)
      }
    } else {
      const n = fs.readdirSync(dir).length
      if (n > 0) ok(`驱动 ${id}: 目录非空`, `${n} 个文件`)
      else bad(`驱动 ${id}: 目录为空`)
    }
  }
  if (driverSpecs.length === 0) console.log('  [SKIP] 没有驱动描述文件')
}

console.log('== 4. README 与载荷版本一致')
const readme = fs.readFileSync(path.join(root, 'README.md'), 'utf8')
for (const dirName of Object.keys(meta)) {
  const v = meta[dirName]?.version
  if (v && readme.includes(v)) ok(`README 记录了 ${dirName} 的版本`, v)
  else bad(`README 未记录 ${dirName} 的版本`, String(v))
}

console.log('')
console.log(`结构校验：通过 ${pass} 项，失败 ${fail} 项`)
if (fail > 0) {
  console.log('失败明细：')
  for (const f of failures) console.log('  - ' + f)
  process.exit(1)
}
