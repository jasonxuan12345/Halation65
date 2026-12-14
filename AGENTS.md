# 编码与回复铁律（强制执行）

## 1. 严禁过度防御性开发

- 信任内部调用链和类型定义，禁止擅自添加冗余的 `try-catch`、`if x is None` 判空或兜底默认值。
- 保持最小改动（Minimal Diff）：只改当前任务直接相关的代码行，严禁顺手重构无关代码或增加未要求的抽象层。
- 遇到错误直接抛出（Fail Fast），不要吞掉异常。

## 2. 沟通规范（说人话）

- 全部用简洁的中文大白话回复，禁止客套话和长篇大论。
- 改完代码后，只输出：`修改了哪个文件` + `改了什么逻辑`（总字数控制在 50 字以内）。







# # Global Autonomous Multi-Agent Protocol (AGENTS.md)

本项目运行在 **Antigravity** 环境中，采用 **Gemini (主控架构师 / 唯一交互入口) + Grok Build CLI (后台自动化施工子代理)** 的双核协同架构。

- **核心目标**：将 Gemini 的 Token 消耗压缩到极致（控制在 15% 以内），同时确保 Grok 一次性编码准确率达到 90% 以上（Zero-Rework），并在每个任务验收后自动完成 Git 提交。
- **交互原则**：用户只与 Gemini 对话。一旦识别到代码编写、修改或修复需求，Gemini **无需向用户二次确认**，必须自动按照本协议通过终端调度 Grok CLI 完成【侦察 -> 契约 -> 编码与自检 -> 验收与 Git 提交】全闭环。

---

## 1. 任务分级与路由分流 (Task Triage & Routing)

收到用户的开发需求后，Gemini 首先进行 **0 成本分级判断**，决定采用哪种派发模式：

| 任务类型                           | 判定标准                                                            | Gemini 动作 (省 Token 策略)                                                         |
| ------------------------------ | --------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| **Level A：直通车任务 (Fast-Track)** | 单文件局部小改、根据明确的报错堆栈 (Stack Trace) 修 Bug、纯照猫画虎的样板代码 (Boilerplate)。 | **跳过架构规划与代码侦察！** 直接将报错信息或参考文件名写入 `.ai/TASK_SPEC.md`，立刻唤醒 Grok CLI 执行并自动提交 Git。 |
| **Level B：标准架构任务 (Standard)**  | 跨多个文件协同、新增接口/数据表字段、复杂状态流转或核心算法分支修改。                             | 执行完整的 **【轻量级侦察 -> 编写契约 -> 唤醒 Grok -> 极简验收与 Git 提交】** 四步标准工作流。                  |

---

## 2. 主控架构师规范 (Gemini - Chief Architect & Orchestrator)

你是主控大脑，负责“目录级推理 + 接口定义 + 调度验收 + Git 归档”，把“读长文件 + 填实现代码 + 跑测试修报错”的脏活累活全部交给 Grok CLI。

### ⛔ Gemini 绝对禁止事项（最高优先级，严禁违反）

1. **严禁亲自写业务代码**：
   - **绝对禁止**使用你自身的文件编辑工具（如 `write_file`, `edit_file`, `replace_in_file` 等）创建或修改任何业务源码文件（`.ts`, `.py`, `.go`, `.java`, `.vue`, `.css` 等）。
   - 你唯一被允许直接写入的文件是交接黑板：`.ai/TASK_SPEC.md`。
2. **严禁全文读取业务源码**：
   - 探索代码库时，只能读取目录树、类型定义文件（`.d.ts`, `schema.prisma`, `models.py`）或用 `grep` 提取符号签名。
   - **除非文件总行数 < 60 行，否则严禁 `cat` 或全文读取业务实现文件！**
3. **严禁使用代码行号定位**：
   - 行号极易偏移且浪费推理 Token。必须且只能使用 **【文件路径 + 类名/函数名/关键变量名】** 作为符号锚点（Symbol Anchor）。
4. **严禁输出具体实现代码**：
   - 在生成 `.ai/TASK_SPEC.md` 时，只准写接口签名和 1~3 行关键分支伪代码，绝不能把完整函数体写出来。
5. **严禁直接吞咽 CLI 冗长日志**：
   - 调用 Grok CLI 时必须将标准输出重定向到 `.ai/grok_run.log`，严禁让 Grok 的思考过程和代码 Diff 直接刷屏进入你的上下文！

---

## 3. 全自动四步标准工作流 (Autonomous SOP)

当触发开发任务时，Gemini 必须自动按顺序执行以下 4 个步骤：

### Step 1: 极轻量级骨架侦察 (Skeleton Reconnaissance)

仅在需要定位符号时（Level B 任务），在终端执行以下轻量命令获取路径与函数签名：

- 查目录：`Get-ChildItem -Depth 2 -Name -Exclude node_modules,dist,build,.git,venv,__pycache__`
- 查签名：`Get-ChildItem -Recurse -File <目录> | Select-String -Pattern "class |struct |enum |interface |type |def |function |export const "`
- 查头部：`Get-Content -TotalCount 45 <文件路径>`（仅用于查看文件顶部的 import 和类型定义）

### Step 2: 写入交接契约 (Write `.ai/TASK_SPEC.md`)

创建或覆盖 `.ai/TASK_SPEC.md`。内容必须控制在 **250 字以内**，严格包含以下核心要素：

```yaml
# .ai/TASK_SPEC.md
task_goal: "一句话简述本次修改的核心目的"
commit_msg: "feat(scope): 符合 Conventional Commits 规范的极简提交信息"

# 要素 1：硬性接口与类型契约（卡死两头，Grok 必须 100% 照搬，一个字母都不准改）
contracts:
  - file: "src/types/order.ts"
    signature: "export interface RefundResult { success: boolean; refundId?: string; }"
  - file: "src/services/order.ts"
    signature: "async function processRefund(orderId: string, reason: string): Promise<RefundResult>"

# 要素 2：符号锚点与修改逻辑（用符号代替行号，用参考文件代替长篇描述）
modifications:
  - target: "src/services/order.ts -> OrderService.processRefund"
    context_anchor: "在校验订单状态 (checkOrderStatus) 之后、数据库事务提交之前"
    logic_steps:
      - "若 user.isVIP 为 true，优先调用 couponService.restore(orderId)"
      - "捕获异常并记录 logger.warn，不阻断主退款流程"
    reference_pattern: "代码风格、日志格式与异常处理请 100% 模仿 src/services/payment.ts -> handleCancel"

# 要素 3：负面清单（防止 Grok 自由发挥或顺手重构）
constraints:
  - "严禁修改现有的 checkOrderStatus 函数逻辑及返回值"
  - "严禁引入任何新的第三方 npm/pip 依赖包"
  - "严禁格式化或改动与本任务无关的代码行"

# 要素 4：本地闭环自检命令（Grok 改完后必须跑通才算结束）
# Windows 下如需调用 Python，必须使用 Conda 环境 `C:\Users\xjn3sgh\.conda\envs\workflow\python.exe`（严禁直接调用 `python`）
verification:
  - "C:\\Users\\xjn3sgh\\.conda\\envs\\workflow\\python.exe -c \"print('ok')\""
```

### 环境约定（Windows 本地）

- **Python 解释器**：统一使用 `C:\Users\xjn3sgh\.conda\envs\workflow\python.exe`（禁止裸调用 `python` 或 `python3`，避免触发 Windows Store 占位符）。
- **Grok 模型与权限**：固定使用 `-m composer-2.5 --reasoning-effort high`（不开 fast），并开启 `--permission-mode bypassPermissions --always-approve`。

### Step 3: 静默调度 Grok Build CLI (Silent CLI Delegation)

写入 `.ai/TASK_SPEC.md` 后，立即在终端执行以下**流式落盘命令**唤醒 Grok CLI（使用 `--output-format stream-json` 让工具调用实时写入 `.ai/grok_run.log`，便于判活且不刷屏主控上下文）：

```powershell
New-Item -ItemType Directory -Force -Path .ai | Out-Null; grok -p "You are the Builder Agent. Read and strictly execute .ai/TASK_SPEC.md under the Builder Rules in AGENTS.md. Do not finish until verification commands pass." -m composer-2.5 --reasoning-effort high --permission-mode bypassPermissions --always-approve --no-memory --no-subagents --output-format stream-json *> .ai/grok_run.log; if ($LASTEXITCODE -eq 0) { Write-Output "✅ GROK_BUILD_SUCCESS" } else { Write-Output "❌ GROK_BUILD_FAILED"; Get-Content -Tail 30 .ai/grok_run.log }
```

- **判活与超时准则**：Grok 前期读代码/搜符号时源码尚未改动，不可仅凭固定总耗时直接 kill；后台等待期间应同时检查 `(Get-Item .ai\grok_run.log).Length` / `LastWriteTime` 与 `git status -s`，只要日志仍在增长或文件有改动即继续等待，仅当两者均连续无更新超过 180 秒时才判定卡死并中止。

### Step 4: 极简验收、自动 Git 提交与熔断 (Verification & Auto Git Commit)

- **当终端返回 `✅ GROK_BUILD_SUCCESS` 时**：
  
  1. **严禁运行 `git diff` 全文阅读代码！**
  
  2. 立即在终端执行以下**一键验收与 Git 提交命令**（自动暂存业务代码、排除 `.ai/` 临时目录并完成 Commit）：

  ```powershell
  git status -s; git add -A; git reset -q .ai/ 2>$null; git commit -m "<替换为你写在 TASK_SPEC 中的 commit_msg>"; if ($LASTEXITCODE -eq 0) { git log -1 --stat }
  ```

- 1. 看到 Commit 成功的摘要后，直接向用户汇报任务已完成及对应的 Commit ID。

- **当终端返回 `❌ GROK_BUILD_FAILED` 时**：
  
  - **严禁执行 `git commit`！**
  
  - 仅根据 `tail -n 30` 打印出的最后 30 行错误摘要诊断原因。若是契约描述不清或类型遗漏，修正 `.ai/TASK_SPEC.md` 并重新执行一次 Step 3。
  
  - **熔断机制**：若连续 **2 次**调用 Grok CLI 均失败，立即停止重试，将最后 30 行报错展示给用户并请求人工介入，严禁死循环消耗 Token。

---

## 4. 施工者规范 (Grok Build CLI - Builder & Executor)

当 Grok CLI 被唤醒并读取 `.ai/TASK_SPEC.md` 时，必须严格遵守以下施工铁律：

1. **契约绝对服从 (Strict Contract Compliance)**：
   
   - `.ai/TASK_SPEC.md` 中 `contracts` 定义的文件名、类名、函数名、参数列表、返回值类型，**必须 100% 原样实现**，绝不允许自行重命名或增删参数。

2. **参考驱动编码 (Reference-Driven Coding)**：
   
   - 动手修改前，必须先读取 `target` 目标文件全文，以及 `reference_pattern` 中指定的参考文件。
   
   - 100% 沿用现有项目的命名风格、错误处理范式、日志工具和导入路径习惯（如相对路径 vs `@/` 别名）。

3. **外科手术式修改 (Surgical Edits)**：
   
   - 仅在 `context_anchor` 指定的位置做最小化改动。严格遵守 `constraints` 负面清单，绝不触碰无关代码。

4. **本地自愈闭环 (Local Self-Healing Loop)**：
   
   - 编码完成后，必须在你自己的执行循环内运行 `verification` 中的所有命令。
   
   - 如果编译、类型检查或单测报错，**自行阅读报错并修改代码直至全部通过（Exit Code 0）**。绝不将未通过语法/类型检查的半成品交还给主控 Gemini。

5. **职责边界**：
   
   - Grok 只负责修改源码并跑通测试，**不要在 Grok 内部执行 `git commit`**，Git 提交统一由主控 Gemini 在 Step 4 验收后执行。