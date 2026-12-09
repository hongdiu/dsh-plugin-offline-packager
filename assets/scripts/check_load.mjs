#!/usr/bin/env node
/**
 * check_load.mjs —— 插件在"真实宿主解析链"下能否加载（通用版，不写死插件名）
 *
 * 做法：搭一个假的 profile 目录树
 *   <临时>/profiles/node_modules/@deepseek-ai  -> junction 到真实宿主包（父级拦截层）
 *   <临时>/profiles/desktop/node_modules/<插件> -> 载荷副本
 * 然后直接 import 每个插件入口，验证：
 *   - 插件自己的 dependencies 解析到**它自带的副本**，不串到宿主版本
 *   - peerDependencies 能解析到宿主那份（离线机器上没有宿主包就是装不进去）
 *   - 入口导出的 name / apply 符合 cordis 插件约定
 *
 * 宿主包目录可用环境变量 DSH_PROFILES_NM 覆盖；不存在则跳过（记为 SKIP，不算失败）。
 */
import fs from 'node:fs'
import path from 'node:path'
import { execFileSync } from 'node:child_process'
import { pathToFileURL, fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const hostNM = process.env.DSH_PROFILES_NM || 'C:/Users/Administrator/.dsh/profiles/node_modules'
const testRoot = path.join(root, '_test', `load-${Date.now()}`)
const profileDir = path.join(testRoot, 'profiles', 'desktop')
const profileNM = path.join(profileDir, 'node_modules')

let pass = 0
let fail = 0
let skip = 0
function ok(w, d = '') { pass++; console.log(`  [PASS] ${w}${d ? '  ' + d : ''}`) }
function bad(w, d = '') { fail++; console.log(`  [FAIL] ${w}${d ? '  ' + d : ''}`) }
function skp(w, d = '') { skip++; console.log(`  [SKIP] ${w}${d ? '  ' + d : ''}`) }

// 扫描载荷里的插件（每个带 package.json 的子目录）
const pluginRoot = path.join(root, 'payload/plugins')
const plugins = []
if (fs.existsSync(pluginRoot)) {
  for (const d of fs.readdirSync(pluginRoot, { withFileTypes: true })) {
    if (!d.isDirectory()) continue
    const pkgPath = path.join(pluginRoot, d.name, 'package.json')
    if (fs.existsSync(pkgPath)) {
      const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'))
      plugins.push({ dirName: d.name, name: pkg.name || d.name, pkg })
    }
  }
}
if (plugins.length === 0) {
  bad('payload/plugins 下没有插件', pluginRoot)
  process.exit(1)
}

console.log('== 1. 搭宿主解析环境')
const hostScope = path.join(hostNM, '@deepseek-ai')
if (!fs.existsSync(hostScope)) {
  skp('没有找到宿主包目录', hostNM)
  console.log('')
  console.log('加载测试跳过（本机没有 dsh 安装时属正常）')
  process.exit(0)
}

fs.mkdirSync(profileNM, { recursive: true })
const mirror = path.join(testRoot, 'profiles', 'node_modules', '@deepseek-ai')
fs.mkdirSync(path.dirname(mirror), { recursive: true })
fs.symlinkSync(hostScope, mirror, 'junction')
ok('宿主 @deepseek-ai 已镜像', `${fs.readdirSync(mirror).length} 个包`)

for (const p of plugins) {
  const src = path.join(pluginRoot, p.dirName)
  const dst = path.join(profileNM, p.name)
  fs.cpSync(src, dst, { recursive: true, dereference: false })
  ok('载荷已就位于假 profile', p.name)
}

console.log('== 2. 解析优先级')
/**
 * 在指定目录下做 ESM 解析。
 * import.meta.resolve 的基准是"脚本文件所在目录"，chdir 改不动，只能另起进程。
 */
function resolveIn(dir, spec) {
  const script = `try{console.log(import.meta.resolve('${spec}'))}catch(e){console.log('ERR:'+e.code)}`
  const out = execFileSync(process.execPath, ['--input-type=module', '-e', script], {
    cwd: dir, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  }).trim()
  if (out.startsWith('ERR:')) throw new Error(out)
  return out
}

const norm = (s) => s.replaceAll('\\', '/')
for (const p of plugins) {
  const dir = path.join(profileNM, p.name)

  for (const dep of Object.keys(p.pkg.dependencies ?? {})) {
    try {
      const url = norm(resolveIn(dir, dep))
      if (url.includes(norm(testRoot))) ok(`${p.name}: ${dep} 用自带副本`)
      else bad(`${p.name}: ${dep} 串到了宿主副本`, url)
    } catch (e) {
      bad(`${p.name}: ${dep} 无法解析`, e.message)
    }
  }

  for (const peer of Object.keys(p.pkg.peerDependencies ?? {})) {
    try {
      const url = norm(resolveIn(dir, peer))
      if (url.includes(norm(testRoot))) bad(`${p.name}: peer ${peer} 解析到了包内`, '会与宿主实例冲突')
      else ok(`${p.name}: peer ${peer} 由宿主提供`)
    } catch (e) {
      bad(`${p.name}: peer ${peer} 无法解析`, `${e.message}（宿主版本可能过旧）`)
    }
  }
}

console.log('== 3. 入口导出')
for (const p of plugins) {
  const dir = path.join(profileNM, p.name)
  const candidates = [p.pkg.main, 'index.js', 'lib/index.js'].filter(Boolean)
  const entryName = candidates.find((c) => fs.existsSync(path.join(dir, c)))
  if (!entryName) {
    bad(`${p.name}: 找不到入口文件`, candidates.join(' / '))
    continue
  }
  try {
    const t0 = Date.now()
    const mod = await import(pathToFileURL(path.join(dir, entryName)).href)
    const name = mod.name ?? mod.default?.name
    const apply = mod.apply ?? mod.default?.apply
    const ms = Date.now() - t0
    // cordis 插件的硬性要求是"能被调用"，name 只用于展示，插件可以自己起（如 AgService）
    if (typeof apply === 'function') ok(`${p.name}: 可加载且导出 apply`, `${name ?? '?'} / ${ms} ms`)
    else bad(`${p.name}: 缺少 apply，不是 cordis 插件`)
    if (typeof name !== 'string' || name === '') skp(`${p.name}: 未导出 name`, '不影响加载')
  } catch (e) {
    bad(`${p.name}: 加载失败`, e.message)
  }
}

console.log('')
console.log(`加载测试：通过 ${pass} 项，失败 ${fail} 项，跳过 ${skip} 项`)
if (fail > 0) process.exit(1)
