# Agent Development Kit (ADK) for Dart

[English](README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | 中文

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)

ADK Dart 是一个开源的代码优先（Code-First）Dart 工程框架，用于构建和运行具备模块化运行时原语、工具编排以及 MCP（Model Context Protocol）集成的自主 AI Agent。

它是专注于实用运行时兼容性、异步管道完整性与优秀开发体验（DX）及直观易用性的 Google ADK 架构的 Dart 原生移植版。

---

## 最新更新

- **2026.12.9 (`adk-python` `v2.16.0` 对齐同步，`36873b39e..84e103b79`)**：
  - **遥测与工作流**：在工作流/节点 OpenTelemetry Span 中记录 `gcp.vertex.agent.invocation_id`；在工作流恢复时清除失败尝试的状态（`state.route = null` 及失败的 `completed`/`sequence` 回放条目）。
  - **评估与模型**：在 `_UnicodeAwareTokenizer` 中为无空格文字（泰语/老挝语/高棉语/缅甸语）添加 Unicode 字符级回退，强化 LLM-as-a-judge 判定解析（`_extractLabelValue`、`parseCritique`），并加固 Gemini Interactions 流式解析对畸形/非对象函数调用参数的防御（`InteractionsStreamState.hasParseError`）。
  - **GroundingPlugin、BQAA 与 MCP**：为 `GroundingPlugin` 新增会话/轮次作用域事实（`FactScope`、`registerFact`、`deleteFact`、`clearFacts`）及 `agentNames` 过滤；更新 BigQuery Agent Analytics 评估 SQL（`content_text_summary`、配对 `transfer_to_agent` `function_response`、大小写不敏感 Schema 匹配、写入重试加固）；将 MCP mTLS 限制为 HTTPS URL（`shouldUseMtlsForConnection`）并保护 `SessionContext.close({Duration? timeout})`。
- **2026.12.3 (Web/WASM、Pure-Dart 运行时与 `flutter_adk` 迁移)**：
  - **Web & WASM 兼容 (`adk_core.dart`)**：将 `adk_core.dart`、评估模型、遥测及平台辅助模块中的 `dart:io` 替换为条件导出 `_io.dart` / `_stub.dart` 与 `package:http`（支持 `dart compile wasm`）。
  - **Pure-Dart 运行时与云客户端**：`adk_litertlm` 迁移至纯 Dart `litertlm_dart`（无 Flutter 依赖）；新增 `HttpA2aClient` & `DefaultA2aClientFactory`（HTTP JSON-RPC 2.0 `message/send` + SSE `message/stream`，VM/Web 拆分）、`GoogleCloudSpeechRestRecognizer`（`AudioTranscriber.withGoogleCloudSpeech`）、`HttpGkeApiClient`（Kubernetes ConfigMap/Job/Pod 日志 REST）、`RestVertexAiRagClient.uploadFile`（`multipart/related`）、纯 Dart GCS V4 签名 URL（`generateGcsV4SignedUrl` / `RsaPrivateKey` + IAM `signBlob` 回退）、Google Maps 区域 Secret Manager REST + `http.Client` 注入、`FunctionTool` VM 条件反射 Schema 推导与混合参数调用，以及 `adk run` / `adk web` Dart `agent.dart` 执行桥接。
  - **`flutter_adk` 与打包发布**：`flutter_adk` 迁移至 `package:material_ui/material_ui.dart`（`^1.12.0`，Dart `^3.13.0`，Flutter `>=3.47.0`），修复 `.pubignore` 根目录锚点，放宽 `mysql_client_plus`（`>=0.1.3 <0.3.0`）约束，并将示例/模板更新为 Gemini 4（`gemini-4-hydrogen`、`gemini-4-carbon`）。
- **2026.12.2 (`adk-python` `30737fa45..36873b39e`)**：
  - **代码执行与制品**：通过 `_uniqueFileName` 去重命名，将代码执行生成的每张图像保存为独立制品。
  - **Eventarc 晋升稳定版**：将 `EventarcToolset` 和 `EventarcToolConfig` 从实验阶段晋升为 `FeatureStage.stable`（`defaultOn: true`）。
  - **远程沙箱工作区隔离**：新增并导出 `resolveSandboxPath`，在 Daytona、E2B、OpenSandbox 与 AgentEngine/VMaaS 环境中于初始化及 I/O 前拦截越界路径。
  - **认证与 OpenAPI 校验**：完善 `InMemoryCredentialService` / `SessionStateCredentialService` 对空 `credentialKey` 的安全处理，新增 `jsonToAuthScheme`/`jsonToAuthCredential` 辅助函数，并在 `RestApiTool` 中拒绝未解析的 `$ref`。
- **ADK Python `2.15.1` 与 `adk-web` 完整对齐**：
  - **运行时与模型**：新增用于官方 Gemini wire-format 序列化的 `LlmRequest.toGenerateContentBody()`、`Event.acceptConvenienceKwargs`、`LlmAgent.rejectMisplacedGenerateContentKwargs` 校验守卫、`AuthHandler.getAuthResponseAsync` 异步清理及 `FileArtifactService` 换行符保留。
  - **工具、MCP 与工作流**：新增 `BaseTool.displayTitle`（通过 `adk:tool_display_names` 元数据暴露）、`FunctionTool` 枚举确认 wire 值保留、MCP 服务端终止时自动重建会话，以及 `ReplayManager` `waitForOutput` 恢复守卫。
  - **评估与 Dev UI**：新增多轮评估指标 `pass@k`（`>= 1` 通过）与 `pass^k`（全部 `k` 通过）、`adk generate_agent_card` CLI 命令，以及 Web UI 中的 UTF-8 `data:` URL 解码。
- **按领域划分的子入口 Barrel 与模块化架构**：除 `adk_dart.dart` 和 `adk_core.dart` 外，新增 9 个按领域划分的子入口（`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry}.dart`），并使用 `part` / `part of` 对大型子系统进行了模块化拆分。
- **ADK 2.0 工作流与 Managed Agent 支持**：原生支持核心 ADK 2.0 架构特性：
  - **v2 工作流**：通过 `Workflow`、`BaseNode`、`JoinNode` 等实现声明式 DAG 节点图调度、依赖管理、条件分支路由与状态合并。
  - **Managed Agents**：通过 `ManagedAgent` 与 `RemoteMcpServer` 配置映射直接 RPC 连接 GCP Vertex AI Managed Agents Interactions API。
- **MCP 协议核心包拆分**：新增 `packages/adk_mcp` 并将 Streamable HTTP MCP 传输层独立为专用模块化包。
- **MCP 规范加固**：增强会话恢复、基于请求 ID 的 SSE 响应匹配、取消通知中断、具备能力感知的 RPC 调用以提升稳定性。

## 核心特性

- **代码优先的 Agent 运行时**：使用 `BaseAgent`、`LlmAgent`（`Agent` 别名）及显式调用/会话上下文对象构建 Agent。
- **事件驱动执行管道**：通过 `Runner` / `InMemoryRunner` 异步执行 Agent 并流式分发 `Event`。
- **分层多 Agent 编排**：使用 `subAgents` 构建多层级 Agent 树与自主 Hand-off 状态转移。
- **丰富的工具生态**：原生提供 `FunctionTool`、OpenAPI 工具、Google API 工具集、企业级数据工具（BigQuery/Bigtable/Spanner）与 MCP 工具集。
- **MCP 协议集成**：基于 `adk_mcp` 的 `McpToolset` 和 `McpSessionManager`，通过 Streamable HTTP 轻松接入远程 MCP 服务器。
- **开发者 CLI + Dev Server UI**：使用 `adk` CLI（`create`、`run`、`web`、`api_server`、`deploy`）进行脚手架搭建、交互式终端运行及 Web 调试 UI。

## ADK Python 兼容性现状

ADK Dart 旨在表现与 `adk-python` 一致的行为，同时遵循 Dart 原生静态类型系统、异步流（`Stream<Event>`）、包结构及平台约束。当前发布基线追踪 `adk-python` `2.16.0`。

状态图例：

- `✅` 已实现并通过兼容性/运行时测试。
- `⚠️` 已实现，但受平台、凭据或环境约束。
- `🚧` 计划中 / 尚未完全实现。

| `adk-python` 领域 | Dart 状态 | Dart 实现 API 与接口层 | 说明 |
| --- | --- | --- | --- |
| 包/版本基线 | ✅ | `adkVersion`, 包版本 | `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, `adk_litertlm` 均对齐至 `2026.12.9`；ADK 基线版本为 `2.16.0`。 |
| Agent 与 Runner | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 核心调用、实时回退、会话回滚/重退（Rewind）、会话状态、回调及 Agent Transfer 均已移植。 |
| LLM 流程处理器 | ✅ | `flows/llm_flows` 下的请求/响应处理器 | 涵盖指令、身份、内容、Token 压缩、上下文缓存、代码执行、输出结构模式、工具确认（HITL）及 Agent 转移。 |
| 工作流运行时 | ✅ | `Workflow`, `BaseNode`, 函数/工具/LLM 节点, `NodeTool`, 合并, 路由, 动态节点, 回放 | 重试、超时、输入请求/HITL、并行工作器、工作流回放与状态恢复 (State Restoration)、图序列化及 DOT 可视化均已实现。 |
| 事件与内容转换 | ✅ | `Event`, `EventActions`, 内容/Part 模型, 节点路径构建器 | 包括结构化事件动作、节点路径、函数/工具响应转换与 A2A 元数据保留。 |
| 会话与状态 | ✅ | In-Memory, SQLite, Database, Vertex AI 会话服务, 迁移工具 | 本地及远程会话 API 均已实现。 |
| 内存与制品 | ✅ | In-Memory 内存, Vertex AI 内存/RAG, In-Memory/文件/GCS 制品 | 内置纯 Dart GCS V4 签名 URL (`generateGcsV4SignedUrl`、本地 RSA-SHA256 + IAM `signBlob`) 及 `RestVertexAiRagClient.uploadFile`；真实云调用需配置凭据。 |
| 工具与工具集 | ✅ | Function 工具, Agent 工具, OpenAPI 工具, Google API 工具, 检索工具, 环境工具, 数据工具 | 内置对 Google Search、URL Context、代码执行、Computer Use、Google Maps、Vertex AI Search 与 Vertex RAG 的支持。 |
| MCP 集成 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP 在 VM/Flutter/Web 均可用。Stdio 需本地进程执行，仅限 VM。 |
| 模型/供应商 | ✅ | Gemini REST/Live SSE, Anthropic Claude (`AnthropicLlm`), LiteLLM/OpenAI (`LiteLlm` - GPT-4o, o3-mini, Ollama, DeepSeek, Groq), Gemma, Apigee, Chat Completions, `LLMRegistry` | 全供应商支持 SSE 实时 Token 流式传输与动态模型路由。 |
| 认证与凭据 | ✅ | 认证方案, 凭据管理器, OAuth2 交换/刷新, 服务账号钩子 | 工具认证、OAuth 发现、Token 交换/刷新及会话状态凭据存储均已支持。 |
| 评估与模拟 | ✅ | 评估管理器/服务, 指标评估器, LLM-as-a-judge, 用户模拟器 | 本地/GCS 评估集管理器、多维度指标与模拟器生成均已实现。 |
| 插件与遥测 | ✅ | 插件管理器, 调试/全局/反思/制品保存插件, OpenTelemetry/SQLite | SQLite Trace 持久化、指标度量、自动追踪及生命周期钩子均已就绪。 |
| CLI, 开发服务器, 部署 | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/conformance/migrate` | 适配 Dart CLI 环境。 |
| A2A 协议 | ✅ | A2A 转换器, 执行器, Agent 卡片, `HttpA2aClient`, JSON-RPC/REST 任务路由, `RemoteA2aAgent` | 内置纯 Dart `HttpA2aClient`（`message/send`、SSE `message/stream`、VM & Web），支持流式传输、任务恢复/取消/重新订阅及 SQLite 持久化推送队列。 |
| 代码执行器 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor`, `VertexAiCodeExecutor` | LLM 流程(`code_execution.dart`) + 本地(Python/Dart/Node/shell)、Docker、GKE(`HttpGkeApiClient`)、Cloud Run 沙箱及 Gemini 内置执行开箱即用；`AgentEngineSandboxCodeExecutor` 与已弃用的 `VertexAiCodeExecutor` 需注入客户端。 |
| 数据/云集成 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Slack, Toolbox | 运行时客户端与门面均已就绪（含区域 Secret Manager REST）。 |
| 技能 (Skills) | ✅ | `Skill`, `SkillToolset`, 本地/内存/GCS 技能源, 技能提示词格式化 | 支持内联与目录加载（文件系统加载不支持 Flutter Web）。 |
| Flutter/Web-Safe API & UI Kit | ✅ | `adk_core`, `flutter_adk` (`material_ui`), 40+ Turnkey M3 组件, 7 种响应式控制器, `AdkTheme`, WASM 支持 | Flutter Web/WASM 编译验证完成 (`flutter build web --wasm`)。已迁移至 `package:material_ui` (`^1.12.0`)，提供 `AdkChatView`, `AdkDevStudioView`, `AdkAgentManagementView`, 7 种控制器与 SSE 实时流式传输。 |
| OpenAPI 外部引用 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments`, 多文件 Schema 解析器 | 支持本地指针、相对文件路径 (`./`, `../`)、远程 HTTP/HTTPS `$ref` 深度缓存与循环引用防护。 |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | 支持基于 JSONB 选项的 Spanner PostgreSQL 方言近似最近邻 (ANN) 向量检索查询。 |
| 语音文本转换运行时 | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | 内置纯 Dart Google Cloud Speech REST 识别器 (`AudioTranscriber.withGoogleCloudSpeech`) 及自定义识别器注册钩子。 |
| Python 示例树覆盖 | 🚧 | 示例代码, `flutter_adk/example`, 文档 | 提供代表性 Dart/Flutter 示例，Python 全量示例树持续扩充中。 |

## 我该选用哪个 Package？

```mermaid
flowchart TD
    adk["adk\nCLI 工具链与统一 VM 入口"]
    flutter_adk["flutter_adk\nFlutter 多平台与 Web/WASM UI Kit"]
    adk_litertlm["adk_litertlm\n端侧 LiteRT-LM / Gemini Nano"]
    adk_dart["adk_dart\n核心运行时与多智能体 SDK"]
    adk_mcp["adk_mcp\nModel Context Protocol 传输层"]

    adk --> adk_dart
    flutter_adk -->|"adk_core (Web-safe)"| adk_dart
    adk_litertlm --> adk_dart
    adk_dart --> adk_mcp
```

| 开发场景 | 推荐 Package | 选用原因 |
| --- | --- | --- |
| 在 Dart VM/CLI 环境下构建 Agent（服务器、命令行工具、测试、完整 API） | [`adk_dart`](https://pub.dev/packages/adk_dart) | 提供 ADK Dart 全部运行时 API 接口层的基石包 |
| 在 Dart VM/CLI 环境下但希望使用更短的 import 路径 | [`adk`](https://pub.dev/packages/adk) | 重新导出 `adk_dart` 的门面包（`package:adk/adk.dart`） |
| 开发 Flutter 跨平台应用（Android/iOS/Web/WASM/Linux/macOS/Windows） | [`flutter_adk`](https://pub.dev/packages/flutter_adk) | 包含 43+ 开箱即用组件、7 种控制器、`AdkTheme`、WASM/SSE 全面支持的 UI Kit |
| MCP(Model Context Protocol) 客户端/服务端集成 | [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立标准 MCP 协议传输与会话包 |
| 端侧 Edge AI 硬件加速 (Gemini Nano / LiteRT) | [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | 端侧轻量 LLM 运行时加速包 |

## 平台支持矩阵

| 功能 / 表面 | Dart VM / CLI | Flutter (Android/iOS/Linux/macOS/Windows) | Flutter Web | 说明 |
| --- | --- | --- | --- | --- |
| `package:adk_dart/adk_dart.dart` 全量 API | Y | Partial | N | 包含 `dart:io`, `dart:ffi`, `dart:mirrors` 等路径，Web 无法直接调用。 |
| `package:adk_dart/adk_core.dart` Web-safe API | Y | Y | Y | `adk_core` 已安全剥离 IO/FFI 依赖。 |
| Agent 运行时 (`Agent`, `Runner`, Workflows) | Y | Y | Y | 内存编排路径实现完全的跨平台。 |
| MCP over Streamable HTTP (`StreamableHTTPConnectionParams`) | Y | Y | Y | 适用于支持 HTTP 通信的环境（Web 可能需服务端配置 CORS）。 |
| MCP over stdio (`StdioConnectionParams`) | Y | Partial | N | 依赖 `dart:io` `Process` 本地进程执行。 |
| 内联技能 (`Skill` + `SkillToolset`) | Y | Y | Y | 内联技能定义符合 Web-safe 规范。 |
| 目录级技能加载 (`loadSkillFromDir`) | Y | Partial | N | 使用文件系统 API（Web 端调用抛出 `UnsupportedError`）。 |
| CLI (`adk create/run/web/api_server/deploy`) | Y | N | N | CLI 仅限 VM/终端环境。 |
| 开发 Web 服务器 + A2A 服务端点 | Y | N | N | 服务器托管路径仅限 VM 进程。 |
| 数据库/文件持久化服务 (SQLite/Postgres/MySQL, 文件制品) | Y | Partial | N | 依赖底层 IO/网络通信原语。 |

## 平台功能支持、限制与环境要求 (Platform Matrix & Limitations)

| 功能领域 | Dart VM (Server/CLI/Desktop) | Flutter Mobile (iOS/Android) | Flutter Web / WASM | 限制说明与环境要求 |
| :--- | :---: | :---: | :---: | :--- |
| **多 Agent 运行时与工作流 2.0** | ✅ 完全支持 | ✅ 完全支持 | ✅ 完全支持 | DAG 图编排、顺序/并行/循环 Agent、HITL 暂停全环境支持。 |
| **Multi-LLM & SSE 实时流式传输** | ✅ 完全支持 | ✅ 完全支持 | ✅ 完全支持 | Gemini, Claude, OpenAI, Ollama, Groq 逐 Token 实时流式响应。 |
| **OpenAPI 规范与外部 `$ref` 解析** | ✅ 完全支持 | ✅ 完全支持 | ✅ 完全支持 | 支持内联、相对路径与远程 HTTP/HTTPS `$ref` Schema 缓存与防循环。 |
| **Gemini 内置代码执行器 (`BuiltIn`)** | ✅ 完全支持 | ✅ 完全支持 | ✅ 完全支持 | 在 Google 云端沙箱中执行，本地无需配置基础设施。 |
| **本地代码执行器 (`UnsafeLocal`)** | ✅ 完全支持 | ⚠️ 权限受限 | ❌ 浏览器限制 | 支持 Dart, Python, Node, Shell 子进程。遵循浏览器/移动端系统安全隔离。 |
| **容器 / K8s / Cloud Run 沙箱** | ⚠️ 需要基础设施 | ⚠️ 需要基础设施 | ⚠️ 需要基础设施 | 依赖主机 Docker 守护进程、Kubernetes 集群或 GCP 认证/IAM 权限。 |
| **MCP 集成 (Streamable HTTP)** | ✅ 完全支持 | ✅ 完全支持 | ✅ 完全支持 | 基于标准 HTTP/SSE 的 JSON-RPC 通信 (Web 端需服务器允许 CORS)。 |
| **MCP 集成 (Stdio 管道)** | ✅ 完全支持 | ❌ 进程限制 | ❌ 沙箱限制 | 基于 `dart:io` `Process` 管道通信 (仅限 Dart VM / Desktop / Server)。 |
| **GCP 企业数据集成 (Spanner/BQ等)** | ⚠️ 需要凭据 | ⚠️ 需要凭据 | ⚠️ 需要凭据 | 客户端 SDK 逻辑完整，实际调用需注入 Service Account JSON 或 ADC。 |
| **语音对话 (STT / TTS)** | 🔌 委托注入 | 🔌 委托注入 | 🔌 委托注入 | 状态机与波形 UI 完备，可通过委托钩子注入平台 STT (`speech_to_text`, Web Speech API)。 |

## 安装指南

### 最新稳定版（推荐）

```bash
dart pub add adk_dart
```

或在 `pubspec.yaml` 中配置：

```yaml
dependencies:
  adk_dart: ^2026.12.9
  # 或使用统一 CLI 门面包：
  # adk: ^2026.12.9
```

若需使用短别名门面包：

```bash
dart pub add adk
```

### 开发版（Git 依赖）

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

```bash
dart pub get
```

## Gemini API 环境变量配置

ADK Dart 推荐使用以下主环境变量名称：

- `GOOGLE_API_KEY`（推荐）

同时支持兼容别名 `GEMINI_API_KEY`。

### 选项 A: Gemini API 模式（默认）

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

### 选项 B: Vertex AI 模式

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

## 快速开始 (Quick Start)

在环境变量或 `.env` 文件中配置 `GOOGLE_API_KEY`（或 `GEMINI_API_KEY`）后，即可运行以下示例。

### 1. 基础 Gemini Agent (`Agent` + `InMemoryRunner`)

```dart
import 'package:adk_dart/adk_dart.dart';

Future<void> main() async {
  final Agent agent = Agent(
    name: 'assistant',
    model: 'gemini-4-hydrogen',
    instruction: 'You are a concise, helpful assistant.',
  );

  final InMemoryRunner runner = InMemoryRunner(agent: agent);
  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'user_1',
    sessionId: 'session_1',
  );

  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: Content.userText('Explain Dart isolates in one sentence.'),
  )) {
    if (event.isFinalResponse()) {
      final String text = event.content?.parts
              .where((Part p) => p.text != null && !p.thought)
              .map((Part p) => p.text!)
              .join() ??
          '';
      print(text);
    }
  }

  await runner.close();
}
```

### 2. 为 Agent 添加自定义工具 (`FunctionTool`)

```dart
import 'package:adk_dart/adk_dart.dart';

Map<String, Object?> getWeather({
  required String city,
  ToolContext? toolContext,
}) {
  toolContext?.state['last_city'] = city;
  return <String, Object?>{'city': city, 'weather': 'Sunny', 'temp_c': 22};
}

final FunctionTool weatherTool = FunctionTool(
  name: 'get_weather',
  description: 'Gets the current weather for a city.',
  func: getWeather,
  declaration: FunctionDeclaration(
    name: 'get_weather',
    description: 'Gets the current weather for a city.',
    parameters: <String, dynamic>{
      'type': 'OBJECT',
      'properties': <String, dynamic>{
        'city': <String, dynamic>{
          'type': 'STRING',
          'description': 'City name, e.g. Seoul.',
        },
      },
      'required': <String>['city'],
    },
  ),
);

final Agent weatherAgent = Agent(
  name: 'weather_agent',
  model: 'gemini-4-hydrogen',
  instruction: 'Use get_weather when the user asks about the weather.',
  tools: <Object>[weatherTool],
);
```

### 3. 实时 SSE 流式输出 (`RunConfig` + `StreamingMode.sse`)

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

// Inside an async function with an existing runner & session:
await for (final Event event in runner.runAsync(
  userId: 'user_1',
  sessionId: session.id,
  newMessage: Content.userText('Write a short haiku about Dart.'),
  runConfig: RunConfig(streamingMode: StreamingMode.sse),
)) {
  if (event.partial == true) {
    final String chunk = event.content?.parts
            .where((Part p) => p.text != null && !p.thought)
            .map((Part p) => p.text!)
            .join() ??
        '';
    stdout.write(chunk);
  }
}
```

### 4. 多 Agent 流水线 (`SequentialAgent` + 会话状态)

```dart
import 'package:adk_dart/adk_dart.dart';

final LlmAgent writer = LlmAgent(
  name: 'writer',
  model: 'gemini-4-hydrogen',
  instruction: 'Draft a short paragraph on the requested topic.',
  outputKey: 'draft',
);

final LlmAgent reviewer = LlmAgent(
  name: 'reviewer',
  model: 'gemini-4-hydrogen',
  instruction: 'Polish the following draft into 2 crisp bullets:\n{draft}',
);

final SequentialAgent pipeline = SequentialAgent(
  name: 'write_and_review',
  subAgents: <BaseAgent>[writer, reviewer],
);
```

### 5. 连接 MCP 服务器 (`McpToolset`)

```dart
import 'package:adk_dart/adk_dart.dart';

final McpToolset mcpToolset = McpToolset(
  connectionParams: StreamableHTTPConnectionParams(
    url: 'http://localhost:3000/mcp',
  ),
);

final Agent mcpAgent = Agent(
  name: 'mcp_agent',
  model: 'gemini-4-hydrogen',
  instruction: 'Use the connected MCP tools to help the user.',
  tools: <Object>[mcpToolset],
);
```

## MCP (Model Context Protocol)

ADK Dart 原生内嵌 MCP 协议支持，并将传输原语发布为独立模块化包：

- `packages/adk_mcp`: Dart 端 MCP 传输/生命周期核心
- `adk_dart` MCP 适配层: ADK 工具/运行时集成 (`McpToolset`, `McpSessionManager`, `LoadMcpResourceTool`, `McpInstructionProvider`)

## AI 编程助手技能 (Antigravity, Claude Code, Codex, Gemini CLI)

本仓库内置根目录上下文文件（[`AGENTS.md`](AGENTS.md)、[`CLAUDE.md`](CLAUDE.md)、[`GEMINI.md`](GEMINI.md)）以及 [`.agents/skills/`](.agents/skills/)（含 `.claude/skills/` 符号链接）下的 5 项模块化技能，帮助 AI 编程助手快速理解并编写准确的 ADK Dart 与 Flutter 代码：

| 技能名称 | 路径 | 主要职责 |
| --- | --- | --- |
| **`adk-dart-setup`** | [`.agents/skills/adk-dart-setup/SKILL.md`](.agents/skills/adk-dart-setup/SKILL.md) | 包（`adk`、`adk_dart`、`flutter_adk`）与子入口选择、API Key / Vertex AI 配置及 `adk` CLI 用法 |
| **`adk-dart-agent-builder`** | [`.agents/skills/adk-dart-agent-builder/SKILL.md`](.agents/skills/adk-dart-agent-builder/SKILL.md) | `LlmAgent`、`FunctionTool`/`BaseTool`/`McpToolset`、ADK 2.0 `Workflow` DAG、多 Agent、会话/状态与 `pass@k`/`pass^k` 评估指南 |
| **`flutter-adk-ui-builder`** | [`.agents/skills/flutter-adk-ui-builder/SKILL.md`](.agents/skills/flutter-adk-ui-builder/SKILL.md) | Flutter 开箱即用视图（`AdkChatView`、`AdkDevStudioView`）、7 种控制器、专用工具/评估卡片与 `AdkTheme` 集成指南 |
| **`adk-dart-architecture`** | [`.agents/skills/adk-dart-architecture/SKILL.md`](.agents/skills/adk-dart-architecture/SKILL.md) | 运行时内部架构、Web-safe（`adk_core.dart`）与 VM（`adk_dart.dart`）边界规范及 `adk-python` / `adk-web` 对齐约定 |
| **`adk-dart-debug`** | [`.agents/skills/adk-dart-debug/SKILL.md`](.agents/skills/adk-dart-debug/SKILL.md) | 基于 `Event` 流检查、`DebugLoggingPlugin` 与 `adk web` 追踪/运行端点的 Agent 与工作流排障指南 |

## 功能亮点代码示例

### 定义单个 Agent

```dart
import 'package:adk_dart/adk_dart.dart';

class EchoModel extends BaseLlm {
  EchoModel() : super(model: 'echo');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final String userText = request.contents.isEmpty
        ? ''
        : request.contents.last.parts
              .where((Part part) => part.text != null)
              .map((Part part) => part.text!)
              .join(' ');

    yield LlmResponse(content: Content.modelText('echo: $userText'));
  }
}

Future<void> main() async {
  final Agent agent = Agent(name: 'echo_agent', model: EchoModel());
  final InMemoryRunner runner = InMemoryRunner(agent: agent);

  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'user_1',
    sessionId: 'session_1',
  );

  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: Content.userText('hello'),
  )) {
    print(event.content?.parts.first.text ?? '');
  }
}
```

### 构建多 Agent 协作系统

```dart
import 'package:adk_dart/adk_dart.dart';

class StubModel extends BaseLlm {
  StubModel() : super(model: 'stub');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('done'));
  }
}

void main() {
  final Agent greeter = Agent(
    name: 'greeter',
    model: StubModel(),
    instruction: 'Handle greetings.',
  );

  final Agent worker = Agent(
    name: 'worker',
    model: StubModel(),
    instruction: 'Handle execution tasks.',
  );

  final Agent coordinator = Agent(
    name: 'coordinator',
    model: StubModel(),
    instruction: 'Route requests to sub-agents.',
    subAgents: <BaseAgent>[greeter, worker],
  );

  print('Coordinator configured: ${coordinator.name}');
}
```

### 开发者 CLI 与 Web UI

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` 命令将在 `http://127.0.0.1:8000` 启动本地开发服务与交互式调试 UI。

## 测试

```bash
dart test
dart analyze
```

## 许可证

本项目基于 Apache 2.0 许可证分发。详情请参阅 [LICENSE](LICENSE) 文件。
