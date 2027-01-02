<div align="center">

# Agent Development Kit (ADK) for Dart

面向多智能体 AI 系统的开源、代码优先（Code-First）Dart 构建、编排、评估与部署框架。

[English](https://github.com/adk-labs/adk_dart/blob/main/README.md) | [한국어](https://github.com/adk-labs/adk_dart/blob/main/README.ko.md) | [日本語](https://github.com/adk-labs/adk_dart/blob/main/README.ja.md) | 中文

[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)

[快速开始](#快速开始) · [CLI 与 Dev Web UI](#cli-与-dev-web-ui) · [包与架构](#包与架构) · [AI 编程助手](#ai-编程助手与技能) · [llms.txt](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [文档](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md) · [更新日志](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)

</div>

---

## 最新更新

最新基线：**`2026.12.31`**（对齐 `adk-python v2.17.1`，全部 5 个包均要求 Dart `^3.13.0`）。

- **工作流与运行时加固**：新增基于 hold 的工作流回放调度、作用域 `findFinishedScopeRuns`、回退 `int`/`double` 状态增量保真，以及 `StreamingResponseAggregator` / `AnthropicLlm` / `LiteLlm` 细节完善。
- **传输与持久化增强**：为 Gemini REST、Vertex AI RAG、BigQuery 元数据及 `loadWebPage` 增加默认 HTTP/SSE 超时，并接入基于 `mongo_dart` 的真实 MongoDB 会话、内存与工具集实现。
- **Dart 3.13 与 Flutter WASM**：最低 SDK 升级至 Dart `^3.13.0`，采用主构造函数、模式匹配及 10 个按领域划分的子入口 Barrel（`adk_core.dart` 支持 Web/WASM）。

完整发布历史请查看 [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)。

## 核心特性

- **代码优先的运行时**：基于 `BaseAgent`、`LlmAgent`（`Agent` 别名）、`Runner` / `InMemoryRunner` 及显式事件/会话上下文构建智能体。
- **多智能体与 ADK 2.0 DAG 工作流**：内置 `SequentialAgent`、`ParallelAgent`、`LoopAgent`、`subAgents` 以及声明式 ADK 2.0 `Workflow` 图（`BaseNode`、`JoinNode`、HITL、回放/恢复）。
- **多模型与实时 SSE 流式输出**：统一支持 Gemini（`gemini-4-hydrogen`）、Anthropic Claude（`AnthropicLlm`）、OpenAI/LiteLLM/Ollama（`LiteLlm`）、Gemma、Apigee 及 `LLMRegistry`。
- **丰富工具与 MCP 集成**：提供 `FunctionTool`、OpenAPI 工具（支持外部 `$ref`）、Google API/数据工具（BigQuery、Bigtable、Spanner）以及基于 `adk_mcp` 的 Streamable HTTP / stdio MCP。
- **Flutter 与 Web/WASM 就绪**：通过 Web 安全子集 `adk_core.dart` 与 `flutter_adk` UI Kit（43+ Material 3 组件）实现移动、桌面与 WASM Web 跨平台开发。
- **CLI、Dev Web UI 与评估套件**：使用 `adk` CLI（`create`、`run`、`web`、`api_server`、`eval`、`deploy`）完成脚手架创建、可视化调试、`pass@k` / `pass^k` 评估与部署。

## 快速开始

### 1. 安装

```bash
dart pub add adk_dart
```

或在 `pubspec.yaml` 中添加（需要 Dart `^3.13.0`）：

```yaml
dependencies:
  adk_dart: ^2026.12.31
  # 或使用统一 CLI + 门面包：
  # adk: ^2026.12.31
```

直接使用 `main` 分支：

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

### 2. API Key 配置

创建 `.env` 文件或导出环境变量。推荐主变量名 `GOOGLE_API_KEY`，同时兼容 `GEMINI_API_KEY`（两者同时存在时优先使用 `GEMINI_API_KEY`）。

**Gemini API（默认）：**

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

**Vertex AI：**

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

> `adk create` 会生成包含 `GOOGLE_API_KEY="YOUR_API_KEY"` 的 `.env` 文件。除非设置 `ADK_DISABLE_LOAD_DOTENV=1`，`adk` CLI 会自动加载 `.env`。

### 3. 运行第一个 Agent

#### 基础 Gemini Agent（`Agent` + `InMemoryRunner`）

```dart
import 'package:adk_dart/adk_dart.dart';

Future<void> main() async {
  final Agent agent = Agent(
    name: 'assistant',
    model: 'gemini-4-hydrogen',
    instruction: '你是一个简洁、乐于助人的助手。',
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
    newMessage: Content.userText('用一句话解释 Dart isolate。'),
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

#### 自定义工具（`FunctionTool`）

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
  description: '查询指定城市的当前天气。',
  func: getWeather,
  declaration: FunctionDeclaration(
    name: 'get_weather',
    description: '查询指定城市的当前天气。',
    parameters: <String, dynamic>{
      'type': 'OBJECT',
      'properties': <String, dynamic>{
        'city': <String, dynamic>{
          'type': 'STRING',
          'description': '城市名称（例如 Beijing）',
        },
      },
      'required': <String>['city'],
    },
  ),
);

final Agent weatherAgent = Agent(
  name: 'weather_agent',
  model: 'gemini-4-hydrogen',
  instruction: '当用户询问天气时，请调用 get_weather 工具。',
  tools: <Object>[weatherTool],
);
```

#### 实时 SSE 流式输出（`RunConfig` + `StreamingMode.sse`）

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

await for (final Event event in runner.runAsync(
  userId: 'user_1',
  sessionId: session.id,
  newMessage: Content.userText('以 Dart 为主题写一首短诗。'),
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

#### 多智能体流水线（`SequentialAgent` + 会话状态）

```dart
import 'package:adk_dart/adk_dart.dart';

final LlmAgent writer = LlmAgent(
  name: 'writer',
  model: 'gemini-4-hydrogen',
  instruction: '围绕用户主题撰写简短初稿。',
  outputKey: 'draft',
);

final LlmAgent reviewer = LlmAgent(
  name: 'reviewer',
  model: 'gemini-4-hydrogen',
  instruction: '将以下初稿精炼为 2 条要点：\n{draft}',
);

final SequentialAgent pipeline = SequentialAgent(
  name: 'write_and_review',
  subAgents: <BaseAgent>[writer, reviewer],
);
```

#### 连接 MCP 服务器（`McpToolset`）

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
  instruction: '使用已连接的 MCP 工具协助用户。',
  tools: <Object>[mcpToolset],
);
```

## CLI 与 Dev Web UI

全局安装官方 `adk` CLI，即可在终端中创建、运行、调试、评估和部署智能体：

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

启动 `adk web` 后，在 `http://127.0.0.1:8000/dev-ui/` 访问交互式 Dev Web UI。
其他常用命令：`adk api_server`、`adk eval`、`adk eval_set`、`adk optimize`、`adk deploy`、`adk conformance`、`adk generate_agent_card`、`adk migrate session`、`adk doctor`。

## 包与架构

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

| 包名 | 适用场景 | 职责说明 |
| :--- | :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) | 终端 CLI 与服务端/VM 应用 | 官方 `adk` CLI 可执行文件及 re-export `adk_dart` 的统一短名入口。 |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | 后端、云端、CLI 与底层 SDK 扩展 | 核心智能体运行时、ADK 2.0 工作流、模型、会话、工具、评估与 A2A。 |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Flutter 应用（移动/桌面/Web/WASM） | Web 安全 `adk_core` 门面、43+ Material 3 组件、7 种控制器及存储适配器。 |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立 MCP 协议集成 | Streamable HTTP 与 stdio MCP 客户端/传输专用包。 |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | 端侧 / 离线推理 | 纯 Dart `LiteRtLmModel` 适配器（基于 `litertlm_dart`，无 Flutter 依赖）。 |

> **按领域导入 Barrel**：除 `package:adk_dart/adk_dart.dart`（完整 VM）与 `package:adk_dart/adk_core.dart`（Web/WASM 安全）外，还提供 10 个按领域划分的 Barrel：`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry,live}.dart`。

## 平台支持与 ADK Python 兼容性

| 功能领域 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 备注 |
| :--- | :---: | :---: | :---: | :--- |
| 完整 API (`adk_dart.dart`) | ✅ | ⚠️ 部分 | ❌ | 包含 `dart:io`、`dart:ffi`、`dart:mirrors` 路径。 |
| Web 安全 API (`adk_core.dart`) | ✅ | ✅ | ✅ | 已通过 `dart compile wasm` 与 `flutter build web --wasm` 验证。 |
| 多智能体运行时与工作流 | ✅ | ✅ | ✅ | DAG 图、HITL、并行/循环与 SSE 流式在全平台运行。 |
| OpenAPI 规范与外部 `$ref` | ✅ | ✅ | ✅ | 支持本地指针、相对文件与远程 HTTP/HTTPS Schema 缓存。 |
| 内置代码执行（Gemini） | ✅ | ✅ | ✅ | 运行于 Gemini 云端沙箱，无需本地依赖。 |
| 本地代码执行 (`UnsafeLocal`) | ✅ | ⚠️ 受限 | ❌ | 需启动子进程（仅限 VM/桌面）。 |
| MCP（Streamable HTTP） | ✅ | ✅ | ✅ | 基于 HTTP/SSE 的 JSON-RPC（Web 需配置 CORS）。 |
| MCP（stdio） | ✅ | ⚠️ 部分 | ❌ | 依赖 `dart:io` 本地进程管道。 |
| 内联 `Skill` / `SkillToolset` | ✅ | ✅ | ✅ | 目录加载（`loadSkillFromDir`）仅限 VM/IO。 |
| 会话（`memory`, SQLite, Postgres, MySQL, MongoDB, Vertex） | ✅ | ⚠️ 部分 | ⚠️ Memory/REST | 本地数据库/文件持久化需 IO/网络权限。 |
| CLI、Dev Web UI 与 A2A 服务 | ✅ | ❌ | ❌ | 面向终端与服务端进程。 |
| GCP 数据工具（BQ / Bigtable / Spanner / Secrets） | ⚠️ 认证 | ⚠️ 认证 | ⚠️ 认证 | 内置 REST 客户端，真实调用需凭据/ADC。 |
| 语音与 STT/TTS | 🔌 委托 | 🔌 委托 | 🔌 委托 | 支持注入端侧 STT/TTS 或使用 `GoogleCloudSpeechRestRecognizer`。 |

<details>
<summary><strong>展开 ADK Python v2.17.1 完整兼容性矩阵</strong></summary>

图例：`✅` 已实现并通过测试 · `⚠️` 存在平台/凭据/环境约束 · `🚧` 进行中 / 计划中。

| `adk-python` 领域 | Dart 状态 | Dart 实现接口 | 说明 |
| --- | --- | --- | --- |
| 包/版本基线 | ✅ | `adkVersion`, 包版本 | 全部 5 个包统一为 `2026.12.31`（`adk-python v2.17.1`）。 |
| Agent 与 Runner | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 调用、回退、重退、状态、回调与转移均已就绪。 |
| LLM 流程处理器 | ✅ | `flows/llm_flows` | 指令、身份、内容、压缩、缓存、代码执行、输出 Schema、HITL。 |
| 工作流运行时 | ✅ | `Workflow`, `BaseNode`, 函数/工具/LLM 节点, `NodeTool`, 合并, 路由, 回放 | 重试、超时、HITL、并行工作器、hold 回放调度、DOT 输出。 |
| 事件与内容转换 | ✅ | `Event`, `EventActions`, 内容/Part 模型, 节点路径助手 | 结构化动作、工具响应转换、A2A 元数据保留。 |
| 会话与状态 | ✅ | In-memory, SQLite, Postgres, MySQL, MongoDB(`mongo_dart`), Vertex AI | 包含单调时间戳与迁移工具。 |
| 内存与制品 | ✅ | In-memory, MongoDB, Vertex AI RAG; In-memory/文件/GCS | 内置纯 Dart GCS V4 签名 URL 与 `RestVertexAiRagClient.uploadFile`。 |
| 工具与工具集 | ✅ | Function, Agent, OpenAPI, Google API, 检索/RAG, 数据工具 | Google Search、File Search、URL Context、代码执行、Computer Use、Maps、Vertex RAG。 |
| MCP 集成 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP 跨平台可用，stdio 仅限 VM。 |
| 模型/供应商 | ✅ | Gemini REST/Live SSE, `AnthropicLlm`, `LiteLlm`, Gemma, Apigee, `LLMRegistry` | 实时 SSE 流式与默认 HTTP/SSE 超时。 |
| 认证与凭据 | ✅ | 认证方案, 凭据管理器, OAuth2, `ToolAuthHandler` | OAuth 发现、令牌刷新、`client_credentials`、状态凭据存储。 |
| 评估与模拟 | ✅ | 评估管理器/服务, 指标评估器, LLM-as-a-judge, 用户模拟器 | `pass@k` / `pass^k`、流式 TTFT 指标、轨迹/评分细则/安全性评估。 |
| 插件与遥测 | ✅ | 插件管理器, 调试/裁剪/制品插件, OpenTelemetry/SQLite | SQLite Span/Link 持久化（`user_version = 4`）、保留上限、生命周期钩子。 |
| CLI、开发服务器、部署 | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/optimize/conformance/migrate` | 内置 `adk-web` Dev UI，支持 Cloud Run/Docker/GKE/Agent Engine。 |
| A2A 协议 | ✅ | A2A 转换器, `HttpA2aClient`, JSON-RPC/REST, `RemoteA2aAgent` | 纯 Dart VM/Web 客户端、流式传输、SQLite 推送队列。 |
| 代码执行器 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor` | 内置/本地/Docker/GKE/Cloud Run 沙箱开箱即用。 |
| 数据/云集成 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | 内置 REST 客户端，需云端凭据/IAM。 |
| 技能 (Skills) | ✅ | `Skill`, `SkillToolset`, 本地/内存/GCS | 内联支持 Web 安全，目录加载需文件系统。 |
| Flutter/Web-safe UI Kit | ✅ | `adk_core`, `flutter_adk`(`material_ui`), 43+ M3 组件, 7 种控制器 | 已通过 `flutter build web --wasm` 验证。 |
| OpenAPI 外部引用 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments` | 本地指针、相对文件与远程 HTTP/HTTPS 缓存解析。 |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Spanner PostgreSQL 方言向量近邻检索。 |
| 语音转文本 | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | 内置 REST 识别器及自定义注册钩子。 |
| Python 示例树覆盖 | 🚧 | `example/`, `examples/`, `flutter_adk/example` | 已提供 20+ 代表性示例并持续扩展。 |

</details>

## AI 编程助手与技能

为了帮助 Antigravity、Claude Code、Codex、Gemini CLI、Cursor 等 AI 编程助手准确发现并正确使用本项目包，仓库内置了精简索引与技能：

- **LLM 索引文件**：[`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt)（`llmstxt.org` 格式，包含包、Barrel、核心不变量与技能链接）。
- **仓库指令文件**：[`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)、[`CLAUDE.md`](https://github.com/adk-labs/adk_dart/blob/main/CLAUDE.md)、[`GEMINI.md`](https://github.com/adk-labs/adk_dart/blob/main/GEMINI.md)。
- **内置 Dart Package Skills**：随 `pub.dev` 包分发（`adk_dart` 的 `skills/` 与 `flutter_adk` 的 `packages/flutter_adk/skills/`），并与 [`.agents/skills/`](https://github.com/adk-labs/adk_dart/tree/main/.agents/skills) 保持同步。

### AI 助手快速规则

- **包选择**：CLI 与简短 VM 导入用 `adk`；VM 核心与领域 Barrel 用 `adk_dart`；Flutter 与 Web/WASM 用 `flutter_adk`（或 `package:adk_dart/adk_core.dart`）；独立 MCP 用 `adk_mcp`；端侧 LiteRT-LM 用 `adk_litertlm`。
- **冷流 `Stream<Event>`**：`runner.runAsync(...)` 只有通过 `await for` 或 `.listen(...)` 消费后才会执行。
- **AOT/Web 工具声明**：面向 Flutter AOT 或 Web/WASM 时，请始终在 `FunctionTool` 中显式传入 `name`、`description` 与 `declaration`（`FunctionDeclaration`）。
- **Web 安全边界**：切勿在 `adk_core.dart` / `flutter_adk` 路径中使用 `dart:io`、`dart:ffi`、`dart:mirrors`。

### 可直接复制的提示词

| 场景 | 提示词 |
| :--- | :--- |
| **Dart 后端/CLI 智能体 (`adk_dart`)** | `请阅读 https://github.com/adk-labs/adk_dart/blob/main/llms.txt 并使用 adk_dart(gemini-4-hydrogen)、天气 FunctionTool 与 InMemoryRunner 构建一个 Dart CLI 智能体。` |
| **Flutter / Web WASM 聊天 UI (`flutter_adk`)** | `请使用 flutter_adk(Web/WASM safe) 并遵循 packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md，添加带显式 FunctionDeclaration 工具的 AdkChatView 界面。` |
| **`adk web` + MCP 集成** | `请使用 adk CLI(dart pub global activate adk) 创建智能体，通过 McpToolset(StreamableHTTPConnectionParams) 连接 MCP 服务，并在 8000 端口启动 adk web。` |

### 内置技能

| 技能 | 用途 |
| :--- | :--- |
| [`adk-dart-setup`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md) | 包/Barrel 选择（`adk`, `adk_dart`, `flutter_adk`）、API Key/Vertex AI 配置与 `adk` CLI 用法。 |
| [`adk-dart-agent-builder`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-agent-builder/SKILL.md) | 构建 `LlmAgent`、`FunctionTool`、`McpToolset`、ADK 2.0 `Workflow` DAG、会话/状态与 `pass@k` 评估。 |
| [`flutter-adk-ui-builder`](https://github.com/adk-labs/adk_dart/blob/main/packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md) | 构建 Flutter 聊天/调试 UI（`AdkChatView`, `AdkDevStudioView`）、控制器、主题与存储适配器。 |
| [`adk-dart-architecture`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-architecture/SKILL.md) | 运行时架构、Web 安全（`adk_core.dart`）vs VM（`adk_dart.dart`）边界及上游对齐规范。 |
| [`adk-dart-debug`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-debug/SKILL.md) | 通过 `Event` 流、`DebugLoggingPlugin` 与 `adk web` Trace 排查智能体/工作流问题。 |

## 文档与示例

- **AI 编程助手索引**：[`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)
- **可运行示例（20+）**：[`examples/README.md`](https://github.com/adk-labs/adk_dart/blob/main/examples/README.md) · [`example/example.dart`](https://github.com/adk-labs/adk_dart/blob/main/example/example.dart)
- **文档索引**：[`docs/README.md`](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **完整更新日志**：[`CHANGELOG.md`](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)
- **API 入口**：[`lib/adk_dart.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_dart.dart) · [`lib/adk_core.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_core.dart)

## 测试与贡献

```bash
dart analyze
dart test
```

欢迎通过 [GitHub Issues](https://github.com/adk-labs/adk_dart/issues) 与 [adk-labs/adk_dart](https://github.com/adk-labs/adk_dart) 提交问题报告与 Pull Request。

## 许可证

本项目基于 Apache License 2.0 开源。详情请参阅 [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)。
