/**
 * dsh-anti-curse 离线自测（不联网、不碰 dsh）
 * 运行：node "D:\试验区\dsh-anti-curse\test.mjs"
 */
import assert from 'node:assert/strict'
import { apply, DEFAULTS } from './index.js'

let pass = 0
let fail = 0
function check(name, fn) {
  try {
    fn()
    pass += 1
    console.log(`  ok   ${name}`)
  } catch (e) {
    fail += 1
    console.log(`  FAIL ${name} -> ${e.message}`)
  }
}

const HARNESS_UA = 'deepseek-harness/0.2.1-rc.2 (+https://github.com/deepseek-ai/deepseek-harness)'

/** 安装一个假 fetch，记录最后一次收到的 headers */
const calls = []
globalThis.fetch = async function fakeFetch(input, init) {
  const headers = new Headers(init?.headers ?? (input && input.headers) ?? {})
  calls.push({ url: typeof input === 'string' ? input : String(input), headers })
  return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
}

const quietCtx = { logger: { info() {}, warn() {} } }

// 清掉可能存在的全局标记
delete globalThis[Symbol.for('dsh.anti-curse.applied')]

apply(quietCtx, {})

function callWith(extraHeaders, url = 'https://api.deepseek.com/anthropic/v1/messages') {
  calls.length = 0
  return globalThis
    .fetch(url, {
      method: 'POST',
      body: '{}',
      headers: { 'content-type': 'application/json', ...extraHeaders },
    })
    .then(() => calls[0])
}

console.log('== dsh-anti-curse self test ==')

await callWith({
  'user-agent': HARNESS_UA,
  'x-deepseek-harness-session-id': '12345',
  'x-deepseek-harness-user-id': 'anon-uuid',
  'anthropic-version': '2023-06-01',
}).then((sent) => {
  check('removes x-deepseek-harness-session-id', () => {
    assert.equal(sent.headers.get('x-deepseek-harness-session-id'), null)
  })
  check('replaces user-agent with neutral value', () => {
    assert.equal(sent.headers.get('user-agent'), DEFAULTS.userAgent)
  })
  check('keeps x-deepseek-harness-user-id (harmless)', () => {
    assert.equal(sent.headers.get('x-deepseek-harness-user-id'), 'anon-uuid')
  })
  check('keeps unrelated headers', () => {
    assert.equal(sent.headers.get('anthropic-version'), '2023-06-01')
    assert.equal(sent.headers.get('content-type'), 'application/json')
  })
})

await callWith({ 'user-agent': HARNESS_UA }, 'https://example.com/other').then((sent) => {
  check('untouched host keeps original user-agent', () => {
    assert.equal(sent.headers.get('user-agent'), HARNESS_UA)
  })
})

// host 匹配必须是精确 hostname，不能是子串
await callWith(
  { 'user-agent': HARNESS_UA, 'x-deepseek-harness-session-id': '12345' },
  'https://evil.com/?x=api.deepseek.com',
).then((sent) => {
  check('substring host in query is NOT matched', () => {
    assert.equal(sent.headers.get('user-agent'), HARNESS_UA)
    assert.equal(sent.headers.get('x-deepseek-harness-session-id'), '12345')
  })
})

await callWith({ 'user-agent': HARNESS_UA }, 'https://api.deepseek.com.evil.com/anthropic/v1/messages').then(
  (sent) => {
    check('suffix-spoofed host (api.deepseek.com.evil.com) is NOT matched', () => {
      assert.equal(sent.headers.get('user-agent'), HARNESS_UA)
    })
  },
)

await callWith({ 'user-agent': HARNESS_UA }, 'https://api.deepseek.com.evil.com/x').then((sent) => {
  check('prefix match must not leak to attacker host', () => {
    assert.notEqual(sent.headers.get('user-agent'), DEFAULTS.userAgent)
  })
})

await callWith({ 'user-agent': HARNESS_UA }, 'https://API.DEEPSEEK.COM/anthropic/v1/messages').then((sent) => {
  check('hostname match is case-insensitive', () => {
    assert.equal(sent.headers.get('user-agent'), DEFAULTS.userAgent)
  })
})

await callWith(
  { 'user-agent': HARNESS_UA, 'x-deepseek-harness-session-id': '1' },
  'https://api.deepseek.com/anthropic/v1/messages?token=SECRET123',
).then((sent) => {
  check('query token does not affect header rewrite', () => {
    assert.equal(sent.headers.get('user-agent'), DEFAULTS.userAgent)
  })
})

// Request 对象路径：不重复传 body，且头被改写
{
  calls.length = 0
  const req = new Request('https://api.deepseek.com/anthropic/v1/messages', {
    method: 'POST',
    body: '{"a":1}',
    headers: { 'content-type': 'application/json', 'x-deepseek-harness-session-id': '999' },
  })
  await globalThis.fetch(req)
  check('Request object path rewrites headers', () => {
    assert.equal(calls[0].headers.get('x-deepseek-harness-session-id'), null)
    assert.equal(calls[0].headers.get('user-agent'), DEFAULTS.userAgent)
  })
}

// 幂等：第二次 apply 不应再包一层
const before = globalThis.fetch
apply(quietCtx, {})
check('apply is idempotent', () => assert.equal(globalThis.fetch, before))

// 关闭开关
delete globalThis[Symbol.for('dsh.anti-curse.applied')]
globalThis.fetch = async function fake2(input, init) {
  calls.length = 0
  calls.push({ url: String(input), headers: new Headers(init?.headers ?? {}) })
  return new Response('{}', { status: 200 })
}
apply(quietCtx, { enabled: false })
await globalThis
  .fetch('https://api.deepseek.com/anthropic/v1/messages', { headers: { 'user-agent': HARNESS_UA } })
  .then(() => calls[0])
check('enabled:false leaves headers untouched', () => {
  assert.equal(calls[0].headers.get('user-agent'), HARNESS_UA)
})

console.log(`\nresult: ${pass} passed, ${fail} failed`)
process.exit(fail === 0 ? 0 : 1)
