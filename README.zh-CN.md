[English](README.md) · [Русский](README.ru.md) · 简体中文

网站：[efimov.page/brow/zh-cn](https://efimov.page/brow/zh-cn/) · [0.6 新功能](https://efimov.page/brow/zh-cn/0.6/)

> 本文是[英文 README](README.md) 的译文。英文版可能比译文更新，两者不一致时以英文版为准。

# Brow：在 MacBook 刘海里管好 Claude Code 会话，查看所有账号的额度

[![CI](https://github.com/efim0v/brow/actions/workflows/ci.yml/badge.svg)](https://github.com/efim0v/brow/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/efim0v/brow)](https://github.com/efim0v/brow/releases/latest)
[![License: GPL-3.0](https://img.shields.io/github/license/efim0v/brow)](LICENSE)
[![Platform: macOS 26+ · Apple silicon](https://img.shields.io/badge/platform-macOS%2026%2B%20%C2%B7%20Apple%20silicon-lightgrey)](#系统要求)

一款免费的 macOS 应用，给同时开着好几个 [Claude Code](https://claude.com/claude-code) 会话的人用，一个账号还是多个账号都行。应用界面是英文的。

- **所有提问，汇成一棵树。** 会话把问题留在刘海里，接着干活；你就在那里回答。
- **会话之间能互相沟通**，不同账号也行，共用的东西轮流使用。
- **按一下，换到另一个账号。** 对话、子智能体、目标和任务都跟着会话一起过去。
- **会话知道自己的额度。** 开始大任务之前先看看还剩多少，也可以一直等到重置。
- **你也看得到额度**：每个账号的 5 小时额度和每周额度，以及各自什么时候重置。
- **Glim**，一只小宠物，你用掉多少，它就吃多少。

**[下载 macOS 版 Brow](https://github.com/efim0v/brow/releases/latest/download/Brow.zip)** 或 `brew install --cask efim0v/tap/brow` · macOS 26 或更高版本，Apple 芯片 · [安装说明](#安装)

## 功能

### 所有提问，汇成一棵树

十个会话，十个终端，其中有一个在等你。有了 Brow，Claude 会把问题留在刘海里，说明自己打算怎么做，然后先去做别的。所有提问都在一个地方：可以看列表，停下来等你的会话排在最前；也可以看树，你的各个项目几乎铺满整个屏幕，每个分支上都标着是哪个会话在做。

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-question-v1.png">
  <source type="image/webp" srcset="docs/media/brow-question-v1.webp">
  <img src="docs/media/brow-question-v1.png" width="840" alt="一个会话留下问题，Glim 在刘海旁挥手；提问树铺开在屏幕上，在树旁用 Claude 建议的答案作答，会话随即继续工作">
</picture></p>

你就在那里回答，答案会自己找到提问的会话，换了账号也找得到。会话已经关了，答案就先留着。权限确认还是在终端里问，Brow 会告诉你是哪个终端。

<p align="center">
  <img alt="几乎铺满屏幕的提问树：三个项目及其分支、待回答的问题、进行中的工作，以及每个分支上的会话；树旁展开着一个问题，列出可选答案和 Claude 的建议" src="docs/screenshots/brow-panel-tree-060.png" width="840" />
</p>

### 不同账号的会话，也能互相沟通

同一个账号里的 Claude Code 会话本来就能互发消息。两个账号的会话就算在同一台 Mac 上，也互相看不见。Brow 把它们连起来：它们可以互相提问，也可以轮流使用共用的东西，比如测试服务器。Agents 页面里看得到现在谁在用、用到几点、下一个是谁。

别的会话发来的消息，从来不算你的许可。Brow 只是替会话记住约定，并不会锁住服务器。

<p align="center">
  <img alt="刘海面板里的 Agents：一台测试服务器正在使用，显示剩余时间和下一个会话，下面是两个账号的会话之间的消息" src="docs/screenshots/brow-panel-agents-060.png" width="420" />
</p>

### 把会话迁移到另一个账号

在 **Projects** 里打开会话菜单，选 **Move to**，它就在你的另一个账号里接着做，还在 cmux、“终端”或 iTerm2 的原来位置。对话、子智能体、目标、任务和定时任务一起过去，被中断的工作也会告诉 Claude，让它接着做完。原来的会话留在原处。

每个会话都可以有自己的账号列表，顺序由你来定。一个账号快满时，Brow 会告诉你，按一下就换到下一个。你不按，什么都不会动。已关闭的会话也一样打开：**Resume** 会选好还有余量的账号，并在你点击之前写明是哪一个。

Brow 只适合管理你本人名下的账号。它不会提高任何额度，每个账号都适用 [Anthropic 的条款](https://www.anthropic.com/legal/consumer-terms)。

<p align="center">
  <img alt="一个会话的账号列表，按顺序排列，写明各自用了多少、什么时候重置" src="docs/screenshots/brow-panel-accounts-060.png" width="420" />
  <img alt="正在迁移到另一个账号的会话卡片，显示每一步" src="docs/screenshots/brow-panel-moving-060.png" width="420" />
</p>

### 会话知道自己的额度

对 Claude 说“匀着来，别把每周额度提前用完”。它会看看还剩多少，剩得少就少开几个智能体，也可以一直等到重置，等待期间不消耗 token。

这些都由一个开关打开：**Settings → Claude → Let Claude use Brow**。默认关闭；打开之后，不用再向会话解释什么。[工作原理](docs/mcp.md)（英文）。

### 哪个账号还有余量

把指针移到刘海上，所有账号的 5 小时额度和每周额度就从那里展开，还有距离重置的时间。复制某个账号的启动命令，Claude Code 就以那个账号启动。

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-hero-v4.png">
  <source type="image/webp" srcset="docs/media/brow-hero-v4.webp">
  <img src="docs/media/brow-hero-v4.png" width="840" alt="5 小时额度数字上涨时 Glim 咬了一口；把指针移到刘海上，所有账号的额度展开，Glim 跳进面板；复制有余量账号的启动命令，Claude Code 以该账号启动">
</picture></p>

日历上有所有账号的每周重置日，还有预计的续费日。把指针移到某一天，就能看到那天恢复什么。

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-calendar-v4.png">
  <source type="image/webp" srcset="docs/media/brow-calendar-v4.webp">
  <img src="docs/media/brow-calendar-v4.png" width="840" alt="重置日历：指向某一天，可以看到哪个账号的每周额度在那天重置，或哪个订阅在那天续费">
</picture></p>

### 一键重新登录

某个账号的登录快到期时，Brow 会提前两天告诉你。点一下账号旁边的钥匙，就会运行 `claude auth login`，并打开只属于这个账号的浏览器配置文件。其他账号不受影响。

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-signin-v4.png">
  <source type="image/webp" srcset="docs/media/brow-signin-v4.webp">
  <img src="docs/media/brow-signin-v4.png" width="840" alt="登录过期：点一下钥匙，就会打开该账号专属且已登录的浏览器配置文件，Claude Code 随即重新登录">
</picture></p>

### 所有仓库同一个分支

如果产品分在好几个仓库里，Workspaces（在 Settings → Workspaces 中开启）会给每个功能建一个文件夹：里面是各仓库的 git worktree，都在同一个分支上。Claude Code 在那里启动，看得到整个产品，也没有哪个会话能切走别人的分支。

面板里的 **Projects** 列出所有会话，附上你最近的提问和 Claude 最近的回答，等你的排在最前。点开一个会话，就能看到最近的消息、token 用量和子智能体。每个项目还有提交图和代码行数的变化。[Workspaces 详解](docs/workspaces.md)（英文）。

<p align="center">
  <img alt="刘海面板里的 Projects：每个项目的会话，附状态、你最近的提示词和 Claude 最近的一行，需要你的排在最前" src="docs/screenshots/brow-panel-projects-060.png" width="420" />
  <img alt="刘海面板里的一个项目：工作区以树状显示，其中一个已展开，里面是每个仓库在同一分支上的 worktree 和 Claude Code 会话" src="docs/screenshots/brow-panel-project-060.png" width="420" />
</p>

### Glim：一只吃额度的小宠物

Glim 住在 5 小时数字旁边，数字一涨，它就咬一口。额度用完了，它就睡到重置。蹭它太久，它会生气；额度重置时，它会庆祝一番。不想要的话，关掉 Settings → General → **Show the pet** 就行。

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-glim-v3.png">
  <source type="image/webp" srcset="docs/media/brow-glim-v3.webp">
  <img src="docs/media/brow-glim-v3.png" width="840" alt="刘海旁的 Glim：5 小时额度数字上涨时吃了两次，5 小时额度到 100% 时睡着，重置后醒来，每周额度到 100% 时躲到摄像头后面，每周重置后又出来">
</picture></p>

### 还有这些

- **额度预警**，需要就打开：用到 80% 和 95% 时发一条通知。
- **一键添加账号**：Brow 建好文件夹，再打开 Anthropic 自己的登录流程。
- **复制这一周**：把额度变成一张图，贴到聊天或帖子里。名字要你同意才显示，邮箱从不出现。
- **[`brow` 命令](docs/workspaces.md#the-command-line-tool)**，给脚本用：会话、迁移、提问，以及排队使用共用的服务器。

图里的内容都是虚构的。关于刘海的更多细节见 [`docs/brow.md`](docs/brow.md)（英文）。

## Brow 会在你的 Mac 上做什么

运行之前，值得了解这些。刘海部分：

- **Brow 从 macOS 钥匙串读取 Claude Code 的登录令牌**，只用它调用 Anthropic 的用量（usage）和个人资料（profile）接口。这些接口并非有公开文档的 API，可能会发生变化。令牌不会写入磁盘，也不会记入日志，任何数据都不会发往别处。如果 macOS 不让 Brow 读取某个账号的令牌，该账号旁会显示一把钥匙；点击它，Brow 会向 macOS 申请访问权限。
- **Brow 会查看正在运行的 Claude Code 进程**：只在某个账号的令牌需要刷新或被 Anthropic 拒绝时查看，好让正在工作的会话先自行续期。它读取 `claude`、node、bun 和 deno 进程的命令行，以判断哪些是 Claude Code，从它们的环境中只取 `CLAUDE_CONFIG_DIR`，另外还会读取每个账号最近一次保存提示词的时间（`history.jsonl`）。原因见[常见问题](#brow-会刷新-claude-code-正在使用的令牌吗)。
- **备用令牌刷新默认开启**。如果常规刷新失效，Brow 会运行一个很小的 `claude -p` 请求，这会消耗少量额度，并开启该账号的 5 小时窗口。可在 Settings → Accounts 中关闭；它具体何时运行，见[常见问题](#brow-会消耗我的额度吗)。
- **每个账号的浏览器配置文件都是一个单独的目录**，位于 `~/Library/Application Support/Brow/browser-profiles/` 下。Brow 会设置配置文件的名称，并在其中允许第三方 Cookie，以便登录正常进行。
- **登录时会打开“终端”**，在其中运行 `claude auth login`；macOS 会询问一次是否允许 Brow 控制“终端”。
- **Brow 会把 Claude Code 的首次设置标记为已完成**：在 `~/.claude` 以外的账号文件夹中启动 Claude Code 之前，它会在该文件夹的 `.claude.json` 中设置 `hasCompletedOnboarding`（如果那里没有主题，还会复制你的主题），这样会话就不会打开首次运行向导。
- **开启宠物后，Brow 会请 macOS 在每个账号的 `history.jsonl` 被写入时通知它**，好让宠物在你开始使用 Claude Code 时打起精神。Brow 从不读取这个文件。宠物自己的状态（它的饥饿程度、它看到的最近读数、它被喂过的日子）保存在 `~/Library/Application Support/Brow/pet.json` 中。
- **它会保存两周的额度读数**，用来判断额度用得有多快：只有百分比和时间，放在 `~/Library/Application Support/Brow/limits-history.jsonl` 中，按组织的 ID 记录，没有名字，也没有邮箱。
- **通知里**只有会话名、账号和数字，不会出现提问或对话的内容。只有一种通知会显示文字：两个会话之间等你点击的消息。
- **如果开启 Let Claude use Brow**（Settings → Claude），Brow 会运行 Claude Code 自己的 `claude plugin install`，为你的账号添加一个插件，取消勾选的账号除外。该插件会随每个会话启动 Brow 的工具：一个进程为会话提供各项工具，在终端里还有两个进程一直休眠，直到有东西要交给会话。每次调用 Brow 的工具时，它还会再短暂启动一次，记下这个会话如何请求权限。它们都随会话一起结束，不建立任何网络连接，也从不读取钥匙串。Brow 自己的工具无需权限确认即可运行；你的 `deny` 和 `ask` 规则仍然有效。没有哪个工具能替你回答问题、运行命令或迁移会话。关闭后，插件会从账号中移除。[详情](docs/mcp.md)（英文）。
- **会话向你提的问题，以及它们之间的消息，都只留在这台 Mac 上**：保存在 `~/Library/Application Support/Brow/harness.db` 中，只有你的用户可以读取，也不会进入时间机器备份。里面有提问、你的回答和你刚开始写的内容，会话汇报的进度，它们之间的消息，谁用过哪样共用的东西、用来做什么，以及迁移之后哪个会话接续了哪个。消息在 7 天后删除，也可以在 Settings → Claude 中点 **Delete now** 立即删除；其他已经结束的内容在 30 天后删除；回答一直没被读取，或工作一直没有完成的，90 天后删除；迁移过的会话的 ID，400 天后删除。尚未回答的问题会一直保留，直到你回答、它被撤回，或者你在 **From closed sessions** 里对它的会话点 **Clear all**。要全部删除，请退出 Brow，然后删除文件名以 `harness.db` 开头的文件。你的回答会交给提问的会话，因此也会进入它的对话。
- **一个会话发给另一个会话的消息，从来不算你的许可。** 它只作为会话写的内容转交。如果一个会话会请求权限、另一个跳过权限确认，它们之间的消息要等你点击才会放行，除非你关掉这项限制。
- **如果你连接了一个存放工作任务树的文件夹**（Settings → Claude → **Work trees**，或 `brow questions connect <文件夹>`），Brow 会读取其 `sources/` 中的文件，并把你的回答写入该文件夹旁边的 `checklist/answers/answers.json`，它自己的页面也写在那里。除此之外，它不会在那里写任何东西。

Workspaces 部分，只在你开启它之后（或 Brow 找到 Grove 的设置时）：

- **只有在 Settings → Accounts 中为某个账号开启 Capture the status line 后，它才会修改该账号的 `settings.json`**（Grove 已经在捕获的账号保持不变）。它会把 `statusLine.command` 指向 Brow 的包装脚本：脚本记录每个会话的模型、上下文用量和额度，然后把同样的输入交给你原来的命令，所以你自己的状态栏照常工作。关闭后会恢复你原来的命令。即使关闭 Workspaces，Claude Code 仍会继续运行这个包装脚本，所以在你关闭捕获之前，这个开关会一直留在 Settings → Accounts 中。
- **共享某个账号的会话（Share sessions），会把它的会话文件移入 `~/.claude`。** 任何会被覆盖的内容都会先备份到 `<账号>/grove-backup/` 下。
- **转录安全网默认关闭，要你自己开启**（从 Grove 过来的，保留原来的设置）。开启后，Brow 会在 `~/.claude/grove/transcripts/` 下为每份转录保留一个硬链接。消失的转录会列在 Settings → Workspaces 中，只有在你点击 **Restore** 后才会恢复。任何转录的保存时间都不会超过 Claude Code 自己的期限，也就是 [`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference#cleanupperioddays)。组织的托管设置、账号设置，以及该账号的会话运行过的每个文件夹的项目设置，哪个最短就按哪个；多个账号共享的工作区，按所有这些账号中最短的算。距期限不到一天的转录，不再提供恢复。Brow 唯一无法看到的，是通过 `--settings` 传给 `claude` 的期限。
- **它会在你的仓库中运行 git。** 列出工作区时它只读取：有哪些 worktree、它们的分支与基准分支相差多少、有多少文件被改动。读取发生在 Brow 启动时、面板打开期间 git 自己的文件发生变化时（macOS 会把每个项目仓库的 `.git` 文件夹的变化告诉 Brow），以及面板保持打开期间每五分钟一次。为了 **Stats** 页面上的数字，它还会读取仓库的历史，并把行数（不含任何文字内容）保存在 `~/Library/Application Support/Grove/stats/` 中。只有创建工作区时它才会写入：在每个仓库里执行 `git worktree add` 并创建分支，以及运行你配置的创建后钩子。它从不自行删除 worktree 或分支。
- **它会操控 cmux、“终端”和 iTerm2**，用来打开你的会话：通过 AppleScript，macOS 会为每个应用各询问你一次是否允许；对 cmux 还会通过它的套接字，如果 cmux 需要密码，就用 `~/.config/cmux/cmux.json` 中的密码。
- **只有在你要求时才使用 `--dangerously-skip-permissions`**：开关叫 **Skip permission prompts**，可以按项目或按单次启动设置。会话迁移后，原来怎样还是怎样。
- **它会查看 Claude Code 在哪些文件夹里运行，以及每个会话的对话停在了哪里。** Brow 启动时、面板打开时、Projects 列表可见期间每隔几秒，以及列表不可见时每隔一分半钟，Brow 会读取 Claude Code 在每个账号的 `sessions/` 文件夹中保存的会话记录，并查看正在运行的 `claude` 进程：它们的命令行、工作文件夹，以及环境中的 `CLAUDE_CONFIG_DIR`（环境中只取这一项）。这样每个会话就有了状态，而 Claude 正在运行、但还不是项目的文件夹会作为建议列出。为了显示预览，它会从会话转录的末尾往回读，直到你最近的提示词和 Claude 最近的回复；文件变长时，只再读末尾新增的部分。Settings → Workspaces → **Show message previews** 可以关闭预览。这些内容都不会发往任何地方。
- **每个新版本的 Claude Code，它都会试一次**，前提是你有多个账号：`claude` 在 Brow 自己的文件夹里复制一小段虚构的对话，看看迁移会话时会不会丢东西。这不需要登录，不用模型，也不联网，文件夹随即删除。
- **它会把上一次的列表保存在磁盘上**，这样 Brow 一启动，项目和会话就已经在那里：`~/Library/Application Support/Brow/workspaces-cache.json`，只有你的用户可以读取。里面有会话的名称和文件夹、预览中显示的几行文字，以及 worktree 和它们的分支；关闭 **Show message previews** 后，里面不会有任何一行对话。它不写明哪些会话正在运行，Brow 也不会仅凭它执行操作：点击 Go、Resume 等按钮时，都会重新查看实际情况。
- **打开会话页面时，它会读取整份转录**，包括其智能体的转录，用来统计这个会话用了多少。页面上显示的最近消息不会保存。保存下来的只有统计结果，放在 `~/Library/Application Support/Brow/usage/` 中：数字和 ID，没有文字，60 天后删除。
- **把会话迁移到另一个账号，会结束原来的会话，并在那边启动它的副本**，仍在同一个终端里。你不发话，什么都不会迁移：只有通过面板里的 **Move to…** 或 **Resume**、通知里的按钮，或者 `brow move` 命令；智能体运行这个命令时，它什么也不做。会话的账号队列也是一样；Brow 从不开启按量付费的 usage credits。它不向其他进程发送信号。它读取会话的命令行，并从其环境中读取启动时用到的 Claude Code 开关（绝不读取密钥或令牌），再往会话原来所在的终端里输入一行命令。你在那里打了字还没发送的内容，它会从终端的文字中读出，输入到新会话里，但不发送。副本由 Claude Code 自己制作，不向模型发出请求；期间，这段对话在另一个账号的文件夹里会有第二个名字。Brow 会补上对话旁边的文件和任务列表，不会替换那里的任何东西；项目记忆中的笔记留在原处，会话继续使用原来的笔记。旧对话留在原来的账号里。它不会写入任何账号的设置：另一个账号尚未信任的文件夹，需要你自己在那边打开一次。它保存的东西都在 `~/Library/Application Support/Brow/sessions/` 中，只有你可以读取：你设置的队列、一周内的迁移记录（ID 和文件夹，没有文字）、会话运行时所用的 `brow` 工具副本，以及会话打开期间重新启动它的方法，连同你已输入的内容。

[卸载](#卸载)一节说明了如何撤销以上所有更改。

这是一个独立工具，与 Anthropic 没有关联，也未获 Anthropic 认可。

## 系统要求

- macOS 26 或更高版本；预编译版本仅支持 Apple 芯片。刘海布局为带刘海的 MacBook 设计；在其他显示器上，Brow 显示为一个胶囊。
- 构建需要带 Swift 6.4 或更高版本的 Xcode（Swift 6.2 无法编译 BrowKit）。
- [Claude Code](https://claude.com/claude-code)；使用 **Let Claude use Brow** 需要 2.1.292 或更高版本。
- 每个账号独立的浏览器配置文件需要 Chrome、Chromium、Brave 或 Edge；如果都没有，链接会在默认浏览器中打开。
- Workspaces 需要 git，以及运行会话的终端：推荐 [cmux](https://cmux.dev)，也可以用“终端”（[两者的区别](docs/workspaces.md#cmux-or-terminalapp)）。转录安全网需要一个登录在默认 `~/.claude` 中的账号。

## 安装

```sh
brew install --cask efim0v/tap/brow     # 应用
brew install efim0v/tap/brow-cli        # 命令行工具 brow（如果需要）
```

也可以从[最新版本](https://github.com/efim0v/brow/releases/latest)下载 **[Brow.zip](https://github.com/efim0v/brow/releases/latest/download/Brow.zip)**，解压后把 `Brow.app` 移到 `/Applications`。发行版里还有命令行工具 `brow-cli.zip`（`grove` 是它的第二个名字）和 `SHA256SUMS.txt`：把下载的文件放在同一个文件夹里，运行 `shasum -a 256 -c --ignore-missing SHA256SUMS.txt` 即可校验。

该构建使用 ad hoc 签名，未经 Apple 公证，所以无论用哪种方式安装，macOS 都会拦下首次启动。打开**系统设置 → 隐私与安全性**，找到关于 Brow 的提示，点击**仍要打开**；也可以自己清除隔离属性：

```sh
xattr -dr com.apple.quarantine /Applications/Brow.app
```

更新时，请先退出 Brow，运行 `brew update && brew upgrade --cask brow`（或用新的 `Brow.app` 替换旧的），然后打开它；命令行工具用 `brew upgrade brow-cli` 更新。更新后，macOS 会再次要求同样的许可。更新期间仍在运行的 Brow 会一直是旧版本，直到你退出它。

在浏览器中下载的 `brow-cli.zip` 中的 `brow` 工具也带有同样的属性：`xattr -d com.apple.quarantine brow`。

如果 macOS 不让 Brow 读取某个账号的钥匙串项目，该账号会显示一把橙色钥匙，Settings → Accounts 中会把它的令牌标为 *Keychain access needed*：点击钥匙，或点击那里的 **Grant Keychain access**，然后选择**始终允许**。由于构建使用 ad hoc 签名，更新到新版本后，钥匙可能会再次出现。

Brow 没有程序坞图标：它待在刘海里，设置和退出都从面板底部的 ⚙ 打开。在 Settings → General 中开启 **Launch at login**，即可在登录时自动启动 Brow。有两项默认是关的：**Workspaces**，用来管理项目和会话（Settings → Workspaces）；**Let Claude use Brow**，用于提问、消息和额度（Settings → Claude）。

## 从 Grove 迁移

从 0.4 起，Grove 成为 Brow 的一部分。请先退出 `Grove.app`：它运行期间，Workspaces 会等待，并提供 **Quit Grove**。

- **你的配置会一起过来。** Brow 会找到 Grove 的项目、账号和设置，并开启 Workspaces。磁盘上的文件都不移动。
- **Grove 的面板现在是刘海面板里的 Projects。** 它的设置在 **Settings → Workspaces** 和 **Settings → Accounts** 中。
- **Brow 会读取每个账号的登录信息和额度**，Grove 从不这样做；它还会让令牌保持有效：见 [Brow 会在你的 Mac 上做什么](#brow-会在你的-mac-上做什么)。
- **命令行工具现在叫 `brow`**，`grove` 是它的第二个名字，所以你的脚本照常运行。如果是用 Homebrew 安装的，请先运行 `brew uninstall grove-cli`，再安装 `brow-cli`。
- **转录安全网不再自行恢复任何东西**，保存时间也不会超过 Claude Code 自己的期限。Grove 过去反复恢复的旧转录，会在 Claude Code 下次清理时删除。想保留它们，请在迁移之前调高每个账号 `settings.json` 中的 `cleanupPeriodDays`。

## 常见问题

### Brow 会消耗我的额度吗？

几乎不会。读取额度是向 Anthropic 的用量接口发请求，而不是调用模型；让空闲账号的令牌保持有效的 `claude doctor` 也不调用模型。

只有当 `claude doctor` 没能续期令牌时，Brow 才会用 Haiku 运行一次很小的 `claude -p` 请求。这会消耗极少的额度，并开启该账号的 5 小时窗口。每个账号最多每 30 分钟一次，三次尝试都没有效果就不再使用。在 Settings → Accounts → **Allow `claude -p` fallback** 中可以关闭。

开启 **Let Claude use Brow** 后，被回答或消息唤醒的会话会运行一轮，和其他轮次一样计入额度。

### Brow 会刷新 Claude Code 正在使用的令牌吗？

只在会话自己不会续期时才刷新。会话在令牌最后五分钟内发出请求时会自行续期，所以正在工作的会话总是先到一步。空闲的会话不会续期：剩下两分钟时，Brow 会自己在该账号中运行 `claude doctor`。Claude Code 每次续期都会加锁，两者不会冲突。[详细说明](docs/brow.md)（英文）。

### Brow 从哪里读取令牌？会有数据离开我的 Mac 吗？

从 Claude Code 为每个账号保存的钥匙串项目中读取：`~/.claude` 对应 `Claude Code-credentials`，其他账号文件夹对应 `Claude Code-credentials-<hash>`。Brow 用 macOS 的 `security` 工具读取，不行时回退到钥匙串 API；对于较旧版本的 Claude Code，则改为读取账号文件夹中的 `.credentials.json`。它只使用访问令牌，续期交给 Claude Code 自己处理。

Brow 自己的网络请求只发往两个 Anthropic 接口，不会发往别处：`api.anthropic.com/api/oauth/usage` 用于获取用量数字；`api.anthropic.com/api/oauth/profile` 每个账号大约每天请求一次，用于估算日历中的续费日期。Brow 没有任何统计分析，也不检查更新。Workspaces 自己不发出任何网络请求；它运行的 `claude` 和 `git` 命令会建立它们平常就会建立的连接，各账号的浏览器配置文件会打开 claude.ai。

### 没有刘海的显示器怎么办？

在那里，Brow 是主显示器顶部中央的一个小胶囊。在 MacBook 上，可以在 Settings → General → **Readouts** 中选择把两个数字放在刘海旁边还是下方；关闭 **Show readouts next to the notch** 后，指针移上去才显示。关闭 **Show Brow in the notch** 后，它什么也不画；额度预警仍会照常发送。

<p align="center">
  <img alt="刘海下方横条里的两个数字" src="docs/screenshots/brow-notch-collapsed-below-060.png" width="640" />
</p>

### 宠物费电吗？

它只在屏幕亮着、你在 Mac 前时才绘制：静止时每秒 30 帧，进食或移动的一两秒内每秒 60 到 120 帧；屏幕锁定或休眠、你离开满十分钟，或者宠物已关闭时，一帧也不画。它遵循“减弱动态效果”（Reduce Motion）设置。

### 如何打开 Projects？

把指针移到刘海上，在面板顶部选择 **Projects**，或者在那里按 ⌘2；Workspaces 开启时它就在那里。从访达或聚焦搜索再次打开 Brow 也会打开它，即使关闭了 **Show Brow in the notch**。Brow 在菜单栏里没有图标。

### 为什么不用 Claude Code 自带的 worktree？

`claude --worktree` 为单个会话在你运行它的仓库中创建一个 worktree，如果产品只有一个仓库，这可能就够了。Workspaces 面向拆分为多个仓库的产品：所有仓库同一分支、放在一个文件夹下，使用你自己的分支名和起点，创建时自动准备文件和钩子。[详细回答](docs/workspaces.md#why-not-claude-codes-built-in-worktrees)（英文）。

## 卸载

1. **如果用过 Workspaces，先把每个账号的状态栏还给它**：包装脚本位于第 4 步会删除的 Grove 文件夹中。在 Settings → Accounts 中，为每个显示该开关的账号关闭 **Capture the status line**；无论 Workspaces 是否开启，这个开关都在那里。如果 Grove 仍在运行，请先退出它。然后确认没有任何 `settings.json` 仍指向包装脚本：

   ```sh
   find ~/.claude ~/.claude-accounts -maxdepth 2 -name settings.json -exec grep -l grove-statusline {} +
   ```

   对列出的每个文件，打开其 `statusLine.command` 指向的脚本：其中的 `GROVE_ORIG` 一行保存着你原来的命令。把这条命令填回去；如果 `GROVE_ORIG` 为空，就删除 `statusLine` 键。
2. 如果开启过 **Let Claude use Brow**，请先在 Settings → Claude 中关闭它，并等到所有账号都不再显示进度指示。Claude Code 会在每个账号的 `settings.json` 中留下两个空条目，并在其 `plugins/cache/brow-app` 中留下插件少量文件的副本，可以删除。如果开启过 **Launch at login**，先在 Settings → General 中关闭它。然后用刘海面板底部 ⚙ 菜单中的 **Quit Brow** 退出 Brow，或者在 Brow 的设置窗口位于最前面时按 ⌘Q。
3. 删除应用：运行 `brew uninstall --cask efim0v/tap/brow` 和 `brew uninstall efim0v/tap/brow-cli`，或者把 `Brow.app` 和 `brow` 工具移到废纸篓。
4. 关闭 Brow 为各账号打开的浏览器窗口，然后删除 Brow 的文件：它的设置、缓存的读数、上次的项目列表、各会话的提问、回答和消息、会话的账号队列、宠物的状态、各账号的浏览器配置文件（包括其中的 Cookie 和已保存的密码）、Workspaces 的文件夹（其配置、包装脚本、代码统计和请求节奏文件），以及 macOS 为 Brow 保存的数据。请先关闭各个会话：仍然打开的会话没有这些文件也会继续运行，但可能会重新创建其中一部分。

   ```sh
   rm -rf ~/Library/Application\ Support/Brow
   rm -rf ~/Library/Application\ Support/Grove
   rm -rf ~/Library/Caches/dev.artemefimov.brow ~/Library/HTTPStorages/dev.artemefimov.brow
   defaults delete dev.artemefimov.brow
   ```

   如果用过 Grove，运行 `defaults delete dev.artemefimov.grove3` 还会删除它的偏好设置。

5. 如果用过 Workspaces，删除它在各账号文件夹中保存的内容：`~/.claude/grove/`（转录安全网和默认账号的状态栏记录；各账号 `projects/` 中的转录本身会保留），以及其他每个账号文件夹中的 `grove/`。删除 `grove-backup/` 文件夹（共享会话时挪到一边的内容）之前，请先检查一遍。已共享账号的 `file-history`、`tasks` 和 `session-env`，以及每个共享工作区的 `projects/<工作区>`，都是指向 `~/.claude` 的符号链接，可以继续正常使用；详见 [`docs/workspaces.md`](docs/workspaces.md#how-accounts-share-sessions)（英文）。
6. 如果你把 Brow 的 `export BROWSER=…` 这一行加进了 `~/.zshrc`，请删除它。

如果你先删除了应用，而 Brow 仍然出现在“系统设置 → 通用 → 登录项与扩展”中，请在那里将它移除。仍留在账号中的插件没有应用就不起任何作用，可以这样删除：

```sh
claude plugin marketplace remove brow-app
for account in ~/.claude-accounts/*/; do CLAUDE_CONFIG_DIR="${account%/}" claude plugin marketplace remove brow-app; done
```

`~/.claude-accounts` 下的账号文件夹属于 Claude Code，没有 Brow 也能照常使用。工作区就是你仓库中普通的 git worktree 和分支，所以会保留：要删除某个工作区，对它的每个 worktree 运行 `git worktree remove`，然后删除其文件夹。

## 构建

```sh
git clone https://github.com/efim0v/brow.git
cd brow

Scripts/test-in-empty-home.sh   # 运行全部测试，主目录指向一个空文件夹
Scripts/build-brow.sh           # -> dist/Brow.app 和 dist/brow
cp -R dist/Brow.app /Applications/
```

应用默认使用 ad hoc 签名。这样每次重新构建后，macOS 都会忘记钥匙串和自动化权限；要保留它们，请在构建前把 `BROW_SIGN_IDENTITY` 设置为你自己的 `Apple Development: Name (TEAMID)` 身份。

## 目录结构

| 路径 | 内容 |
|---|---|
| `Sources/GroveCore` | 账号、凭据、用量和令牌刷新；git、worktree、cmux、Claude Code 会话、账号间的会话迁移、提问与消息、转录安全网、代码统计 |
| `Sources/GroveAppKit` | Workspaces 的各个界面及其状态 |
| `Sources/BrowKit` | 刘海、额度、提问与智能体、宠物、设置 |
| `Sources/BrowApp` | 入口 |
| `Sources/brow-cli` | 命令行工具 `brow` |
| `Resources` | 应用图标、按账号区分的浏览器路由脚本、Info.plist 模板 |
| `Tests` | 约 3000 个测试 |
| `docs` | [刘海详解](docs/brow.md)、[Workspaces](docs/workspaces.md)、[Claude 如何使用 Brow](docs/mcp.md)、[排队与消息](docs/bus.md)、[架构](docs/architecture.md)、[故障排除](docs/troubleshooting.md)（均为英文） |

没有任何第三方依赖。模块名 `GroveCore` 和 `GroveAppKit` 来自 Grove，本仓库包含了它的历史。

## 开发

- `Scripts/test-in-empty-home.sh` 和 `Scripts/test-in-empty-home.sh -c release` 都应保持通过；`Scripts/check-warnings.sh` 不应发现新的警告。
- `swift run BrowApp --snapshot /tmp/brow-snap` 无需启动应用即可把 Workspaces 的各个界面渲染成 PNG；见 [`docs/snapshot-testing.md`](docs/snapshot-testing.md)。
- 本 README 和 `docs` 中的截图用以下命令重新生成：
  `DEMO_SCREENSHOTS_DIR="$PWD/docs/screenshots" Scripts/test-in-empty-home.sh --filter DemoScreenshotTests`。
- 刘海轮廓的调校常量位于 `Sources/BrowKit/Panel/NotchGeometry.swift`，需要对照实际的屏幕边框凭肉眼微调。

## 致谢

- [boring.notch](https://github.com/TheBoredTeam/boring.notch)（GPL-3.0）：刘海轮廓的常量，以及在独立的 SkyLight 空间中绘制、使面板在切换 Spaces 时保持不动的思路。
- [NotchNook](https://lo.cafe/notchnook)：同样让刘海面板在切换 Spaces 时保持不动的做法。
- [cmux](https://cmux.dev)：Workspaces 在其中打开会话的终端。
- [Grove](https://github.com/efim0v/grove)：0.4 之前 Brow 的配套应用，它的 Workspaces 引擎现在是 Brow 的一部分。

## 许可证

[GNU GPL v3](LICENSE)。Brow 与 Grove 的 0.2.0 及更早版本以 MIT 许可证发布。
