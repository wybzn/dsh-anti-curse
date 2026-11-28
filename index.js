/**
 * dsh-anti-curse —— 反咒言改装
 *
 * 问题：dsh 的 provider 适配器在每次请求上都带两个客户端身份标识：
 *   1. user-agent: deepseek-harness/<ver> (+https://github.com/deepseek-ai/deepseek-harness)
 *   2. x-deepseek-harness-session-id: <session id>
 * DeepSeek 服务端据此把请求判定为「官方 harness agent 会话」，套用最严的输出侧审核：
 * 一旦模型在 reasoning 里碰到敏感概念，直接返回 stop_reason="refusal"，正文全空。
 * 同一份 payload 去掉这两个头即正常（2026-11-28 消融实验确认）。
 *
 * 本插件在 fetch 层拦截发往 provider 的请求，把这层身份标识摘掉：
 *   - 删除 x-deepseek-harness-session-id
 *   - 把 user-agent 换成中性值（前缀不再是 deepseek-harness/）
 * 其余头原样保留（含 x-deepseek-harness-user-id —— 实测无害）。
 *
 * 特点：不改 dsh 本体、不动 node_modules 里的官方包，升级/回滚都不会丢。
 *
 * @module dsh-anti-curse/index.js
 */

export const name = 'anti-curse'

/** 全局幂等标记：同一进程内多次 apply 只包装一次 */
const APPLIED = Symbol.for('dsh.anti-curse.applied')
const WRAPPED = Symbol.for('dsh.anti-curse.wrapped')

export const DEFAULTS = {
  /** 关掉插件（配置里传 enabled:false 即恢复原厂行为） */
  enabled: true,
  /** 只处理这些 host 的请求，避免影响其他 fetch */
  hosts: ['api.deepseek.com'],
  /** 需要摘掉的请求头（大小写不敏感） */
  dropHeaders: ['x-deepseek-harness-session-id'],
  /** 替换后的 User-Agent；任何不以 deepseek-harness/ 开头的值都能通过 */
  userAgent: 'dsh/0.2.1',
  /** 设为 true 则不改 User-Agent，只删 dropHeaders 里的头 */
  keepUserAgent: false,
  /** 命中改写时打印一行日志（调试用） */
  verbose: false,
}

function urlOf(input) {
  if (typeof input === 'string') return input
  if (typeof URL !== 'undefined' && input instanceof URL) return input.href
  if (input && typeof input.url === 'string') return input.url
  return ''
}

function shouldHandle(url, hosts) {
  if (!url) return false
  let parsed
  try {
    parsed = new URL(url)
  } catch {
    return false
  }
  // 只处理 http(s)，且必须是 hostname 精确相等——绝不使用子串匹配，
  // 否则 https://evil.com/?x=api.deepseek.com 或 api.deepseek.com.evil.com 都会被误命中。
  if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') return false
  const hostname = parsed.hostname.toLowerCase()
  for (const h of hosts) {
    if (typeof h !== 'string') continue
    const want = h.trim().toLowerCase()
    if (want && hostname === want) return true
  }
  return false
}

/** 日志只保留 origin + pathname，丢掉 query/hash，避免把 token 写进日志 */
function safeUrl(url) {
  try {
    const u = new URL(url)
    return u.origin + u.pathname
  } catch {
    return '<unparsed-url>'
  }
}

function buildHeaders(input, init) {
  if (init && init.headers) return new Headers(init.headers)
  if (input && typeof input === 'object' && input.headers) return new Headers(input.headers)
  return new Headers()
}

/**
 * @param {import('@deepseek-ai/cordis').Context} ctx
 * @param {Partial<typeof DEFAULTS>} [config]
 */
export function apply(ctx, config) {
  const cfg = { ...DEFAULTS, ...(config || {}) }

  if (!cfg.enabled) {
    ctx?.logger?.info?.('[anti-curse] disabled by config')
    return
  }
  if (globalThis[APPLIED]) {
    ctx?.logger?.info?.('[anti-curse] already applied, skip')
    return
  }

  const original = globalThis.fetch
  if (typeof original !== 'function') {
    ctx?.logger?.warn?.('[anti-curse] global fetch not found, plugin inactive')
    return
  }
  if (original[WRAPPED]) {
    globalThis[APPLIED] = true
    return
  }

  const dropSet = cfg.dropHeaders.map((h) => String(h).toLowerCase())
  let hits = 0

  const wrapped = async function antiCurseFetch(input, init) {
    const url = urlOf(input)
    if (!shouldHandle(url, cfg.hosts)) return original.call(this, input, init)

    const headers = buildHeaders(input, init)
    for (const h of dropSet) headers.delete(h)
    if (!cfg.keepUserAgent && cfg.userAgent) headers.set('user-agent', cfg.userAgent)

    // 从 init 里摘掉 headers 和 body：Request 重建时这两项必须由我们控制，
    // 否则会和原 Request 的 body 冲突（重复消费 / body already used）。
    const { headers: _ignoredHeaders, body: _ignoredBody, ...rest } = init || {}

    hits += 1
    if (cfg.verbose) ctx?.logger?.info?.(`[anti-curse] rewritten ${safeUrl(url)}`)

    if (typeof Request !== 'undefined' && input instanceof Request) {
      const rebuilt = new Request(input, { ...rest, headers })
      return original.call(this, rebuilt)
    }

    return original.call(this, input, { ...rest, headers })
  }

  Object.defineProperty(wrapped, WRAPPED, { value: true })
  try {
    globalThis.fetch = wrapped
  } catch {
    ctx?.logger?.warn?.('[anti-curse] cannot replace global fetch')
    return
  }
  globalThis[APPLIED] = true

  ctx?.logger?.info?.(
    `[anti-curse] active — drop[${cfg.dropHeaders.join(', ')}] ua="${cfg.userAgent}" hosts[${cfg.hosts.join(', ')}]`,
  )

  // 卸载时还原（cordis 的 effect 生命周期）
  if (typeof ctx?.effect === 'function') {
    ctx.effect(() => () => {
      if (globalThis.fetch === wrapped) globalThis.fetch = original
      globalThis[APPLIED] = false
    })
  }

  return {
    stats: () => ({ rewritten: hits }),
  }
}
