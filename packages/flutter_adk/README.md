# flutter_adk

English | [한국어](README.ko.md) | [日本語](README.ja.md) | [中文](README.zh.md)

Flutter facade package and turnkey UI Kit for the ADK Dart core runtime.

[![pub package](https://img.shields.io/pub/v/flutter_adk.svg)](https://pub.dev/packages/flutter_adk)
[![WASM Ready](https://img.shields.io/badge/Flutter%20Web-WASM%20100%25-brightgreen.svg)](https://flutter.dev/to/wasm)

## What This Package Provides
- **Single Import Facade**: Re-exports `package:adk_dart/adk_core.dart` with Web-safe APIs for seamless use across iOS, Android, macOS, Windows, Linux, and **Flutter Web (WASM / dart2wasm)**.
- **Turnkey UI Kit**: Complete suite of AI chat, developer studio, logger, tool inspectors, workflow progress bars, and voice interaction widgets.
- **Pluggable Persistence**: 2-line storage adapters (`AdkStorageSessionService`) for `SharedPreferences`, `FlutterSecureStorage`, SQLite, and Hive.
- **Core Runtime**:
  - `Agent` / `LlmAgent` (Gemini `gemini-4-hydrogen`, local `LiteLlm` Ollama/LM Studio)
  - Workflows: `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `ManagedAgent`
  - Tools: `FunctionTool`, `AgentTool`, `McpToolset` (Streamable HTTP), `SkillToolset`
  - Retrieval: `UrlContextTool`, `VertexAiSearchTool`, `VertexRagRetrievalTool`

```mermaid
flowchart LR
    Core["adk_core (Web-safe)\nAgent, Runner, Workflow, Tools"]
    Ctrl["7 Reactive Controllers\nChat, Workflow, Session, Voice,\nSmartForm, Logger, Manager"]
    Theme["AdkTheme &\nAdkCardStyle"]
    UI["43+ Material 3 Widgets\nAdkChatView, AdkDevStudioView,\nSpecialized Tool & Eval Cards"]

    Core --> Ctrl
    Ctrl --> UI
    Theme --> UI
```

---

## Installation

```bash
flutter pub add flutter_adk
```

Or add to your `pubspec.yaml`:

```yaml
dependencies:
  flutter_adk: ^2026.12.26
```

---

## Quick Start (Turnkey Chat UI)

Drop an interactive AI agent chat screen into your Flutter app with just a few lines of code:

```dart
import 'package:material_ui/material_ui.dart';
import 'package:flutter_adk/flutter_adk.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 1. Define your AI Agent
    final agent = LlmAgent(
      name: 'assistant',
      model: 'gemini-4-hydrogen',
      instruction: 'You are a helpful and friendly Flutter assistant.',
    );

    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('ADK Flutter Chat')),
        // 2. Embed the turnkey chat view or use AdkDevStudioView(agent: agent)
        body: AdkChatView(
          agent: agent,
          inputPlaceholder: 'Ask anything...',
        ),
      ),
    );
  }
}
```

---

## Local LLM Quickstart (Ollama / LM Studio)

Run AI agents completely offline on local models without cloud API keys:

```dart
import 'package:material_ui/material_ui.dart';
import 'package:flutter_adk/flutter_adk.dart';

void main() => runApp(const LocalAiApp());

class LocalAiApp extends StatelessWidget {
  const LocalAiApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Connect to local Ollama (http://localhost:11434/v1) or LM Studio (http://localhost:1234/v1)
    final localModel = LiteLlm(
      model: 'ollama_chat/gemma2:2b',
      baseUrl: 'http://localhost:11434/v1',
    );

    final agent = Agent(
      name: 'local_assistant',
      model: localModel,
      instruction: 'You are a fast, private offline AI assistant.',
    );

    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Offline Local LLM Assistant')),
        body: AdkChatView(agent: agent),
      ),
    );
  }
}
```

---

# 📚 Widget & API Specification

### 1. Turnkey Views & Developer Tools

| Widget | Description | Key Parameters |
|---|---|---|
| **`AdkChatView`** | Full-featured chat UI with autoscroll, input box, suggestions bar, context window meter, and specialized tool cards. | `agent`, `controller`, `suggestions`, `showVoiceButton`, `showContextWindowMeter`, `showTokenUsage`, `useSpecializedToolCards`, `toolCardBuilder`, `tokenUsageBuilder`, `compactionCardBuilder`, `customBubbleBuilder` |
| **`AdkDevStudioView`** | Embedded ADK Web developer studio with Playground, Live Logger, Agent Graph, and Session State tabs. | `agent`, `controller`, `initialTab`, `showLogs` |
| **`AdkAgentLoggerView`** | Real-time I/O & telemetry inspector for prompts, model completions, tool calls, latencies, and token counts. | `logs`, `onClearLogs`, `showHeader`, `title` |
| **`AdkToolInspectorView`** | Visual registry inspector detailing all available tools and their JSON parameter schemas. | `tools`, `title`, `showHeader` |
| **`AdkStructuredDataView`** | Pretty-printer and syntax-styled viewer for JSON objects and `outputSchema` structured outputs. | `data`, `title`, `allowCopy`, `initialExpanded` |

---

### 2. State Controller & Storage Services

#### `AdkChatController`
ChangeNotifier-based controller managing conversation history, streaming responses, tool executions, and storage synchronization.

#### `AdkWorkflowController`
Reactive controller for executing, pausing (HITL approval), resuming, and tracking step progress in multi-agent workflows and pipelines.

```dart
final wfCtrl = AdkWorkflowController(workflowAgent: mySequentialPipeline, initialSteps: steps);
await wfCtrl.execute();
wfCtrl.approveAndResume(stepId: 'step_2', input: {'approved': true});
```

#### `AdkVoiceController`
Reactive controller for managing real-time microphone recording, audio levels (decibels), speech transcripts, and speaking states.

```dart
final voiceCtrl = AdkVoiceController();
await voiceCtrl.startListening();
voiceCtrl.toggleMute();
await voiceCtrl.stopListening();
```

#### `AdkSessionController`
Dedicated multi-session controller for loading, creating, switching, renaming, deleting, and searching chat sessions with Key-Value storage sync.

```dart
final sessionCtrl = AdkSessionController(storage: storage);
await sessionCtrl.loadAllSessions();
await sessionCtrl.createNewSession(title: 'New Chat');
sessionCtrl.switchSession('session_123');
```

#### `AdkSmartFormController`
Reactive controller for conversational form filling, field auto-extraction from tool arguments, required field validation, and submission.

```dart
final formCtrl = AdkSmartFormController(initialFields: fields, onSubmitted: (data) => ...);
formCtrl.populateFromMap({'user_name': 'Alice', 'date': '2026-08-20'});
await formCtrl.submit();
```

#### `AdkAgentLoggerController`
Telemetry and I/O logging controller for buffering agent events, filtering by category/search, and exporting logs to formatted JSON.

```dart
final loggerCtrl = AdkAgentLoggerController(maxLogEntries: 500);
loggerCtrl.setCategory(AdkLogCategory.toolCall);
final String jsonLogs = loggerCtrl.exportJson();
```

#### `AdkAgentManagerController` (Central Agent Fleet Manager)
Central registry controller for registering, toggling (ON/OFF), hot-swapping prompts, and tracking cumulative token and latency telemetry across all agents.

```dart
final managerCtrl = AdkAgentManagerController();
managerCtrl.registerAgent(researchAgent, id: 'researcher', tags: ['research', 'web']);
managerCtrl.toggleAgent('researcher', true);
print('Avg Latency: ${managerCtrl.getAgent("researcher")?.metrics.avgLatencyMs}');
```

#### `AdkStorageSessionService`
Plug-and-play session persistence backed by any key-value store (e.g. `shared_preferences`, `flutter_secure_storage`).

```dart
// 2-line SharedPreferences integration:
final sessionService = AdkStorageSessionService.custom(
  read: (key) => prefs.getString(key),
  write: (key, value) => prefs.setString(key, value),
  delete: (key) => prefs.remove(key),
  getKeys: ({prefix = ''}) => prefs.getKeys().where((k) => k.startsWith(prefix)).toList(),
);
```

#### `AdkTheme`, `AdkChatThemeData` & `AdkCardStyle` (Theming & Widget Customization)
Wrap your app or screen with `AdkTheme` to customize colors, corner radiuses, paddings, font styles, and card styles (`cardStyle`, `terminalCardStyle`, `usageBadgeStyle`, `compactionCardStyle`, `contextMeterStyle`) across all widgets. Every widget also accepts an explicit `style: AdkCardStyle(...)` override, custom `leadingIcon` / `trailingWidget` slots, and builder callbacks (`headerBuilder`, `bodyBuilder`, `toolCardBuilder`, `tokenUsageBuilder`, `compactionCardBuilder`, `contextWindowMeterBuilder`):

```dart
AdkTheme(
  data: const AdkChatThemeData(
    userBubbleColor: Colors.deepPurple,
    modelBubbleColor: Color(0xFFF1F5F9),
    userTextColor: Colors.white,
    modelTextColor: Colors.black87,
    borderRadius: BorderRadius.all(Radius.circular(20.0)),
    inputBackgroundColor: Colors.white,
    sendButtonColor: Colors.deepPurple,
    showTimestamp: true,
    showAvatars: true,
    cardStyle: AdkCardStyle(
      borderRadius: BorderRadius.all(Radius.circular(14.0)),
      accentColor: Colors.deepPurple,
    ),
  ),
  child: AdkChatView(
    agent: myAgent,
    showContextWindowMeter: true,
    maxContextTokens: 128000,
    compactionThresholdTokens: 96000,
    useSpecializedToolCards: true,
    toolCardBuilder: (context, call) => null, // Return custom widget or null to use built-in specialized cards
  ),
)
```

---

### 3. Interactive UI Components & Builder Slots

| Component | Description | Usage Example |
|---|---|---|
| **`showAdkChatBottomSheet`** | Turnkey modal draggable bottom sheet hosting an interactive AI assistant. | `showAdkChatBottomSheet(context: context, agent: myAgent);` |
| **`AdkAgentManagementView`** | Administrative fleet dashboard for toggling agents, inspecting prompts, and monitoring telemetry. | `AdkAgentManagementView(controller: managerCtrl);` |
| **`AdkSplitPaneView`** | Adaptive split-pane layout (Chat on left, Live Logger & Tools on right) for Web/Desktop/Tablet. | `AdkSplitPaneView(agent: myAgent, splitRatio: 0.55);` |
| **`AdkReasoningExpander`** | Collapsible accordion for viewing Gemini 3.7 Thinking and reasoning steps. | `AdkReasoningExpander(thought: msg.thought!, durationMs: 1200);` |
| **`AdkAgentPersonaSelector`** | Responsive Grid/Carousel card selector for multi-agent persona switching. | `AdkAgentPersonaSelector(personas: [...], onPersonaSelected: (p) => ...);` |
| **`AdkInlineAssistantBar`** | Copilot-style inline toolbar for one-click Grammar, Polish, Summary, and Translate. | `AdkInlineAssistantBar(agent: copyAgent, targetController: textCtrl);` |
| **`AdkSmartFormView`** | Conversational form filling view that auto-populates fields through dialogue. | `AdkSmartFormView(agent: formAgent, fields: [...], onSubmit: (data) => ...);` |
| **`AdkConfirmationBanner`** | Human-in-the-Loop (HITL) inline banner and modal dialog for sensitive tool approvals. | `AdkConfirmationBanner.showAsDialog(context, title: 'Approve Tool', description: '...');` |
| **`AdkSessionDrawer`** | Sidebar drawer for switching, creating (`+`), and deleting conversation sessions. | `AdkSessionDrawer(sessions: sessions, activeSessionId: id, onSessionSelected: (s) => ...);` |
| **`AdkFloatingChatButton`** | Floating Action Button (FAB) that opens an AI assistant modal bottom sheet. | `AdkFloatingChatButton(agent: myAgent);` |
| **`AdkInterruptBanner`** | Real-time notification banner indicating an agent tool or workflow pause requiring user review. | `AdkInterruptBanner(toolName: 'transfer_funds', onResume: ...);` |
| **`AdkInterruptCard`** | Interactive card displaying tool arguments JSON, input field, and resume/cancel actions. | `AdkInterruptCard(toolName: 'verify_otp', requiresInput: true, onResume: ...);` |
| **`AdkCascadeLiveBar`** | Real-time multimodal streaming bar with speech waveform visualizer, mic toggle, and barge-in badge. | `AdkCascadeLiveBar(isListening: true, partialTranscript: '...');` |
| **`AdkModelConsultBadge`**| Compact chip indicating advisor model consultation and remaining turn budget. | `AdkModelConsultBadge(advisorModel: 'gemini-4-carbon', turnCount: 2, turnBudget: 3);` |
| **`AdkEscalationCard`** | Expandable card displaying advisor reasoning, response output, and budget progress bars. | `AdkEscalationCard(advisorModel: 'gemini-4-carbon', escalationReason: '...', turnCount: 2);` |
| **`AdkClassifierCard`** | Decision breakdown card showing selected route, confidence score, and candidate probabilities. | `AdkClassifierCard(selectedRoute: 'billing', confidence: 0.94, probabilities: {...});` |
| **`AdkWorkflowGraphView`**| Flowchart and DAG execution graph viewer for ADK `Workflow` and branching pipelines. | `AdkWorkflowGraphView(nodes: nodes, edges: edges, onNodeTap: ...);` |
| **`AdkUsageMonitorCard`** | Session & turn token usage dashboard with stacked category bar, cache hit ratio, latency, and USD cost estimator. | `AdkUsageMonitorCard(usage: ctrl.sessionTokenUsage, turnCount: ctrl.turnCount);` |
| **`AdkContextWindowMeter`** | Context window utilization progress bar (`used / max`) with compaction threshold marker and compact/full modes. | `AdkContextWindowMeter(usedTokens: 42000, maxContextTokens: 128000, compactionThresholdTokens: 96000);` |
| **`AdkSkillToolCard`** | Dedicated card for `SkillToolset` (`list_skills`, `load_skill`, `load_skill_resource`) with `<available_skills>` XML parser. | `AdkSkillToolCard(toolName: 'load_skill', arguments: {...}, result: {...});` |
| **`AdkFileEditCard`** | Dedicated card for `EnvironmentToolset` (`EditFile`, `WriteFile`, `ReadFile`) with LCS line-by-line unified diff viewer. | `AdkFileEditCard(toolName: 'EditFile', arguments: {...}, result: {...});` |
| **`AdkShellCommandCard`** | Dark terminal card for `Execute` / `run_skill_script` with ANSI stripping, `stdout`/`stderr`, and exit code badge. | `AdkShellCommandCard(command: 'dart test', result: {...});` |
| **`AdkWebPageCard`** | Dedicated card for `load_web_page` / `fetch_web_page` with URL, domain badge, and expandable content preview. | `AdkWebPageCard(url: 'https://dart.dev', result: {...});` |
| **`AdkComputerActionCard`** | Dedicated card for `ComputerUseToolset` (`click_at`, `type_text_at`, `scroll_at`, `navigate`) with `(x, y)` coordinates and screenshot. | `AdkComputerActionCard(toolName: 'click_at', arguments: {'x': 320, 'y': 180});` |
| **`AdkCompactionSummaryCard`** | Collapsible timeline card for compacted conversation history (`EventActions.compaction`). | `AdkCompactionSummaryCard(summaryText: '...', startTimestamp: ..., endTimestamp: ...);` |
| **`AdkReflectRetryBanner`** | Status banner for `ReflectAndRetryToolPlugin` self-healing retries (`Attempt N/M`). | `AdkReflectRetryBanner(toolName: 'sql_query', attempt: 2, maxAttempts: 3);` |
| **`AdkMultiRunEvalCard`** | Summary card for multi-run evaluation aggregation (`MultiRunCaseResult` pass rate, avg score, std dev, `pass@k` / `pass^k`, and `[INFO]` informational badges). | `AdkMultiRunEvalCard.fromCoreResults(results: multiRunResults);` |
| **`AdkPromptSuggestionsBar`** | Horizontally scrollable bar with quick-tap prompt chips. | `AdkPromptSuggestionsBar(suggestions: [...], onSelected: (s) => ...);` |
| **`AdkToolCallCard`** | Accordion card displaying tool name, arguments, execution status, and return values. | `AdkToolCallCard(toolName: 'search', arguments: {...}, result: {...});` |
| **`AdkWorkflowProgressIndicator`**| Step-by-step timeline progress bar tracking workflow node statuses. | `AdkWorkflowProgressIndicator(steps: workflowSteps);` |
| **`AdkAgentHierarchyBadge`** | Breadcrumb badge indicating the active sub-agent in a multi-agent tree. | `AdkAgentHierarchyBadge(agentPath: ['Supervisor', 'Researcher']);` |
| **`AdkTokenUsageBadge`** | Compact badge showing prompt and completion token counts. | `AdkTokenUsageBadge(promptTokens: 120, completionTokens: 80);` |
| **`AdkVoiceMicButton` & `AdkAudioWaveVisualizer`** | Voice interaction button and reactive audio waveform animation. | `AdkVoiceMicButton(isListening: true, onPressed: () => ...);` |
| **`AdkMessageBubble`** | Material 3 chat bubble supporting user, model, tool, reasoning, and error roles. | `AdkMessageBubble(message: chatMessage);` |
| **`AdkTypingIndicator`** | Smooth pulsing animated dots displayed during AI generation. | `AdkTypingIndicator();` |
| **`AdkEventStreamBuilder`** | Reactive widget builder for listening directly to `Stream<Event>`. | `AdkEventStreamBuilder(stream: runner.runAsync(...), builder: (ctx, events) => ...);` |

> 📖 **Full Widget Catalog & Recipes**: For exhaustive parameter tables, customization options, and copy-paste recipes, see [WIDGET_CATALOG.md](docs/WIDGET_CATALOG.md).
>
> 📋 **Widget Technical Specification**: For complete API signatures, builder hook definitions, accessibility features, and platform notes across all 43+ widgets, see [WIDGET_SPECIFICATION.md](docs/WIDGET_SPECIFICATION.md) ([한국어 명세서](docs/WIDGET_SPECIFICATION.ko.md)).
>
> 🛠️ **ADK UI Utilities**: Zero-boilerplate helpers (`AdkFormatters`, `AdkEventStreamUtils`, `AdkColorUtils`) are provided out-of-the-box for token, latency, byte, and stream parsing. Detailed in [WIDGET_CATALOG.md](docs/WIDGET_CATALOG.md#6-adk-ui-utilities) and [WIDGET_SPECIFICATION.md](docs/WIDGET_SPECIFICATION.md#10-adk-ui-utilities).

---

### 4. UI Data Models (`package:flutter_adk/flutter_adk.dart`)

- **`AdkChatMessage`**: Immutable chat message (`isUser`, `isModel`, `isTool`, `isSystem`, `isStreaming`, `thought`, `toolName`, `toolDisplayTitle`, `effectiveToolTitle`, `toolArgs`, `toolResult`, `tokenUsage`, `invocationId`, `metadata`).
- **`AdkToolCallInfo`**: Tool execution state model (`callId`, `toolName`, `displayTitle`, `effectiveTitle`, `arguments`, `result`, `status`, `durationMs`).
- **`AdkWorkflowStep`**: Workflow step model (`id`, `label`, `description`, `status`, `durationMs`, `output`).
- **`AdkSessionInfo`**: Session history model (`id`, `title`, `messageCount`, `lastMessagePreview`, `updatedAt`).
- **`AdkPromptSuggestion`**: Suggestion model (`text`, `label`, `icon`, `category`).
- **`AdkTokenUsage`**: Token telemetry model (`promptTokens`, `completionTokens`, `totalTokens`, `thoughtTokens`, `cachedTokens`, `cacheCreationTokens`, `toolUsePromptTokens`, `trafficType`, `cacheHitRatio`, `estimateCostUsd`, `operator +`).
- **`AdkVoiceState`**: Real-time voice state model (`status`, `decibels`, `isMuted`, `isActive`).
- **`AdkFormatters` & `AdkEventStreamUtils`**: Stream and formatting utilities including `decodeDataUrlTextUtf8`, `encodeArtifactFilename`, `extractToolDisplayNames`, `extractVisibleText`, `isAbortedEvent`, and `detectSystemInstructionChangesByAgent`.

---

## Platform Support Matrix

| Feature | Android | iOS | Web (WASM) | Linux | macOS | Windows | Notes |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | --- |
| `flutter_adk` single import | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Re-exports Web-safe `adk_core` |
| Turnkey UI Kit (43+ Widgets) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 100% Flutter Material 3 |
| Agent runtime (`LlmAgent`, workflows) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Pure Dart async stream orchestration |
| `Gemini` (3.7 / 2.0) & `LiteLlm` (Local) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Cross-platform REST & WebSocket |
| MCP Toolset (Streamable HTTP) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Remote MCP server connections |
| Storage Services (`AdkStorageSessionService`)| ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | Works with any key-value store |

---

## License

Apache License 2.0. Developed with ❤️ by Deepmind & ADK Labs.
