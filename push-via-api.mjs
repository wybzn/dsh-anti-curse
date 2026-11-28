/**
 * push-via-api.mjs — 用 GitHub REST API 提交，绕开常被阻断的 git:// 与 https://git 协议。
 *
 * 只需要能访问 https://api.github.com（浏览器能开 GitHub 通常就够）。
 *
 * 用法：
 *   $env:GITHUB_TOKEN = "github_pat_xxx"     # 或 ghp_xxx，需 contents:write
 *   node push-via-api.mjs
 *
 * 行为：
 *   1. 读取远程分支当前 commit 作为 parent
 *   2. 把当前目录（排除 .git / node_modules / *.tgz）全部文件上传为 blob
 *   3. 用「全新的 tree」创建一次 commit —— 远程多余的文件（如旧 tgz）会被一并删除
 *   4. 把分支 ref 指向新 commit
 *   5. 打印远程内容核对结果
 *
 * 幂等：重复执行只会多一个内容相同的 commit。
 */
import fs from 'node:fs'
import path from 'node:path'

const OWNER = process.env.DSH_REPO_OWNER || 'wybzn'
const REPO = process.env.DSH_REPO_NAME || 'dsh-anti-curse'
const BRANCH = process.env.DSH_REPO_BRANCH || 'main'

// token 来源优先级：环境变量 > --token-file=<path>
// --token-file 让调用方不必把 token 写进命令行/环境变量（也就不会进 shell 历史或对话记录）
const tokenFileArg = process.argv.find((a) => a.startsWith('--token-file='))
const tokenFile = tokenFileArg ? tokenFileArg.slice('--token-file='.length) : null
let TOKEN = process.env.GITHUB_TOKEN || process.env.GH_TOKEN || ''
if (!TOKEN && tokenFile && fs.existsSync(tokenFile)) {
  // 文件里可能存着多个 token（例如一行旧的只读 fine-grained + 一行可写的 classic）。
  // 优先取 classic PAT（ghp_），其次取最后一个非空行。
  const lines = fs
    .readFileSync(tokenFile, 'utf8')
    .split(/\r?\n/)
    .map((s) => s.trim())
    .filter(Boolean)
  TOKEN = lines.find((l) => l.startsWith('ghp_')) || lines[lines.length - 1] || ''
}

const SKIP_DIRS = new Set(['.git', 'node_modules'])
const SKIP_EXT = new Set(['.tgz', '.log'])

if (!TOKEN) {
  console.error('FAIL: GITHUB_TOKEN is not set.')
  console.error('  create one at https://github.com/settings/tokens (needs "contents: read and write")')
  console.error('  then:  $env:GITHUB_TOKEN = "github_pat_xxx"')
  process.exit(2)
}

const API = `https://api.github.com/repos/${OWNER}/${REPO}`

async function api(pathname, init = {}) {
  const res = await fetch(API + pathname, {
    ...init,
    headers: {
      accept: 'application/vnd.github+json',
      authorization: `Bearer ${TOKEN}`,
      'x-github-api-version': '2022-11-28',
      'user-agent': 'dsh-push-via-api',
      ...(init.body ? { 'content-type': 'application/json' } : {}),
      ...(init.headers || {}),
    },
  })
  const text = await res.text()
  let json = null
  try {
    json = text ? JSON.parse(text) : null
  } catch {
    /* non-json */
  }
  if (!res.ok) {
    const msg = json?.message || text.slice(0, 200)
    throw new Error(`${init.method || 'GET'} ${pathname} -> ${res.status} ${msg}`)
  }
  return json
}

function collect(dir = '.', out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (SKIP_DIRS.has(e.name)) continue
    const p = path.join(dir, e.name)
    if (e.isDirectory()) {
      collect(p, out)
      continue
    }
    if (SKIP_EXT.has(path.extname(e.name).toLowerCase())) continue
    out.push(p)
  }
  return out
}

const message =
  process.env.DSH_COMMIT_MSG ||
  'feat: dsh-anti-curse 0.1.0 - strip client identity headers that trigger provider refusal'

try {
  console.log(`repo   : ${OWNER}/${REPO}`)
  console.log(`branch : ${BRANCH}`)

  const ref = await api(`/git/ref/heads/${BRANCH}`)
  const parentSha = ref.object.sha
  console.log(`parent : ${parentSha.slice(0, 10)}`)

  const files = collect('.').sort()
  console.log(`files  : ${files.length}`)

  const entries = []
  for (const f of files) {
    const rel = f.split(path.sep).join('/')
    const buf = fs.readFileSync(f)
    const blob = await api('/git/blobs', {
      method: 'POST',
      body: JSON.stringify({ content: buf.toString('base64'), encoding: 'base64' }),
    })
    entries.push({ path: rel, mode: '100644', type: 'blob', sha: blob.sha })
    console.log(`  blob ${rel.padEnd(24)} ${String(buf.length).padStart(6)} bytes`)
  }

  // 不传 base_tree：这是一棵"全量替换"的树，远程多余文件会被删除
  const tree = await api('/git/trees', {
    method: 'POST',
    body: JSON.stringify({ tree: entries }),
  })
  console.log(`tree   : ${tree.sha.slice(0, 10)}`)

  const commit = await api('/git/commits', {
    method: 'POST',
    body: JSON.stringify({ message, tree: tree.sha, parents: [parentSha] }),
  })
  console.log(`commit : ${commit.sha.slice(0, 10)}`)

  await api(`/git/refs/heads/${BRANCH}`, {
    method: 'PATCH',
    body: JSON.stringify({ sha: commit.sha, force: true }),
  })
  console.log('ref    : updated')

  // 核对
  const after = await api(`/git/ref/heads/${BRANCH}`)
  const tree2 = await api(`/git/trees/${after.object.sha}?recursive=1`)
  console.log('')
  console.log('---- remote tree now ----')
  for (const t of tree2.tree) {
    console.log(`  ${t.path.padEnd(26)} ${t.size ?? ''}`)
  }
  console.log('')
  console.log(`DONE  ${OWNER}/${REPO}@${BRANCH} -> ${after.object.sha}`)
} catch (e) {
  console.error(`FAIL: ${e.message}`)
  process.exit(3)
}
