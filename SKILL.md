---
name: jimeng-auto-image-public
description: 用真实 Chrome/Edge 浏览器自动执行即梦/Jimeng 生图、批量 manifest、四场景路由、提示词书写、抠图友好提示、透明后处理和抓错图防护。Use when the user says 生成图片, 生成某某图片, 直接生图, 生成UI/界面/按钮/图标, 生成背景/场景/环境, 生成人物/角色/头像/立绘, 抠图, 透明背景, or asks to open Jimeng in the sandbox/VM browser and export game/UI image assets.
metadata:
  version: 1.1.3
---

# Jimeng Auto Image

> **一句话**: 将自然语言生图请求路由为即梦四类资产任务，并用真实浏览器生成、下载、抠图和验收。
> **版本**: v1.1.3
> **用途**: 自动生成直接图片、UI、背景、人物四类游戏/项目位图资产。
> **适用范围**: 需要通过即梦网页、真实浏览器登录态、批量任务、透明抠图或组件导出的生图工作。

## @工作流: 四场景即梦生图

<!-- @类型: 主工作流 -->
<!-- @目的: 把用户的自然语言生图请求稳定路由到 direct-image、ui、background、character 四种场景，并生成可执行 manifest -->
<!-- @场景: 用户说生成图片、生成某某图片、生成 UI、生成背景、生成场景、生成人物、生成角色、生成头像、生成立绘、抠图或透明背景 -->
<!-- @前置条件: 当前机器有 Node/npm；可用 Chrome 或 Edge；即梦账号在指定真实浏览器 profile 内已登录或可人工登录 -->
<!-- @后置验证: manifest 不含默认 UI 参考图；即梦任务可启动；UI/人物默认进入透明后处理；输出不会抓到旧图 -->
<!-- @验证点: 用户一句指令能命中四场景之一，并生成对应提示词、尺寸、cutoutPolicy 与运行命令 -->
<!-- @验证方式: 运行 `node scripts/auto-image-workflow/create-scenario-manifest.mjs --text "<用户指令>" --print` 检查 scenario 和 cutoutPolicy -->
<!-- @ID: wf-jimeng-four-scenario-generation -->

### @步骤1: 先按触发词路由场景

<!-- @类型: 决策步骤 -->
<!-- @优先级: 必须 -->
<!-- @验证点: 已把用户原话归入唯一场景；用户明确要四类都测时使用 `--all` -->
<!-- @验证方式: 查看 manifest 第一项的 `scenario` 字段是否为 `direct-image`、`ui`、`background` 或 `character` -->
<!-- @ID: step-route-scenario -->

| 用户说法 | 场景 | 默认后处理 |
|---|---|---|
| `生成图片`、`生成某某图片`、`直接生图`、`生成概念图/插画` | `direct-image` | 仅在用户要求透明/抠图时后处理 |
| `生成 UI`、`生成界面`、`生成按钮`、`生成图标`、`生成面板`、`生成横幅` | `ui` | 默认抠图与组件验收 |
| `生成背景`、`生成场景`、`生成环境`、`生成地图`、`生成关卡背景` | `background` | 默认不抠图 |
| `生成人物`、`生成角色`、`生成头像`、`生成立绘`、`生成 NPC` | `character` | 默认抠图与透明验收 |

- @动作: 默认用 `scripts/auto-image-workflow/create-scenario-manifest.mjs` 生成 manifest，不要手写旧三场景模板。
- @动作: UI 场景默认不添加任何参考图；除非用户明确给出图片路径，否则 manifest 必须省略 `referenceImages`。
- @动作: 如果用户只说“生成图片”，归为 `direct-image`；如果同一句含有人物/角色/头像/立绘，优先归为 `character`；含 UI/按钮/图标时优先归为 `ui`。
- @动作: `direct-image`、`ui`、`character` 必须默认只生成一个独立主体/一个物品；不要让提示词要求多个道具、UI 套装、组合展示、物品堆叠、多格排版或多个变体。
- @动作: 需要查看完整路由示例时读取 [scenario-routing.md](references/scenario-routing.md)。

### @步骤2: 自动写提示词并生成 manifest

<!-- @类型: 操作步骤 -->
<!-- @优先级: 必须 -->
<!-- @验证点: 已生成 `.auto-image-workflow-data/queues/image-manifest.json`，且 UI/人物带 `cutoutPolicy` -->
<!-- @验证方式: 用 `ConvertFrom-Json` 或 `node --check` 读取 manifest，确认 JSON 合法且无 `referenceImages` 默认字段 -->
<!-- @ID: step-create-manifest -->

```powershell
$skillRoot = (Get-Location).Path
$workflow = Join-Path $skillRoot "scripts\auto-image-workflow"
$env:AUTO_IMAGE_PROJECT_ROOT = (Get-Location).Path
node "$workflow\create-scenario-manifest.mjs" --text "生成蓝发法师人物立绘" --print
```

- @动作: 单场景请求使用 `--scenario auto`，让脚本按触发词自动判断。
- @动作: 要一次生成四类测试 manifest 时使用 `--all`。
- @动作: UI、人物和用户明确要求透明/抠图的任务必须保留 `cutoutPolicy: "solid_background_high_contrast"`。
- @动作: 自动提示词必须明确写入“单主体要求”，否则多个物品会在生图中融合，导致抠图、组件提取和验收失败。
- @动作: 提示词必须默认避开敏感词、可读文字、标签、水印，以及透明后处理会失败的漂浮特效、阴影、光环、棋盘格透明和白/黑背景。

### @步骤3: 用真实浏览器运行即梦

<!-- @类型: 操作步骤 -->
<!-- @优先级: 必须 -->
<!-- @验证点: 使用真实 Chrome/Edge profile 打开即梦，不使用内置浏览器/MCP 浏览器代替登录态 -->
<!-- @验证方式: `--scan-only` 能识别登录用户或可见浏览器停在即梦登录页；正式运行时 progress JSON 持续更新 -->
<!-- @ID: step-run-real-browser -->

```powershell
$skillRoot = (Get-Location).Path
$workflow = Join-Path $skillRoot "scripts\auto-image-workflow"
$env:AUTO_IMAGE_PROJECT_ROOT = (Get-Location).Path
$browser = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
$profile = "C:\jimeng_auto_image_profile"

npm install --prefix $workflow

& "$workflow\run-worker.ps1" `
  -Provider jimeng `
  -Browser $browser `
  -ProfileDir $profile `
  -Manifest ".auto-image-workflow-data\queues\image-manifest.json"
```

- @动作: 首次使用或登录失效时，在沙箱/虚拟机内打开同一个真实浏览器 profile 完成登录。
- @动作: 不要用集成浏览器、MCP 浏览器或网页抓取工具检查即梦登录态或替代生成流程。
- @动作: 长任务必须让原 worker 一直运行到 completed 或 failed；不要用短超时命令中断浏览器。

### @步骤4: 对 UI 和人物执行透明后处理

<!-- @类型: 操作步骤 -->
<!-- @优先级: 必须 -->
<!-- @验证点: UI/人物输出不仅有原图，还生成透明 PNG、组件图和 JSON 报告 -->
<!-- @验证方式: 检查 `*-transparent.png`、`*-report.json` 和 component outputs 存在，并人工查看边缘/主体完整性 -->
<!-- @ID: step-postprocess-cutout -->

```powershell
$skillRoot = (Get-Location).Path
$workflow = Join-Path $skillRoot "scripts\auto-image-workflow"
$env:AUTO_IMAGE_PROJECT_ROOT = (Get-Location).Path
& "$workflow\postprocess-transparent.ps1" `
  -InputImage ".auto-image-workflow-data\output\<batch>\<asset>.jpg" `
  -ComponentSpecFile "$workflow\component-export-specs.sample.json"
```

- @动作: `ui` 和 `character` 默认执行透明后处理；`direct-image` 只有用户要求透明/抠图时执行；`background` 默认不执行。
- @动作: 不要把棋盘格预览、简单 flood fill 或未验收切片当成最终交付。
- @动作: 抠图提示默认避免波纹、运动弧线、速度线、残影、漂浮星星/图标/标点、投射阴影、接触阴影、地板阴影、发光、光环、文本、标签、网格、对话气泡、界面面板、代码片段、白底、黑底、噪点、断轮廓、裁剪身体部位、重叠姿势和跨帧姿势。

### @步骤5: 验证没有抓错图并封装

<!-- @类型: 验证步骤 -->
<!-- @优先级: 必须 -->
<!-- @验证点: 当前任务只下载提交后新增结果或匹配 history 的结果；有 historyRecordId/pre_gen_item_ids 时禁止纯 DOM 稳定兜底；四场景测试 manifest 能被解析；发布包不含 node_modules 和参考图片 -->
<!-- @验证方式: 比较输出 SHA256、查看 progress JSON 的 `historyPolls/matchedDom/newDom/preview/downloadable`，并运行 KZ `validate` / `package` -->
<!-- @ID: step-validate-and-package -->

- @动作: 即梦 provider 已禁止把提交前可见旧图和提交后懒加载旧图当作本次结果；调试时优先看 `.auto-image-workflow-data/logs/*.progress.json`。
- @动作: 如果不同任务输出 SHA256 完全一致，必须先按抓错图问题排查，不要直接交付。
- @动作: 发布前使用 KZ 校验：`python <kz-skill-creator>\scripts\skill_cli.py validate <skill-folder>`。
- @动作: 发布前使用 KZ 打包：`python <kz-skill-creator>\scripts\skill_cli.py package <skill-folder> <dist-dir>`。
- @动作: 打包目录必须排除 `node_modules`、测试输出、浏览器 profile、workspace pool、即梦图片结果和默认 UI 参考图。

## 版本历史

- **v1.1.3** (2026-05-19) - 调整自动提示词为单主体/单物品策略：直接图、UI 和人物默认只生成一个独立主体，禁止多个物品、套装、组合展示、堆叠和多格排版；背景只保留单一完整场景。
- **v1.1.2** (2026-05-19) - 修复直接生图仍可能抓到旧 DOM 懒加载图片的问题：提交前等待页面图片稳定，主动轮询 `get_history_by_ids`，并在有 `historyRecordId/pre_gen_item_ids` 时禁用纯 DOM 稳定兜底。
- **v1.1.1** (2026-05-19) - 在运行命令中显式设置 `AUTO_IMAGE_PROJECT_ROOT`，确保生成、日志和透明后处理产物落在当前项目目录。
- **v1.1.0** (2026-05-19) - 按 KZ 语义化规范重构主文档，新增四场景自动路由 manifest 脚本，强化无 UI 参考图、真实浏览器、抠图和抓错图验证规则。
