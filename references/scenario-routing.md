# Scenario Routing

Use this reference when converting a user's natural-language request into a Jimeng manifest.

## Trigger Map

| User wording | Scenario | Default cutout |
|---|---|---|
| `生成图片`, `生成某某图片`, `生成一张插画`, `生成概念图` | `direct-image` | only when the user asks for transparent/cutout |
| `生成 UI`, `生成按钮`, `生成界面`, `生成图标`, `生成面板`, `生成横幅` | `ui` | yes |
| `生成背景`, `生成场景`, `生成环境`, `生成地图`, `生成关卡背景` | `background` | no |
| `生成人物`, `生成角色`, `生成头像`, `生成立绘`, `生成 NPC` | `character` | yes |

## No UI Reference Images

Do not add UI reference image paths by default. The UI scenario must be prompt-only unless the user explicitly supplies image paths. A clean manifest entry should omit `referenceImages`.

## Prompt Defaults

- Add `不要文字、不要标签、不要水印、不要敏感词或违规内容` to all scenarios.
- For `direct-image`, `ui`, and `character`, require exactly one standalone subject/object. Explicitly forbid multiple objects, prop sets, UI kits, combined displays, object piles, collage layouts, multiple variants, and multi-slot grids.
- For `background`, keep one complete scene only. Explicitly forbid stitched multiple scenes, foreground object piles, and prop collections.
- Add `cutoutPolicy: "solid_background_high_contrast"` for `ui` and `character`.
- Add cutout policy for `direct-image` only when the user asks for `透明`, `抠图`, `去背`, or component extraction.
- Do not add cutout policy for `background` unless the user explicitly asks for it.

## Required Test Examples

These user inputs must route deterministically:

- `生成图片：蒸汽朋克城市飞艇概念图` -> `direct-image` and prompt as one standalone airship object, not a city scene or fleet
- `生成赛博朋克按钮 UI` -> `ui` and prompt as one button only, not a UI kit
- `生成雪山营地背景` -> `background`
- `生成蓝发法师人物立绘` -> `character` and prompt as one character only
