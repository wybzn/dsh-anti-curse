# dsh-anti-curse

> 反咒言改装：摘掉 dsh 请求上会让 DeepSeek 服务端把整条会话判成「官方 agent 客户端」的**客户端身份标识**。

## 症状

原版 dsh 会出现下面这些现象，换任何别的客户端（官方网页、自建前端、curl）都正常：

- 某些话题一问就被拒，回复**整段空白**，正文一个字都没有
- 旧版更惨：直接报 `DeepSeek Messages stream: unsupported stop reason refusal`（`MALFORMED_RESPONSE`），会话卡死，之后每一轮都炸
- 看起来像「有屏蔽词表」，但换个说法还是炸，或者同一句话有时能过有时不能

## 根因

dsh 的 provider 适配器在**每一次**请求上都带两个身份头：

```
user-agent: deepseek-harness/0.2.1-rc.2 (+https://github.com/deepseek-ai/deepseek-harness)
x-deepseek-harness-session-id: <session id>
```

DeepSeek 服务端据此判定「这是官方 harness 的 agent 会话」，套用最严的输出侧审核：一旦模型在 reasoning 里碰到敏感概念，直接回 `stop_reason: "refusal"`，正文全空。

**消融实验（2026-11-28，同一份 payload / 同一个 key / 同一个模型，只换请求头）**：

| 请求头 | `stop_reason` |
|---|---|
| 都不带 | `end_turn` ✅ |
| 只带 `user-agent: deepseek-harness/*` | `refusal` ❌ |
| 只带 `x-deepseek-harness-session-id`（空值 / `0` / uuid / 改大小写 全部一样） | `refusal` ❌ |
| 只带 `x-deepseek-harness-user-id` | `end_turn` ✅ |
| `user-agent: dsh/0.2.1` 或 `deepseek-harness-free/0.2.1` | `end_turn` ✅ |

判定规则：
- `user-agent` **前缀匹配** `deepseek-harness/` → 拒
- `x-deepseek-harness-session-id` **存在即拒**，不看值

官方到 `0.2.3-alpha.2` 仍然保留这两个头（`@deepseek-ai/dsh-llm` 的 `APP_IDENTITY` 注释写着 "nothing can suppress attribution entirely"），所以这不是等升级就能好的 bug，是设计。

## 本插件做什么

在 **fetch 层**拦截发往 provider 的请求，把身份标识摘掉：

- 删除 `x-deepseek-harness-session-id`
- 把 `user-agent` 换成中性值（默认 `dsh/0.2.1`）
- 其他头原样保留（含 `x-deepseek-harness-user-id`，实测无害）

**不改 dsh 本体、不动 `node_modules` 里的官方包**，所以 `npm` 升级、`purge_revert`、重装都不会把它冲掉。

## 安装

### 方式 A：install.ps1（推荐）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<本目录>\install.ps1"
```

脚本会：打包 → 放进 `~/.dsh/plugins/` → 复制到 `profiles/web/node_modules/` → 在 `profiles/web/package.json` 的 `dsh.profile.bundles` 里登记 → 打印后续步骤。**装完必须重启 dsh。**

### 方式 B：手工

1. 把整个 `dsh-anti-curse/` 目录复制到
   `~/.dsh/profiles/web/node_modules/dsh-anti-curse/`
2. 编辑 `~/.dsh/profiles/web/package.json`：

```json
{
  "dsh": { "profile": { "bundles": [
      "...",
      "dsh-anti-curse"
  ] } },
  "dependencies": {
      "dsh-anti-curse": "file:C:/Users/<you>/.dsh/plugins/dsh-anti-curse-0.1.0.tgz"
  }
}
```

3. 重启 dsh

### 方式 C：npm 包 / git 源

```json
"dependencies": { "dsh-anti-curse": "github:<you>/dsh-anti-curse" }
```

## 配置

在 `~/.dsh/profiles/web/cordis.patch.yml` 里按 id 覆盖：

```yaml
- id: anti-curse
  config:
    enabled: true
    hosts: ['api.deepseek.com']
    dropHeaders: ['x-deepseek-harness-session-id']
    userAgent: 'dsh/0.2.1'
    keepUserAgent: false
    verbose: false
```

| 键 | 默认 | 说明 |
|---|---|---|
| `enabled` | `true` | `false` 即恢复原厂行为 |
| `hosts` | `['api.deepseek.com']` | 只处理这些 host，其他 fetch 不受影响 |
| `dropHeaders` | `['x-deepseek-harness-session-id']` | 要删除的头 |
| `userAgent` | `'dsh/0.2.1'` | 替换值；只要不以 `deepseek-harness/` 开头就有效 |
| `keepUserAgent` | `false` | `true` 则只删头、不改 UA |
| `verbose` | `false` | 每次改写打一行日志 |

## 验证

**离线自测**（不联网、不碰 dsh）：

```powershell
node "<本目录>\test.mjs"
```

期望：`result: 7 passed, 0 failed`。

**线上验证**（重启 dsh 后）：直接问一句原本必炸的话。修好了就是正常回答；没修好会看到空白或旧版报错。想更确定，看 dsh 日志里有没有 `[anti-curse] active — drop[...]`。

## 卸载

删掉 `~/.dsh/profiles/web/node_modules/dsh-anti-curse/`，再从 `dsh.profile.bundles` 里移除 `"dsh-anti-curse"`，重启。

## 局限

- 这套判定在**服务端**。哪天服务端换匹配规则（认别的特征，或者干脆按 API key 归因），插件立刻失效——它只摘头，不改变请求的其他指纹。
- 只处理裸 `fetch` 的调用。如果 dsh 某天改成 `import { fetch } from 'undici'`，需要在插件里同步改拦截点。
- 如果服务端本来就该拒（内容真的违规），摘头不会让它通过——那是另一层。

## 安全隐患（发布前必读）

### 它在做什么，为什么天然高危

本插件替换 `globalThis.fetch`。这是**进程级**改动：一旦装上，进程内所有 `fetch` 调用都会经过它。虽然通过 hostname 白名单把改写限制在 provider 域名，但"替换全局函数"本身就是一个需要被审计的动作。

### 已修的三处

| 版本 | 问题 | 修法 |
|---|---|---|
| 0.1.0 | `shouldHandle` 用 `url.includes(host)` 做子串匹配，`https://evil.com/?x=api.deepseek.com` 会被误判命中，`api.deepseek.com.evil.com` 同理 | 改为 `new URL(url).hostname === host`，精确相等 + 小写归一 + 只接受 http(s) |
| 0.1.0 | `Request` 对象重建时同时传了 `rebuilt` 和原 `init`，`init.body` 会与重建的 body 冲突（可能抛 `body already used`） | 重建前从 `init` 摘掉 `body`/`headers`，仅保留 `signal`、`redirect` 等 |
| 0.1.0 | `verbose` 日志打印完整 URL | 改为只输出 `origin + pathname`，丢掉 query/hash |

`test.mjs` 里有对应的回归用例（含两个 host 伪造场景），`node test.mjs` 应 13/13 通过。

### 仍然存在的风险（不修，只能说明）

1. **全局 fetch 替换**——任何装了这个插件的进程，其全部出站 `fetch` 都经过本插件的代码。这是本设计的固有代价；不想接受就改用 `dsh-fetch-header-rewrite` 那种不替换全局的实现。
2. **供应链风险**——"安全补丁"类插件是分发后门的好载体：它可以读环境变量、改任何请求。**审计方法**：本包零依赖、单文件逻辑、无文件读写、无网络请求（除被代理的原调用），`index.js` 通读一遍约 5 分钟。安装时建议锁版本，不要用 `latest`。
3. **失去可归因性**——摘掉身份头后，服务端无法区分"官方 harness"和"普通 API 用户"。这既是本插件的目的，也意味着出问题时不好定位来源。
4. **只摘头，不改其他指纹**——TLS 指纹、请求体结构、工具 schema 特征全都不变。服务端如改用别的特征判定，本插件静默失效，用户会误以为"已经修好了"。
5. **硬编码 UA 版本**——`dsh/0.2.1` 是写死的。dsh 升到 0.3 之后这个值不会跟着变，想保持一致得手动改配置。
6. **`install.ps1` 会改 `package.json`**——已改为调用 `register.mjs` 做最小改动（文本级插入，失败才回退结构化写回，且用 Node 的 `JSON.stringify` 而非 PowerShell 的 `ConvertTo-Json`，因为后者会把中文路径转义成 `\uXXXX`）。每次改之前都会备份 `package.json.bak-anti-curse-<时间戳>`，注册失败自动还原。
7. **pnpm 会静默清掉它**——插件通过复制目录安装，`pnpm install` 之后目录消失，插件不再生效，但**不会报错**。这是个容易误判"已经装好"的坑，装完别再跑 `pnpm install`。

### 如果只想要最小风险

不要装本插件，改在 `cordis.patch.yml` 里给 `dsh-fetch-header-rewrite` 加两条规则，或者直接用 `dsh-patch-provider-headers.ps1` 改 `lib/index.js`——后者的影响面是单次请求构造，不接管全局 `fetch`。

## 与已有插件的关系

社区里已经有两个**能力重叠**的插件，先说明白，免得看起来像重复造轮子：

| 插件 | 定位 | 与本插件的关系 |
|---|---|---|
| [`dsh-fetch-header-rewrite`](https://www.npmjs.com/package/dsh-fetch-header-rewrite)（npm，0.1.2，2026-08） | **通用**请求头改写器，支持前缀 / 正则规则，可以改任意头 | 上层能力完全覆盖本插件。如果你已经装了它，只需要加两条规则：删 `x-deepseek-harness-session-id`、把 `user-agent` 的前缀换掉 |
| [`dsh-client-masquerade`](https://github.com/ymh0000123/dsh-client-masquerade)（GitHub，14★） | 让 **llm-pi-ai** provider 伪装成 Claude Code / Codex | 目标不同：它换的是另一种 provider 的身份，不处理 `deepseek-official` 的 harness 头 |

**本插件的差异点**只在两处：

1. **开箱即用**——不需要用户先知道要改哪个头。默认配置直接对着这个故障，装上就完事；通用改写器要求用户自己搞清规则。
2. **附带根因文档**——上面那张消融实验表（四组对照 + 值矩阵 + UA 变体）是这个故障的完整复现材料，社区里目前没有。它比插件本身更有价值，可以直接当 issue 报告的证据。

如果你的目标是"让所有人受益"，比发一个新包更高效的做法是：给 `dsh-fetch-header-rewrite` 提一个 preset / PR，把这两个头的默认规则并进去。

## 许可

MIT
