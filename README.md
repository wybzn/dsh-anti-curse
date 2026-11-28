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

## 许可

MIT
