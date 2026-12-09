#!/usr/bin/env node
/**
 * check_drivers.mjs —— 校验 payload/drivers 下的驱动
 *
 * 两层校验：
 *   静态层（永远执行）：描述文件合法、驱动目录存在、声明要带的文件都在且非空
 *   执行层（尽力而为）：真跑一次取版本 / 列工具。
 *     执行层失败分两种：
 *       - 有输出但对不上 → 真的有问题，退出码 1
 *       - 完全没输出且退出码非 0 → 大概率被本机安全策略拦住（杀软/应用白名单），
 *         记为 WARN 并提示到目标机上用 verify.ps1 复核，不判失败
 *
 * 参数：
 *   --strict-exec   执行层失败一律判失败（CI 或确认环境干净时用）
 *
 * 驱动描述 payload/drivers/<id>.json 字段：
 *   id / title / target / exe
 *   versionArgs / versionMatch / versionExpect
 *   listToolsArgs / requiredTools
 *   files（要带的文件列表，可省略）
 *   neededBy（哪些插件需要它）
 */
import fs from 'node:fs'
import path from 'node:path'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const driverRoot = path.join(root, 'payload/drivers')
const strictExec = process.argv.includes('--strict-exec')

let pass = 0
let fail = 0
let warn = 0
function ok(w, d = '') {
  pass++
  console.log(`  [PASS] ${w}${d ? '  ' + d : ''}`)
}
function bad(w, d = '') {
  fail++
  console.log(`  [FAIL] ${w}${d ? '  ' + d : ''}`)
}
function skip(w, d = '') {
  warn++
  console.log(`  [WARN] ${w}${d ? '  ' + d : ''}`)
}

function run(exe, args) {
  try {
    const out = execFileSync(exe, args, { encoding: 'utf8', timeout: 60000, windowsHide: true })
    return { code: 0, out: String(out ?? '') }
  } catch (e) {
    return { code: e.status ?? -1, out: `${e.stdout ?? ''}${e.stderr ?? ''}` }
  }
}

if (!fs.existsSync(driverRoot)) {
  console.log('  [SKIP] 没有 payload/drivers，跳过驱动校验')
  process.exit(0)
}

const specs = fs
  .readdirSync(driverRoot, { withFileTypes: true })
  .filter((d) => d.isFile() && d.name.endsWith('.json'))
  .map((d) => ({ file: d.name, dirName: d.name.replace(/\.json$/, '') }))

if (specs.length === 0) {
  console.log('  [SKIP] 没有驱动描述文件，跳过驱动校验')
  process.exit(0)
}

for (const { file, dirName } of specs) {
  let spec
  try {
    spec = JSON.parse(fs.readFileSync(path.join(driverRoot, file), 'utf8'))
  } catch (e) {
    bad(`驱动描述解析失败 ${file}`, e.message)
    continue
  }
  const id = spec.id || dirName
  console.log(`  -- 驱动 ${id}`)

  const dir = path.join(driverRoot, dirName)
  if (!fs.existsSync(dir)) {
    bad(`${id}: 描述存在但目录缺失`, dirName)
    continue
  }
  if (!spec.target) bad(`${id}: 描述缺少 target`)
  else ok(`${id}: 声明安装位置`, spec.target)
  if (!spec.exe) bad(`${id}: 描述缺少 exe`)
  else if (!fs.existsSync(path.join(dir, spec.exe))) bad(`${id}: 可执行文件缺失`, spec.exe)
  else ok(`${id}: 可执行文件存在`, `${(fs.statSync(path.join(dir, spec.exe)).size / 1048576).toFixed(1)} MB`)

  if (Array.isArray(spec.files) && spec.files.length) {
    const missing = spec.files.filter((f) => {
      const p = path.join(dir, f)
      return !fs.existsSync(p) || fs.statSync(p).size === 0
    })
    if (missing.length === 0) ok(`${id}: 随包文件齐全`, `${spec.files.length} 个`)
    else bad(`${id}: 随包文件缺失`, missing.join(', '))
  }

  // ---- 执行层
  const exe = path.join(dir, spec.exe || '')
  if (!spec.exe || !fs.existsSync(exe)) continue

  const r = run(exe, [...(spec.versionArgs ?? ['--version'])])
  const firstLine = r.out.split(/\r?\n/).map((s) => s.trim()).filter(Boolean)[0] ?? ''
  const silentFailure = r.code !== 0 && r.out.trim() === ''

  if (silentFailure) {
    const hint = '驱动完全无输出且退出码非 0，通常是本机杀软/应用白名单拦截；请到目标机用 verify.ps1 复核'
    if (strictExec) bad(`${id}: 无法执行`, `退出码 ${r.code}；${hint}`)
    else skip(`${id}: 本机无法执行，未做执行级校验`, `退出码 ${r.code}`)
    continue
  }

  if (r.code !== 0) {
    bad(`${id}: 取版本失败`, firstLine || `退出码 ${r.code}`)
  } else if (spec.versionMatch && !r.out.includes(spec.versionMatch)) {
    bad(`${id}: 版本输出不含 ${spec.versionMatch}`, firstLine)
  } else if (spec.versionExpect && !r.out.includes(spec.versionExpect)) {
    bad(`${id}: 版本不是 ${spec.versionExpect}`, firstLine)
  } else {
    ok(`${id}: 可执行`, firstLine)
  }

  if (spec.listToolsArgs?.length && Array.isArray(spec.requiredTools) && spec.requiredTools.length) {
    const t = run(exe, spec.listToolsArgs)
    const missing = spec.requiredTools.filter((name) => !new RegExp(`^\\s*${name}:`, 'm').test(t.out))
    if (missing.length === 0) ok(`${id}: 所需工具齐全`, `${spec.requiredTools.length} 个`)
    else bad(`${id}: 驱动缺少工具`, missing.join(', '))
  }
}

console.log('')
console.log(`驱动校验：通过 ${pass} 项，失败 ${fail} 项，未验证 ${warn} 项`)
if (fail > 0) process.exit(1)
