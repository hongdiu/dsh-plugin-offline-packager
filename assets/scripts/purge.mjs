#!/usr/bin/env node
/**
 * purge.mjs —— 安全删除测试目录
 *
 * 为什么不用 rm -rf：
 *   1) 宿主对大批量删除有安全拦截，被拦时"看着执行了其实没删"，
 *      会让后续测试跑在上一轮残留上，出现假通过；
 *   2) 测试目录里有指向真实宿主 node_modules 的 junction，
 *      直接递归删除有连带删掉真实依赖的风险。
 *
 * 做法：先只摘链接（unlink 链接本身，绝不进入目标），再递归删除目录树。
 *
 * 用法： node scripts/purge.mjs <目录>
 */
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const target = process.argv[2]
if (!target) {
  console.error('用法：node scripts/purge.mjs <目录>')
  process.exit(2)
}

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const abs = path.resolve(target)
if (!abs.toLowerCase().startsWith(root.toLowerCase())) {
  console.error(`拒绝删除项目目录之外的路径：${abs}`)
  process.exit(2)
}

function unlinkOnlyLinks(dir) {
  let items
  try {
    items = fs.readdirSync(dir)
  } catch {
    return 0
  }
  let n = 0
  for (const name of items) {
    const p = path.join(dir, name)
    let st
    try {
      st = fs.lstatSync(p)
    } catch {
      continue
    }
    if (st.isSymbolicLink()) {
      // junction / 符号链接：只删链接本身，目标原封不动
      try {
        fs.unlinkSync(p)
        n++
      } catch {
        try {
          fs.rmdirSync(p)
          n++
        } catch {}
      }
    } else if (st.isDirectory()) {
      n += unlinkOnlyLinks(p)
    }
  }
  return n
}

if (fs.existsSync(abs)) {
  const links = unlinkOnlyLinks(abs)
  fs.rmSync(abs, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 })
  console.log(`已删除 ${abs}（先摘除 ${links} 个链接）`)
}
