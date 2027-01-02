<div align="center">

# Dart용 Agent Development Kit (ADK) (`adk`)

ADK Dart 생태계의 공식 CLI 툴체인 및 최상위 통합 VM 엔트리포인트 패키지입니다.

[English](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.md) | 한국어 | [日本語](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ja.md) | [中文](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk.svg)](https://pub.dev/packages/adk)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)

[빠른 시작](#설치-및-빠른-시작) · [CLI 명령어](#cli-명령어) · [생태계 패키지](#생태계-패키지) · [플랫폼 지원](#플랫폼-지원) · [변경 이력](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)

</div>

---

## 최신 업데이트

최신 기준선: **`2026.12.31`** (`adk_dart ^2026.12.31`, `adk_mcp ^2026.12.31`, `adk-python v2.17.1`, `adk-web 33b24b4`, Dart `^3.13.0`).

- **로컬 세션 및 리플레이 정렬**: `createLocalSessionService`가 공용 `SqliteSessionService`를 기본으로 사용하며 `adk_dart ^2026.12.31`의 hold 기반 워크플로우 리플레이와 일치합니다.
- **Dart 3.13 및 서버 현대화**: 최소 SDK를 Dart `^3.13.0`으로 상향하고 Dev Web Server 라우트에 패턴 매칭, Conformance 모델에 Primary Constructor를 적용했습니다.
- **영속화 및 스트리밍 평가**: `mongo_dart` 기반 `mongodb://` / `mongodb+srv://` 등록, opt-in SSE 스트리밍 평가(`time_to_first_response_token_v1`), 디버그 트레이스 보관 한도를 추가했습니다.

전체 릴리즈 이력은 [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)에서 확인할 수 있습니다.

## 주요 기능

- **통합 `adk` CLI 툴체인**: 스캐폴딩, 채팅, 내장 `adk-web` 디버깅, 평가(`pass@k` / `pass^k`), 최적화, A2A 에이전트 카드 생성, 세션 마이그레이션, 배포를 단일 실행 파일로 제공합니다.
- **최상위 통합 엔트리포인트**: `import 'package:adk/adk.dart';` 한 줄로 전체 VM 우선 ADK Dart 런타임(`Agent`, `Runner`, `Workflow`, 도구, MCP, A2A)을 사용할 수 있습니다.
- **내장 Dev Web UI**: `adk web` 실행 시 `http://127.0.0.1:8000/dev-ui/`에서 이벤트/트레이스를 시각적으로 디버깅할 수 있습니다.

## 설치 및 빠른 시작

### 전역 CLI로 사용

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

### Dart 라이브러리로 사용

```bash
dart pub add adk
```

또는 `pubspec.yaml`에 직접 추가하세요 (Dart `^3.13.0` 이상 필요).

```yaml
dependencies:
  adk: ^2026.12.31
```

`.env`에 `GOOGLE_API_KEY`(또는 `GEMINI_API_KEY`)를 설정한 뒤(Vertex AI는 `GOOGLE_GENAI_USE_VERTEXAI=1`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION` 추가) 아래와 같이 실행하세요.

```dart
import 'package:adk/adk.dart';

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

## CLI 명령어

| 명령어 | 설명 |
| :--- | :--- |
| `adk create` | 새 에이전트 프로젝트 스캐폴딩 (`--type CODE\|CONFIG\|BASIC\|WORKFLOW`). |
| `adk run [query]` | 대화형 채팅 또는 단일 질의 실행 (`--jsonl`, `--timeout`, `--resume`, `--replay`). |
| `adk web` | `/dev-ui/`에 내장 `adk-web` UI를 포함한 로컬 개발 서버 기동. |
| `adk api_server` | 브라우저 UI 없이 REST/SSE/A2A 에이전트 API만 서빙. |
| `adk eval` / `adk eval_set` | 평가 세트 관리 및 점수 측정 (`pass@k`, `pass^k`, 스트리밍 TTFT). |
| `adk optimize` | 에이전트 프롬프트 및 설정 최적화. |
| `adk deploy` | `cloud_run`, `docker`, `agent_engine`, `gke` 배포. |
| `adk generate_agent_card` | A2A 에이전트 카드 JSON 생성. |
| `adk conformance` | ADK 호환성 테스트 스위트 실행. |
| `adk migrate session` | 영속 세션 DB 포맷 마이그레이션. |
| `adk telemetry` / `adk doctor` / `adk test` | 텔레메트리 조회, 로컬 환경 점검 및 에이전트 테스트 실행. |

## 생태계 패키지

```mermaid
flowchart LR
    Bin["adk CLI 실행 파일\n(bin/adk.dart)"]
    WebUI["adk-web 정적 번들\n(lib/src/cli/browser/)"]
    AdkPkg["adk\n(CLI 및 통합 파사드)"]
    Core["adk_dart\n(코어 런타임 SDK)"]
    Mcp["adk_mcp\n(MCP 전송 계층)"]

    Bin --> AdkPkg
    WebUI --> AdkPkg
    AdkPkg --> Core
    Core --> Mcp
```

| 패키지 | 권장 용도 |
| :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) (본 패키지) | 터미널 CLI 실행 또는 짧은 import 경로의 Dart VM/서버 에이전트 개발. |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | 코어 SDK 프리미티브 또는 Web-safe `adk_core.dart` 직접 의존. |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Material 3 UI 위젯이 포함된 Flutter 모바일/데스크톱/Web(WASM) 앱 개발. |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 독립 Streamable HTTP / stdio MCP 전송 프리미티브 사용. |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | Flutter 비의존 온디바이스 LiteRT-LM / Gemini Nano 추론. |

## 플랫폼 지원

| 항목 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 비고 |
| :--- | :---: | :---: | :---: | :--- |
| `import 'package:adk/adk.dart';` | ✅ | ⚠️ 일부 | ❌ | VM 우선 `package:adk_dart/adk_dart.dart`를 re-export. |
| `adk` CLI 실행 파일 | ✅ | ❌ | ❌ | 터미널/VM 전용. |
| Web-safe 엔트리포인트 (`adk_core`) | ❌ | ❌ | ❌ | [`flutter_adk`](https://pub.dev/packages/flutter_adk) 또는 `package:adk_dart/adk_core.dart` 사용. |

<details>
<summary><strong>파사드 기능 매트릭스 보기</strong></summary>

| 영역 | 기능 | 상태 | 비고 |
| :--- | :--- | :---: | :--- |
| 패키지 역할 | 짧은 import 경로 (`package:adk/adk.dart`) | ✅ | 본 패키지의 핵심 목적. |
| API 표면 | `adk_dart` 런타임/도구 API re-export | ✅ | 업스트림 API 표면을 그대로 노출. |
| CLI | `adk` 실행 파일 전달 (`bin/adk.dart`) | ✅ | 업스트림 CLI 툴체인으로 전달. |
| 런타임 패리티 | `adk_dart ^2026.12.31`과 동작 일치 | ✅ | 별도 분기 런타임 없음. |
| Web-safe 서브셋 | 독립 `adk_core` export | ❌ | `adk_dart` 및 `flutter_adk`에서 제공. |

</details>

## AI 코딩 에이전트 안내

- **인덱스 및 지침**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md) · [`skills/adk-dart-setup/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md)
- **패키지 선택 규칙**: CLI 명령과 Dart VM/서버 앱은 `adk`(`package:adk/adk.dart`), Flutter 및 Web/WASM 앱은 [`flutter_adk`](https://pub.dev/packages/flutter_adk) 또는 `package:adk_dart/adk_core.dart`를 사용하세요.
- **시작 프롬프트**: `https://github.com/adk-labs/adk_dart/blob/main/llms.txt 를 읽고 adk CLI(dart pub global activate adk)를 설치한 뒤 adk create my_agent 로 프로젝트를 만들고 adk web --port 8000 . 을 실행해 줘.`

## 링크 및 참고 자료

- **코어 패키지**: [pub.dev/packages/adk_dart](https://pub.dev/packages/adk_dart)
- **전체 설정 및 문서**: [adk_dart README](https://github.com/adk-labs/adk_dart/blob/main/README.ko.md) · [docs/README.md](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **변경 이력**: [packages/adk/CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)
- **이슈 및 저장소**: [github.com/adk-labs/adk_dart](https://github.com/adk-labs/adk_dart)

## 라이선스

Apache License 2.0으로 배포됩니다. 자세한 내용은 [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)를 참고하세요.
