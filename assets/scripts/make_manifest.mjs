#!/usr/bin/env node
/**
 * make_manifest.mjs —— 生成 MANIFEST.json（文件清单 + SHA256）
 *
 * 目标机器上可以用它逐个核对文件是否在传输中被破坏：
 *   certutil -hashfile <文件> SHA256
 */
import fs from 'node:fs'
import path from 'node:path'
import crypto from 'node:crypto'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const SKIP_DIRS = new Set(['_test', 'node_modules_cache', '.git'])
const SKIP_FILES = new Set(['MANIFEST.json', 'build_test_log.txt'])

const entries = []

function walk(dir, relBase = '') {
  for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
    const abs = path.join(dir, item.name)
    const rel = relBase ? `${relBase}/${item.name}` : item.name
    if (item.isDirectory()) {
      if (SKIP_DIRS.has(item.name)) continue
      walk(abs, rel)
    } else if (item.isFile()) {
      if (relBase === '' && SKIP_FILES.has(item.name)) continue
      entries.push(rel)
    }
  }
}

walk(root)
// 只登记分发内容：载荷、脚本、说明、根目录入口文件
const shipped = entries.filter(rel =>
  rel.startsWith('payload/') ||
  rel.startsWith('scripts/') ||
  /^[^/]+\.(ps1|cmd|md)$/.test(rel),
)
shipped.sort()

const files = shipped.map(rel => {
  const abs = path.join(root, rel)
  const buf = fs.readFileSync(abs)
  return {
    path: rel.replaceAll('\\', '/'),
    bytes: buf.length,
    sha256: crypto.createHash('sha256').update(buf).digest('hex'),
  }
})

const manifest = {
  name: path.basename(root),
  generatedAt: new Date().toISOString(),
  fileCount: files.length,
  totalBytes: files.reduce((sum, f) => sum + f.bytes, 0),
  files,
}

fs.writeFileSync(path.join(root, 'MANIFEST.json'), JSON.stringify(manifest, null, 2) + '\n', 'utf8')
console.log(`MANIFEST.json 已生成：${files.length} 个文件，共 ${(manifest.totalBytes / 1048576).toFixed(1)} MB`)
