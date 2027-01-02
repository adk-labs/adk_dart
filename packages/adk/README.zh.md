<div align="center">

# Dart 版 Agent Development Kit (ADK) (`adk`)

ADK Dart 生态的官方 CLI 工具链与统一 VM 入口包。

[English](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.md) | [한국어](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ko.md) | [日本語](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ja.md) | 中文

[![pub package](https://img.shields.io/pub/v/adk.svg)](https://pub.dev/packages/adk)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)

[快速开始](#安装与快速开始) · [CLI 命令](#cli-命令) · [生态包](#生态包) · [平台支持](#平台支持) · [更新日志](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)

</div>

---

## 最新更新

最新基线：**`2026.12.31`**（对齐 `adk_dart ^2026.12.31`、`adk_mcp ^2026.12.31`、`adk-python v2.17.1`、`adk-web 33b24b4`，Dart `^3.13.0`）。

- **本地会话与回放对齐**：`createLocalSessionService` 默认使用共享 `SqliteSessionService`，并与 `adk_dart ^2026.12.31` 的 hold 工作流回放保持一致。
- **Dart 3.13 与服务端升级**：最低 SDK 升至 Dart `^3.13.0`，Dev Web Server 路由重构为模式匹配，Conformance 模型迁移至主构造函数。
- **持久化与流式评估**：支持基于 `mongo_dart` 的 `mongodb://` / `mongodb+srv://` 注册、可选 SSE 流式评估（`time_to_first_response_token_v1`）及有界调试 Trace 保留。

完整发布历史请参阅 [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)。

## 核心特性

- **完整 `adk` CLI 工具链**：通过单一可执行文件完成脚手架创建、对话运行、内置 `adk-web` 调试、评估（`pass@k` / `pass^k`）、优化、A2A 卡片生成、会话迁移与部署。
- **统一顶级入口**：通过 `import 'package:adk/adk.dart';` 直接使用完整 VM 优先的 ADK Dart 运行时（`Agent`、`Runner`、`Workflow`、工具、MCP、A2A）。
- **内置 Dev Web UI**：运行 `adk web` 即可在 `http://127.0.0.1:8000/dev-ui/` 打开可视化事件与 Trace 面板。

## 安装与快速开始

### 全局使用 CLI

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

### 作为 Dart 库使用

```bash
dart pub add adk
```

或在 `pubspec.yaml` 中添加（需要 Dart `^3.13.0`）：

```yaml
dependencies:
  adk: ^2026.12.31
```

在 `.env` 中配置 `GOOGLE_API_KEY`（或 `GEMINI_API_KEY`；Vertex AI 需额外设置 `GOOGLE_GENAI_USE_VERTEXAI=1`、`GOOGLE_CLOUD_PROJECT`、`GOOGLE_CLOUD_LOCATION`），然后运行：

```dart
import 'package:adk/adk.dart';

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
    newMessage: Content.userText('Hello from ADK Dart!'),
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

## CLI 命令

| 命令 | 说明 |
| :--- | :--- |
| `adk create` | 创建新智能体项目（`--type CODE\|CONFIG\|BASIC\|WORKFLOW`）。 |
| `adk run [query]` | 运行交互式对话或单次查询（`--jsonl`, `--timeout`, `--resume`, `--replay`）。 |
| `adk web` | 启动本地开发服务器并在 `/dev-ui/` 提供 `adk-web` 界面。 |
| `adk api_server` | 仅提供 REST/SSE/A2A 智能体 API（不启用浏览器 UI）。 |
| `adk eval` / `adk eval_set` | 管理评估集并计算得分（`pass@k`, `pass^k`, 流式 TTFT）。 |
| `adk optimize` | 优化智能体提示词与配置。 |
| `adk deploy` | 部署至 `cloud_run`、`docker`、`agent_engine` 或 `gke`。 |
| `adk generate_agent_card` | 生成 A2A 智能体卡片 JSON。 |
| `adk conformance` | 运行 ADK 一致性测试套件。 |
| `adk migrate session` | 迁移持久化会话数据库格式。 |
| `adk telemetry` / `adk doctor` / `adk test` | 查看遥测数据、检查本地环境并运行智能体测试。 |

## 生态包

```mermaid
flowchart LR
    Bin["adk CLI 可执行文件\n(bin/adk.dart)"]
    WebUI["adk-web 静态资源\n(lib/src/cli/browser/)"]
    AdkPkg["adk\n(CLI 与统一门面)"]
    Core["adk_dart\n(核心运行时 SDK)"]
    Mcp["adk_mcp\n(MCP 传输层)"]

    Bin --> AdkPkg
    WebUI --> AdkPkg
    AdkPkg --> Core
    Core --> Mcp
```

| 包名 | 适用场景 |
| :--- | :--- |
| [`adk`](https://pub.dev/packages/adk)（本包） | 运行终端 CLI 命令或以简短导入路径开发 Dart VM/服务端应用。 |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | 直接依赖核心 SDK 原语或 Web 安全的 `adk_core.dart`。 |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | 开发内置 Material 3 UI 组件的 Flutter 移动/桌面/Web(WASM) 应用。 |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立使用 Streamable HTTP 或 stdio MCP 传输层。 |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | 无 Flutter 依赖的端侧 LiteRT-LM / Gemini Nano 推理。 |

## 平台支持

| 项目 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 说明 |
| :--- | :---: | :---: | :---: | :--- |
| `import 'package:adk/adk.dart';` | ✅ | ⚠️ 部分 | ❌ | Re-export 完整 VM 优先的 `package:adk_dart/adk_dart.dart`。 |
| `adk` CLI 可执行文件 | ✅ | ❌ | ❌ | 仅限终端/VM。 |
| Web 安全入口 (`adk_core`) | ❌ | ❌ | ❌ | 请使用 [`flutter_adk`](https://pub.dev/packages/flutter_adk) 或 `package:adk_dart/adk_core.dart`。 |

<details>
<summary><strong>展开门面功能矩阵</strong></summary>

| 领域 | 功能 | 状态 | 说明 |
| :--- | :--- | :---: | :--- |
| 包定位 | 简短导入路径 (`package:adk/adk.dart`) | ✅ | 本包核心用途。 |
| API 表面 | Re-export `adk_dart` 运行时与工具 API | ✅ | 直接暴露上游 API。 |
| CLI | 转发 `adk` 可执行入口 (`bin/adk.dart`) | ✅ | 直接转发至上游 CLI 工具链。 |
| 运行时一致性 | 与 `adk_dart ^2026.12.31` 行为一致 | ✅ | 无独立分叉实现。 |
| Web 安全子集 | 独立导出 `adk_core` | ❌ | 由 `adk_dart` 与 `flutter_adk` 提供。 |

</details>

## AI 编程助手指南

- **索引与指令**：[`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md) · [`skills/adk-dart-setup/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md)
- **包选择规则**：CLI 命令与 Dart VM/服务端应用使用 `adk`（`package:adk/adk.dart`）；Flutter 与 Web/WASM 应用使用 [`flutter_adk`](https://pub.dev/packages/flutter_adk) 或 `package:adk_dart/adk_core.dart`。
- **入门提示词**：`请阅读 https://github.com/adk-labs/adk_dart/blob/main/llms.txt 并安装 adk CLI(dart pub global activate adk)，运行 adk create my_agent 创建项目并启动 adk web --port 8000 .`

## 相关链接

- **核心包**：[pub.dev/packages/adk_dart](https://pub.dev/packages/adk_dart)
- **完整配置与文档**：[adk_dart README](https://github.com/adk-labs/adk_dart/blob/main/README.zh.md) · [docs/README.md](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **更新日志**：[packages/adk/CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)
- **Issues 与源码**：[github.com/adk-labs/adk_dart](https://github.com/adk-labs/adk_dart)

## 许可证

本项目基于 Apache License 2.0 开源。详情请参阅 [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)。
