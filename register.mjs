/**
 * register.mjs — 只做一件事：把 "dsh-anti-curse" 加进 profile package.json 的
 * dsh.profile.bundles 数组，保持原文件其余内容与缩进风格。
 *
 * 用法：node register.mjs <path-to-profile-package.json> [--check]
 *
 * 为什么不用 PowerShell 的 ConvertFrom/ConvertTo-Json：
 * PowerShell 5.1 会把非 ASCII 转义成 \uXXXX、重排键顺序、改变缩进；
 * 一旦 profile 里有中文本地路径（例如 file:D:/试验区/...），
 * 全量重写就有把它写坏的风险。这里只做数组追加，其余字节尽量不动。
 */
import fs from 'node:fs'

const target = process.argv[2]
const checkOnly = process.argv.includes('--check')
if (!target) {
  console.error('usage: node register.mjs <package.json> [--check]')
  process.exit(2)
}

const raw = fs.readFileSync(target, 'utf8')
let pkg
try {
  pkg = JSON.parse(raw)
} catch (e) {
  console.error(`FAIL: ${target} is not valid JSON: ${e.message}`)
  process.exit(3)
}

const bundles = pkg?.dsh?.profile?.bundles
if (!Array.isArray(bundles)) {
  console.error('FAIL: package.json has no dsh.profile.bundles array')
  process.exit(4)
}

if (bundles.includes('dsh-anti-curse')) {
  console.log('already registered')
  process.exit(0)
}
if (checkOnly) {
  console.log('not registered')
  process.exit(10)
}

// 优先做文本级插入，最大限度保留原文件格式
const idx = raw.lastIndexOf(']', raw.indexOf('"bundles"'))
if (idx > 0) {
  const before = raw.slice(0, idx)
  const after = raw.slice(idx)
  const indentMatch = before.match(/\n([ \t]+)"[^"]*"\s*$/)
  const indent = indentMatch ? indentMatch[1] : '        '
  const needsComma = !/\[\s*$/.test(before)
  const patched = `${before}${needsComma ? ',' : ''}\n${indent}"dsh-anti-curse"\n${before.match(/\n([ \t]+)\]?$/)?.[1] ?? '      '}${after}`
  try {
    const verify = JSON.parse(patched)
    if (Array.isArray(verify.dsh.profile.bundles) && verify.dsh.profile.bundles.includes('dsh-anti-curse')) {
      fs.writeFileSync(target, patched, 'utf8')
      console.log('appended (text-level edit)')
      process.exit(0)
    }
  } catch {
    /* 文本插入不可靠，回退到结构化写回 */
  }
}

// 回退路径：结构化写回（仍比 PowerShell 安全，中文不会被转义）
bundles.push('dsh-anti-curse')
fs.writeFileSync(target, JSON.stringify(pkg, null, 2) + '\n', 'utf8')
console.log('appended (structured rewrite)')
