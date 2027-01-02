<div align="center">

# Agent Development Kit (ADK) for Dart

멀티 에이전트 AI 시스템을 코드 중심으로 구축, 오케스트레이션, 평가, 배포하기 위한 오픈소스 Dart 프레임워크입니다.

[English](https://github.com/adk-labs/adk_dart/blob/main/README.md) | 한국어 | [日本語](https://github.com/adk-labs/adk_dart/blob/main/README.ja.md) | [中文](https://github.com/adk-labs/adk_dart/blob/main/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)

[빠른 시작](#빠른-시작) · [CLI 및 Dev Web UI](#cli-및-dev-web-ui) · [패키지 및 아키텍처](#패키지-및-아키텍처) · [AI 에이전트](#ai-코딩-에이전트-및-스킬) · [llms.txt](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [문서](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md) · [변경 이력](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)

</div>

---

## 최신 업데이트

최신 기준선: **`2026.12.31`** (`adk-python v2.17.1` 패리티, 전체 5개 패키지 Dart `^3.13.0`).

- **워크플로우 및 런타임 안정화**: hold 기반 워크플로우 리플레이 스케줄링, 스코프 기반 `findFinishedScopeRuns`, rewind `int`/`double` 상태 델타 보존, `StreamingResponseAggregator` / `AnthropicLlm` / `LiteLlm` 정밀도 개선.
- **전송 계층 및 영속화 강화**: Gemini REST, Vertex AI RAG, BigQuery 메타데이터, `loadWebPage` 기본 HTTP/SSE 타임아웃 추가 및 실제 `mongo_dart` 기반 MongoDB 세션, 메모리, 툴셋 연동 완료.
- **Dart 3.13 및 Flutter WASM**: 최소 SDK를 Dart `^3.13.0`으로 상향하고 Primary Constructor, 패턴 매칭 및 10개 도메인별 서브 엔트리포인트 배럴(`adk_core.dart` Web/WASM 지원)을 제공합니다.

전체 릴리즈 이력은 [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)에서 확인할 수 있습니다.

## 핵심 기능

- **코드 중심 에이전트 런타임**: `BaseAgent`, `LlmAgent`(`Agent` 별칭), `Runner` / `InMemoryRunner` 및 명시적 이벤트/세션 컨텍스트 기반 설계.
- **멀티 에이전트 및 ADK 2.0 DAG 워크플로우**: `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `subAgents`와 선언적 ADK 2.0 `Workflow` 그래프(`BaseNode`, `JoinNode`, HITL, 리플레이/재개) 지원.
- **멀티 모델 및 실시간 SSE 스트리밍**: Gemini(`gemini-4-hydrogen`), Anthropic Claude(`AnthropicLlm`), OpenAI/LiteLLM/Ollama(`LiteLlm`), Gemma, Apigee, `LLMRegistry` 통합 지원.
- **풍부한 도구 및 MCP 연동**: `FunctionTool`, OpenAPI 도구(외부 `$ref` 지원), Google API/데이터 도구(BigQuery, Bigtable, Spanner), `adk_mcp` 기반 Streamable HTTP / stdio MCP 기본 제공.
- **Flutter 및 Web/WASM 대응**: Web-safe `adk_core.dart` 배럴과 `flutter_adk` UI Kit(43개 이상 Material 3 위젯)으로 모바일, 데스크톱, WASM 웹까지 단일 코드베이스로 구현.
- **CLI, Dev Web UI 및 평가 스위트**: `adk` CLI(`create`, `run`, `web`, `api_server`, `eval`, `deploy`)로 스캐폴딩부터 시각적 디버깅, `pass@k` / `pass^k` 평가, 배포까지 지원.

## 빠른 시작

### 1. 설치

```bash
dart pub add adk_dart
```

또는 `pubspec.yaml`에 직접 추가하세요 (Dart `^3.13.0` 이상 필요).

```yaml
dependencies:
  adk_dart: ^2026.12.31
  # CLI + 통합 엔트리포인트를 함께 쓰려면:
  # adk: ^2026.12.31
```

`main` 브랜치를 직접 사용하려면:

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

### 2. API 키 설정

프로젝트 루트에 `.env` 파일을 생성하거나 셸 환경 변수를 설정하세요. 기본 권장 키 이름은 `GOOGLE_API_KEY`이며, `GEMINI_API_KEY`도 호환 별칭으로 지원됩니다(둘 다 설정된 경우 `GEMINI_API_KEY` 우선).

**Gemini API 모드 (기본값):**

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

**Vertex AI 모드:**

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

> `adk create` 실행 시 `GOOGLE_API_KEY="YOUR_API_KEY"`가 포함된 `.env` 파일이 자동 생성되며, `ADK_DISABLE_LOAD_DOTENV=1`을 설정하지 않는 한 `adk` CLI가 `.env`를 자동으로 로드합니다.

### 3. 첫 번째 에이전트 실행

#### 기본 Gemini 에이전트 (`Agent` + `InMemoryRunner`)

```dart
import 'package:adk_dart/adk_dart.dart';

Future<void> main() async {
  final Agent agent = Agent(
    name: 'assistant',
    model: 'gemini-4-hydrogen',
    instruction: '간결하고 도움이 되는 어시스턴트입니다.',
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
    newMessage: Content.userText('Dart isolate를 한 문장으로 설명해줘.'),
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

#### 커스텀 도구 (`FunctionTool`)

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
  description: '특정 도시의 현재 날씨를 조회합니다.',
  func: getWeather,
  declaration: FunctionDeclaration(
    name: 'get_weather',
    description: '특정 도시의 현재 날씨를 조회합니다.',
    parameters: <String, dynamic>{
      'type': 'OBJECT',
      'properties': <String, dynamic>{
        'city': <String, dynamic>{
          'type': 'STRING',
          'description': '도시 이름 (예: Seoul)',
        },
      },
      'required': <String>['city'],
    },
  ),
);

final Agent weatherAgent = Agent(
  name: 'weather_agent',
  model: 'gemini-4-hydrogen',
  instruction: '날씨를 물어보면 get_weather 도구를 사용하세요.',
  tools: <Object>[weatherTool],
);
```

#### 실시간 SSE 스트리밍 (`RunConfig` + `StreamingMode.sse`)

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

await for (final Event event in runner.runAsync(
  userId: 'user_1',
  sessionId: session.id,
  newMessage: Content.userText('Dart를 주제로 짧은 시를 써줘.'),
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

#### 멀티 에이전트 파이프라인 (`SequentialAgent` + 세션 상태)

```dart
import 'package:adk_dart/adk_dart.dart';

final LlmAgent writer = LlmAgent(
  name: 'writer',
  model: 'gemini-4-hydrogen',
  instruction: '요청한 주제로 짧은 초안을 작성하세요.',
  outputKey: 'draft',
);

final LlmAgent reviewer = LlmAgent(
  name: 'reviewer',
  model: 'gemini-4-hydrogen',
  instruction: '다음 초안을 핵심 2줄로 다듬어 주세요:\n{draft}',
);

final SequentialAgent pipeline = SequentialAgent(
  name: 'write_and_review',
  subAgents: <BaseAgent>[writer, reviewer],
);
```

#### MCP 서버 연동 (`McpToolset`)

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
  instruction: '연결된 MCP 도구를 사용해 사용자 요청을 처리하세요.',
  tools: <Object>[mcpToolset],
);
```

## CLI 및 Dev Web UI

공식 `adk` CLI를 전역 설치하면 스캐폴딩, 실행, 디버깅, 평가, 배포를 터미널에서 바로 수행할 수 있습니다.

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` 실행 후 `http://127.0.0.1:8000/dev-ui/`에서 인터랙티브 Dev Web UI를 열 수 있습니다.
주요 추가 명령어: `adk api_server`, `adk eval`, `adk eval_set`, `adk optimize`, `adk deploy`, `adk conformance`, `adk generate_agent_card`, `adk migrate session`, `adk doctor`.

## 패키지 및 아키텍처

```mermaid
flowchart TD
    adk["adk\nCLI 툴체인 및 통합 VM 엔트리포인트"]
    flutter_adk["flutter_adk\nFlutter 멀티플랫폼 및 Web/WASM UI Kit"]
    adk_litertlm["adk_litertlm\n온디바이스 LiteRT-LM / Gemini Nano"]
    adk_dart["adk_dart\n코어 런타임 및 멀티 에이전트 SDK"]
    adk_mcp["adk_mcp\nModel Context Protocol 전송 계층"]

    adk --> adk_dart
    flutter_adk -->|"adk_core (Web-safe)"| adk_dart
    adk_litertlm --> adk_dart
    adk_dart --> adk_mcp
```

| 패키지 | 권장 용도 | 역할 |
| :--- | :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) | 터미널 CLI 및 서버/VM 앱 | 공식 `adk` CLI 실행 파일 및 `adk_dart`를 re-export하는 통합 엔트리포인트. |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | 백엔드, 클라우드, CLI 및 커스텀 SDK | 코어 에이전트 런타임, ADK 2.0 워크플로우, 모델, 세션, 도구, 평가, A2A 제공. |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Flutter 앱 (Mobile, Desktop, Web/WASM) | Web-safe `adk_core` 파사드, 43개 이상 Material 3 위젯, 7종 컨트롤러 및 스토리지 어댑터. |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 독립 MCP 프로토콜 연동 | Streamable HTTP 및 stdio MCP 클라이언트/전송 전용 패키지. |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | 온디바이스 / 오프라인 엣지 추론 | Flutter 비의존 Pure-Dart `LiteRtLmModel` 어댑터 (`litertlm_dart` 기반). |

> **선택적 배럴 Import**: `package:adk_dart/adk_dart.dart`(전체 VM) 및 `package:adk_dart/adk_core.dart`(Web/WASM safe) 외에 10개 도메인별 배럴(`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry,live}.dart`)을 제공합니다.

## 플랫폼 지원 및 ADK Python 호환성

| 기능 영역 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 비고 |
| :--- | :---: | :---: | :---: | :--- |
| 전체 API (`adk_dart.dart`) | ✅ | ⚠️ 일부 | ❌ | `dart:io`, `dart:ffi`, `dart:mirrors` 경로 포함. |
| Web-safe API (`adk_core.dart`) | ✅ | ✅ | ✅ | `dart compile wasm` 및 `flutter build web --wasm` 검증 완료. |
| 멀티 에이전트 런타임 및 워크플로우 | ✅ | ✅ | ✅ | DAG 그래프, HITL, 병렬/루프, SSE 스트리밍 전 플랫폼 동작. |
| OpenAPI 스펙 및 외부 `$ref` | ✅ | ✅ | ✅ | 로컬 포인터, 상대 파일, 원격 HTTP/HTTPS 스키마 캐싱 지원. |
| 내장 코드 실행 (Gemini) | ✅ | ✅ | ✅ | 클라우드 샌드박스에서 실행되므로 로컬 환경 불필요. |
| 로컬 코드 실행 (`UnsafeLocal`) | ✅ | ⚠️ 제한 | ❌ | 서브프로세스 실행 필요 (VM/데스크톱 전용). |
| MCP (Streamable HTTP) | ✅ | ✅ | ✅ | HTTP/SSE 기반 JSON-RPC (웹에서는 CORS 허용 필요). |
| MCP (stdio) | ✅ | ⚠️ 일부 | ❌ | `dart:io` 기반 로컬 프로세스 파이프 필요. |
| 인라인 `Skill` / `SkillToolset` | ✅ | ✅ | ✅ | 디렉토리 로딩(`loadSkillFromDir`)은 VM/IO 전용. |
| 세션 (`memory`, SQLite, Postgres, MySQL, MongoDB, Vertex) | ✅ | ⚠️ 일부 | ⚠️ Memory/REST | 로컬 DB/파일 영속화는 IO 및 네트워크 권한 필요. |
| CLI, Dev Web UI 및 A2A 서버 | ✅ | ❌ | ❌ | 터미널 및 서버 프로세스 전용. |
| GCP 엔터프라이즈 도구 (BQ / Bigtable / Spanner / Secrets) | ⚠️ 인증 | ⚠️ 인증 | ⚠️ 인증 | 내장 REST 클라이언트 제공, 유효한 자격증명/ADC 필요. |
| 음성 및 STT/TTS | 🔌 위임 | 🔌 위임 | 🔌 위임 | 기기 STT/TTS 주입 또는 `GoogleCloudSpeechRestRecognizer` 사용. |

<details>
<summary><strong>ADK Python v2.17.1 전체 호환성 매트릭스 보기</strong></summary>

상태 범례: `✅` 구현 및 테스트 완료 · `⚠️` 플랫폼/자격증명/환경 제약 · `🚧` 진행 중 / 예정.

| `adk-python` 영역 | Dart 상태 | Dart 구현 API 및 인터페이스 | 비고 |
| --- | --- | --- | --- |
| 패키지/버전 기준선 | ✅ | `adkVersion`, 패키지 버전 | 전체 5개 패키지 `2026.12.31` 정렬 (`adk-python v2.17.1`). |
| 에이전트 및 런너 | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 호출, 폴백, 리와인드, 세션 상태, 콜백, 전환 지원. |
| LLM 플로우 프로세서 | ✅ | `flows/llm_flows` 프로세서 | 지침, 정체성, 컨텐츠, 컴팩션, 컨텍스트 캐시, 코드 실행, 출력 스키마, HITL, 인증 사전 점검. |
| 워크플로우 런타임 | ✅ | `Workflow`, `BaseNode`, 함수/도구/LLM 노드, `NodeTool`, 조인, 라우트, 리플레이 | 재시도, 타임아웃, HITL, 병렬 워커, hold 기반 리플레이, START 라우팅 가드, DOT 시각화. |
| 이벤트 및 컨텐츠 변환 | ✅ | `Event`, `EventActions`, 컨텐츠/파트 모델, 노드 경로 헬퍼 | 구조화 액션, 노드 경로 빌더, 도구 응답 변환, A2A 메타데이터 보존. |
| 세션 및 상태 | ✅ | In-memory, SQLite, Postgres, MySQL, MongoDB(`mongo_dart`), Vertex AI | 단조 타임스탬프 및 마이그레이션 헬퍼 포함. |
| 메모리 및 아티팩트 | ✅ | In-memory, MongoDB, Vertex AI 메모리/RAG; In-memory/파일/GCS 아티팩트 | Pure-Dart GCS V4 Signed URL 및 `RestVertexAiRagClient.uploadFile` 내장. |
| 도구 및 툴셋 | ✅ | Function, Agent, OpenAPI, Google API, 검색/RAG, 환경, 데이터 도구 | Google Search, File Search, URL Context, 코드 실행, Computer Use, Maps, Vertex Search/RAG. |
| MCP 통합 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP는 전 플랫폼, stdio는 VM 전용. |
| 모델/제공자 | ✅ | Gemini REST/Live SSE, `AnthropicLlm`, `LiteLlm`(OpenAI, Ollama, DeepSeek, Groq), Gemma, Apigee, `LLMRegistry` | 실시간 SSE 스트리밍 및 HTTP/SSE 타임아웃 기본 내장. |
| 인증 및 자격증명 | ✅ | 인증 스키마, 자격증명 매니저/서비스, OAuth2 교환/갱신, `ToolAuthHandler` | OAuth 검색, 토큰 갱신, `client_credentials`, 세션 상태 자격증명 저장. |
| 평가 및 시뮬레이션 | ✅ | 평가 매니저/서비스, 지표 평가기, LLM-as-a-judge, 사용자 시뮬레이터 | 로컬/GCS 평가 세트, `pass@k` / `pass^k`, 스트리밍 TTFT 지표, 궤적/루브릭/안전성. |
| 플러그인 및 텔레메트리 | ✅ | 플러그인 매니저, 디버그/글로벌/반추/클리핑/아티팩트 플러그인, OpenTelemetry/SQLite | SQLite 스팬/링크 영속화(`user_version = 4`), 트레이스 보관 한도, 생명주기 훅. |
| CLI, 개발 서버, 배포 | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/optimize/conformance/migrate` | 내장 `adk-web` Dev UI 및 Cloud Run/Docker/GKE/Agent Engine 배포 지원. |
| A2A 프로토콜 | ✅ | A2A 변환기, 실행기, 에이전트 카드, `HttpA2aClient`, JSON-RPC/REST, `RemoteA2aAgent` | Pure-Dart VM/Web 클라이언트, 스트리밍, 재개/취소/재구독, SQLite 푸시 큐. |
| 코드 실행기 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor` | 내장/로컬/Docker/GKE/Cloud Run 샌드박스 기본 지원. |
| 데이터/클라우드 연동 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | 내장 REST 클라이언트 제공, 실제 호출 시 클라우드 자격증명/IAM 필요. |
| 스킬 (Skills) | ✅ | `Skill`, `SkillToolset`, 로컬/In-memory/GCS 스킬 소스 | 인라인 스킬은 Web-safe, 디렉토리 로딩은 파일시스템 필요. |
| Flutter/Web-safe UI Kit | ✅ | `adk_core`, `flutter_adk`(`material_ui`), 43개 이상 M3 위젯, 7종 컨트롤러, `AdkTheme` | `flutter build web --wasm` 빌드 검증 완료. |
| OpenAPI 외부 참조 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments`, 멀티 파일 스키마 해석기 | 로컬 포인터, 상대 파일, 원격 HTTP/HTTPS `$ref` 캐싱 및 순환 참조 방지. |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Spanner PostgreSQL 방언 근사 최근접 이웃(ANN) 벡터 검색. |
| 음성 텍스트 변환 | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | 내장 REST 인식기 및 커스텀 인식기 등록 훅 제공. |
| Python 샘플 트리 커버리지 | 🚧 | `example/`, `examples/`, `flutter_adk/example` | 20개 이상 대표 Dart/Flutter 예제 제공, 점진적 확장 중. |

</details>

## AI 코딩 에이전트 및 스킬

Antigravity, Claude Code, Codex, Gemini CLI, Cursor 같은 AI 코딩 에이전트가 올바른 패키지를 찾고 정확한 코드를 작성할 수 있도록 전용 가이드와 내장 스킬을 제공합니다.

- **LLM 전용 인덱스**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) (`llmstxt.org` 형식의 패키지, 배럴, 불변식, 스킬 링크 모음).
- **저장소 에이전트 지침**: [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md), [`CLAUDE.md`](https://github.com/adk-labs/adk_dart/blob/main/CLAUDE.md), [`GEMINI.md`](https://github.com/adk-labs/adk_dart/blob/main/GEMINI.md).
- **내장 Dart Package Skills**: `pub.dev` 배포 패키지(`adk_dart`의 `skills/`, `flutter_adk`의 `packages/flutter_adk/skills/`)에 직접 포함되어 있으며 [`.agents/skills/`](https://github.com/adk-labs/adk_dart/tree/main/.agents/skills)와 동기화됩니다.

### AI 에이전트용 핵심 규칙

- **패키지 선택**: CLI 및 짧은 VM import는 `adk`, VM 코어/도메인 배럴은 `adk_dart`, Flutter 및 Web/WASM은 `flutter_adk`(또는 `package:adk_dart/adk_core.dart`), 독립 MCP는 `adk_mcp`, 온디바이스 LiteRT-LM은 `adk_litertlm`을 사용합니다.
- **Cold `Stream<Event>`**: `runner.runAsync(...)`는 `await for` 또는 `.listen(...)`으로 소비해야만 실행됩니다.
- **AOT/Web 도구 스키마**: Flutter AOT 또는 Web/WASM 대상에서는 `FunctionTool`에 `name`, `description`, `declaration`(`FunctionDeclaration`)을 항상 명시하세요.
- **Web 안전성**: `adk_core.dart` 및 `flutter_adk` 경로에서는 `dart:io`, `dart:ffi`, `dart:mirrors`를 사용하지 마세요.

### 바로 복붙해서 쓰는 프롬프트

| 용도 | 프롬프트 |
| :--- | :--- |
| **Dart 백엔드/CLI 에이전트 (`adk_dart`)** | `https://github.com/adk-labs/adk_dart/blob/main/llms.txt 를 읽고 adk_dart(gemini-4-hydrogen), 날씨 FunctionTool, InMemoryRunner로 Dart CLI 에이전트를 만들어 줘.` |
| **Flutter / Web WASM 채팅 UI (`flutter_adk`)** | `flutter_adk(Web/WASM safe)와 packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md 규칙을 따라 명시적 FunctionDeclaration 도구를 가진 AdkChatView 화면을 추가해 줘.` |
| **`adk web` + MCP 도구 구성** | `adk CLI(dart pub global activate adk)로 에이전트를 생성하고 McpToolset(StreamableHTTPConnectionParams)으로 MCP 서버를 연결한 뒤 포트 8000으로 adk web을 실행해 줘.` |

### 제공 스킬

| 스킬 | 목적 |
| :--- | :--- |
| [`adk-dart-setup`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md) | 패키지/배럴 선택(`adk`, `adk_dart`, `flutter_adk`), API 키/Vertex AI 설정, `adk` CLI 사용법. |
| [`adk-dart-agent-builder`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-agent-builder/SKILL.md) | `LlmAgent`, `FunctionTool`, `McpToolset`, ADK 2.0 `Workflow` DAG, 세션/상태, 플러그인, `pass@k` 평가 구현. |
| [`flutter-adk-ui-builder`](https://github.com/adk-labs/adk_dart/blob/main/packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md) | Flutter 채팅/스튜디오 UI(`AdkChatView`, `AdkDevStudioView`), 컨트롤러, 도구 카드, 테마 및 스토리지 어댑터 구성. |
| [`adk-dart-architecture`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-architecture/SKILL.md) | 런타임 아키텍처, Web-safe(`adk_core.dart`) vs VM(`adk_dart.dart`) 경계 및 업스트림 패리티 규칙. |
| [`adk-dart-debug`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-debug/SKILL.md) | `Event` 스트림, `DebugLoggingPlugin`, `adk web` 트레이스를 활용한 에이전트/워크플로우 디버깅. |

## 문서 및 예제

- **AI 에이전트 인덱스**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)
- **실행 가능 예제 (20개 이상)**: [`examples/README.md`](https://github.com/adk-labs/adk_dart/blob/main/examples/README.md) · [`example/example.dart`](https://github.com/adk-labs/adk_dart/blob/main/example/example.dart)
- **문서 인덱스**: [`docs/README.md`](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **전체 변경 이력**: [`CHANGELOG.md`](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)
- **API 엔트리포인트**: [`lib/adk_dart.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_dart.dart) · [`lib/adk_core.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_core.dart)

## 테스트 및 기여

```bash
dart analyze
dart test
```

버그 제보, 기능 제안, PR은 [GitHub Issues](https://github.com/adk-labs/adk_dart/issues)와 [adk-labs/adk_dart](https://github.com/adk-labs/adk_dart) 저장소를 통해 언제든 환영합니다.

## 라이선스

Apache License 2.0으로 배포됩니다. 자세한 내용은 [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)를 참고하세요.
