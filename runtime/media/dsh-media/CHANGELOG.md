# Changelog

## 0.4.0 — 2026-12-21

- 费用审批改走 CUA 同款的 `userQuestions` 交互式审批通道（`intent.kind = 'approval'`），在 `danger-full-access` / `approval.policy = 'never'` 会话下仍明确询问用户并正常放行；当宿主不提供 `userQuestions` 回答器时自动回退到 `ctx.approval.request`。
- `danger-full-access` 模式下允许读取工作区外的规范化非符号链接参考图文件（仍保持 inode 锚定、格式检查与发送前显式路径确认）。
- 修复 Windows 平台因目录 `fsync`（`EPERM`/`EISDIR`）与视频重命名前未关闭读句柄导致的生图/生视频不可用问题。
- 修复 `outputDate` 使用 UTC 日期导致北京时间凌晨与账本 `Asia/Shanghai` 日期不一致的问题。
- 新增千问 Token Plan 图像/视频渠道（`qwen-image-3.0-pro`、`wan2.7-image-pro`、`wan3.0-video`、`happyhorse-1.1-t2v`/`i2v`/`r2v`、`happywan`），并支持模型级主机隔离与 `wan2.7-image-pro` 编辑尺寸约束。
- 拓展原生图像生成渠道：智谱 BigModel（`glm-image`、`cogview-4-250304`、`cogview-3-flash`）、MiniMax H3-Image（`MiniMax-H3-Image`、`MiniMax-H3-Image-Highspeed`）、xAI Grok Imagine（`grok-imagine-image-2.0`、`grok-imagine-image`），并在火山方舟新增 `doubao-seedream-5-5-261028`、在 Gemini 新增 `gemini-3-pro-image-preview`。
- `openai-compatible` 协议支持配置自定义模型 ID。
- 放宽 DSH `peerDependencies` 区间至 `0.2.1-rc.4 || >=0.2.2-rc.1 <0.3.0-0 || >=0.3.0-alpha.1 <0.4.0-0`。

## 0.3.3 — 2026-12-13

- 修正持久化失败被归类为预算错误的情况，并统一启动和恢复时的存储错误提示。

## 0.3.2 — 2026-12-12

- Accept DSH `0.3.0-alpha.1` and later `0.3.x` hosts while preserving the two existing old-host baselines. Include the matching Cordis and Schemastery versions.
- Prepare headless tests from the pinned 0.3 runtime lock and select its public native tool registry. Keep the old host preparation and lifecycle paths.
- Keep the existing media runtime source and protocol. Package publication and market updates follow the verified release process.

## 0.3.0 — unreleased (updated 2026-11-07)

- Support the exact DSH `0.2.1-rc.4` and `0.2.2-rc.1` versions, with the matching Cordis/Schemastery versions. Preserve upstream job ownership and storage cleanup fixes.
- Verify both versions using their existing pinned runtime locks, the real host compatibility evaluator, and headless image/video sessions. Wait for actual video settlement rather than a fixed post-download delay. Preserve the explicit native executor selection for rc.1; only rc.4 uses the legacy tools mode.

- Publish eight provider presets in `data/models.json` (`presets[]`), carried to the App through the existing services catalog metadata: Ark, Alibaba Model Studio, SiliconFlow, OpenAI and Gemini image/video templates with their profile, API root, response format, model list and shared `keyGroup`.
- Add per-kind defaults `imageServiceId`, `imageModelId`, `videoServiceId` and `videoModelId`. `generate_video` uses the video pair, other tools use the image pair; an unresolvable kind default falls back to the legacy `serviceId`/`modelId` and then to the first supported candidate. Legacy-only configurations behave exactly as before.
- Accept any configured env-style credential name in `keyRef` (for example `DSH_MEDIA_ARK_API_KEY`). The four fixed slots remain compatible but are no longer needed by the new settings flow, and one credential can serve the image and video service of the same provider.
- Rewrite the settings descriptions and README around “add service → enter API key → enable”, and document the preset-driven defaults.
- Runtime request handling, settings namespace `dsh-media`, media metadata v1 and App compatibility are unchanged. No publication, paid-provider call or device validation in this release preparation.

## 0.2.1 — 2026-10-31

- Publish the verified media plugin as `@ccch1mneyyy/dsh-media`. Version 0.2.0 is reserved by npm staging; this patch version enables the normal automatic publishing path.
- Keep the runtime implementation, settings namespace `dsh-media`, media metadata v1, and App compatibility unchanged.

## 0.2.0 — 2026-10-31

- Prepare public package `@ccch1mneyyy/dsh-media`; keep settings namespace `dsh-media` and frozen media metadata v1. Add DSH Go compatibility manifest for app 1.0.2.
- Add verified native Ark, Alibaba and SiliconFlow image/video adapters; preserve OpenAI and Gemini-compatible image generation. Enable one-reference edits where supported.
- Run video producers through DSH rc.4 jobs with completion delivery, bounded MP4 downloads, actual file metadata and provider-confirmed cancellation where available.
- Persist paid task identity and explicit session-bound `resume_media` recovery without another create request, including settlement-before-output crash recovery.
- Connect the existing durable budget ledger and explicit per-request approval for unknown prices. Local reservations are not a provider billing cap.
- Pin approved workspace references; reject FIFOs, symlinks and replaced files. Preflight media metadata before paid submission and distinguish unknown submission / remote continuation from confirmed cancellation.
- Add provider HTTP mocks and real rc.4 headless image/video acceptance harness. No publication, paid-provider or device validation in this release preparation.

## 0.1.0-m0.2

- Initial image-only candidate, fixed credential slots, catalog metadata and ordinary-message generation header.
