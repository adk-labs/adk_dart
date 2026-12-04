# Agent Development Kit (ADK) for Dart

[English](README.md) | 한국어 | [日本語](README.ja.md) | [中文](README.zh.md)

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)

ADK Dart는 모듈형 런타임 프리미티브, 도구 오케스트레이션 및 MCP(Model Context Protocol) 연동을 제공하는 자율 AI 에이전트 구축 및 런타임 실행을 위한 오픈소스, 코드 중심(Code-First) Dart 엔지니어링 프레임워크입니다.

실질적인 런타임 호환성, 비동기 파이프라인 무결성 및 개발자 경험(DX)과 직관적인 API 사용성에 중점을 둔 Google ADK 아키텍처의 Dart 네이티브 포트입니다.

---

## 최신 업데이트

- **2026.12.4 (`adk-python` `v2.16.0` 패리티 동기화, `36873b39e..84e103b79`)**:
  - **텔레메트리 및 워크플로우**: 워크플로우/노드 OpenTelemetry 스팬에 `gcp.vertex.agent.invocation_id` 기록; 워크플로우 재개 시 실패한 시도 상태(`state.route = null` 및 실패한 `completed`/`sequence` 리플레이 항목) 초기화.
  - **평가 및 모델**: 공백 없는 스크립트(태국어/라오어/크메르어/미얀마어)를 위한 `_UnicodeAwareTokenizer` 유니코드 문자 단위 폴백 추가, LLM-as-a-judge 판정 파싱(`_extractLabelValue`, `parseCritique`) 강화, Gemini Interactions 스트리밍의 잘못된/비객체 함수 호출 인자 방어(`InteractionsStreamState.hasParseError`).
  - **GroundingPlugin, BQAA 및 MCP**: `GroundingPlugin`에 세션/턴 범위 팩트(`FactScope`, `registerFact`, `deleteFact`, `clearFacts`) 및 `agentNames` 필터링 추가; BigQuery Agent Analytics 평가 SQL(`content_text_summary`, 쌍을 이룬 `transfer_to_agent` `function_response`, 대소문자 무관 스키마 매칭, 쓰기 재시도 강화) 업데이트; MCP mTLS를 HTTPS URL로 제한(`shouldUseMtlsForConnection`) 및 `SessionContext.close({Duration? timeout})` 보호.
- **2026.12.3 (Web/WASM, Pure-Dart 런타임 & `flutter_adk` 마이그레이션)**:
  - **Web & WASM 호환성 (`adk_core.dart`)**: `adk_core.dart`, 평가 모델, 텔레메트리 및 플랫폼 헬퍼의 `dart:io` 의존성을 조건부 `_io.dart` / `_stub.dart` export와 `package:http`로 전환 (`dart compile wasm` 지원).
  - **Pure-Dart 런타임 및 클라우드 클라이언트**: `adk_litertlm`을 Flutter 비의존 `litertlm_dart`로 전환; `HttpA2aClient` & `DefaultA2aClientFactory` (HTTP JSON-RPC 2.0 `message/send` + SSE `message/stream`, VM/Web 분리), `GoogleCloudSpeechRestRecognizer` (`AudioTranscriber.withGoogleCloudSpeech`), `HttpGkeApiClient` (Kubernetes ConfigMap/Job/Pod 로그 REST), `RestVertexAiRagClient.uploadFile` (`multipart/related`), Pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl` / `RsaPrivateKey` + IAM `signBlob` 폴백), Google Maps 리전 Secret Manager REST + `http.Client` 주입, `FunctionTool` VM 조건부 리플렉션 스키마 추론 및 혼합 파라미터 호출, `adk run` / `adk web` Dart `agent.dart` 실행 브리지 구현.
  - **`flutter_adk` & 패키징**: `flutter_adk`를 `package:material_ui/material_ui.dart` (`^1.12.0`, Dart `^3.13.0`, Flutter `>=3.47.0`)로 마이그레이션, `.pubignore` 루트 앵커링 수정, `mysql_client_plus` (`>=0.1.3 <0.3.0`) 범위 확장, 예제/템플릿 Gemini 4 (`gemini-4-hydrogen`, `gemini-4-carbon`) 반영.
- **2026.12.2 (`adk-python` `30737fa45..36873b39e`)**:
  - **코드 실행 및 아티팩트**: `_uniqueFileName` 중복 방지 로직을 추가해 코드 실행 중 생성된 각 이미지를 개별 아티팩트로 저장.
  - **Eventarc Stable 승격**: `EventarcToolset` 및 `EventarcToolConfig`를 실험적 단계에서 `FeatureStage.stable`(`defaultOn: true`)로 승격.
  - **원격 샌드박스 경로 격리**: `resolveSandboxPath`를 추가·export하고 Daytona, E2B, OpenSandbox, AgentEngine/VMaaS 환경에서 초기화 및 I/O 전에 워크스페이스 탈출 경로 차단.
  - **인증 및 OpenAPI 검증**: `InMemoryCredentialService` / `SessionStateCredentialService`의 빈 `credentialKey` 안전 처리, `jsonToAuthScheme`/`jsonToAuthCredential` 헬퍼 추가, `RestApiTool`의 미해결 `$ref` 차단.
- **ADK Python `2.15.1` 및 `adk-web` 완벽 패리티**:
  - **런타임 및 모델**: 공식 Gemini wire-format 직렬화를 위한 `LlmRequest.toGenerateContentBody()`, `Event.acceptConvenienceKwargs`(`author`, `text`, `thought`, `functionCall`, `functionResponse`, `customMetadata`), `LlmAgent.rejectMisplacedGenerateContentKwargs` 검증 가드, `AuthHandler.getAuthResponseAsync` 비동기 토큰/상태 정리, `FileArtifactService` 줄바꿈 보존 지원.
  - **도구, MCP 및 워크플로우**: `BaseTool.displayTitle`(`adk:tool_display_names` 메타데이터 노출), `FunctionTool` Enum 확인 와이어 값 보존, MCP 서버 종료 시 세션 자동 재생성, `ReplayManager` `waitForOutput` 재개 가드 추가.
  - **평가 및 Dev UI**: 멀티 런 평가 지표 `pass@k`(`>= 1` 통과) 및 `pass^k`(전체 `k` 통과) 기준 추가, `adk generate_agent_card` CLI 명령어, Web UI UTF-8 `data:` URL 디코딩 반영.
- **도메인별 서브 엔트리포인트 배럴 및 모듈화 아키텍처**: `adk_dart.dart`, `adk_core.dart` 외에 9개 도메인별 선택적 엔트리포인트(`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry}.dart`) 추가 및 대형 서브시스템 `part` / `part of` 모듈화.
- **ADK 2.0 워크플로우 및 Managed Agent 지원**: 핵심 ADK 2.0 아키텍처 완벽 지원:
  - **v2 워크플로우**: `Workflow`, `BaseNode`, `JoinNode` 등을 활용한 선언적 DAG 노드 그래프 스케줄링, 의존성 관리, 조건부 분기 라우팅 및 상태 병합 지원.
  - **Managed Agents**: `ManagedAgent` 및 `RemoteMcpServer` 설정을 통한 GCP Vertex AI Managed Agents Interactions API 직접 RPC 연동 지원.
- **MCP 프로토콜 코어 패키지 분리**: `packages/adk_mcp` 패키지를 추가하고 Streamable HTTP MCP 전송 계층을 독립 패키지로 모듈화.
- **MCP 스펙 고도화**: 세션 복구, 요청 ID 기반 SSE 응답 매칭, 취소 알림 인터럽트, 기능(Capability) 기반 RPC 사용 등 MCP 생명주기 및 전송 안정성 강화.

## 핵심 기능

- **코드 중심 에이전트 런타임**: `BaseAgent`, `LlmAgent`(`Agent` 별칭) 및 명시적 인보케이션/세션 컨텍스트 객체를 사용한 에이전트 구축.
- **이벤트 기반 실행 파이프라인**: `Runner` / `InMemoryRunner`를 통한 비동기 에이전트 실행 및 `Event` 스트림 디스패치.
- **계층형 멀티 에이전트 오케스트레이션**: `subAgents`를 사용한 계층적 에이전트 트리 구성 및 자율 Hand-off 상태 전이.
- **풍부한 도구 생태계**: `FunctionTool`, OpenAPI 도구, Google API 툴셋, 엔터프라이즈 데이터 도구(BigQuery/Bigtable/Spanner), MCP 툴셋 기본 제공.
- **MCP 프로토콜 연동**: `adk_mcp` 기반의 `McpToolset` 및 `McpSessionManager`를 통해 Streamable HTTP로 원격 MCP 서버 연동.
- **개발자 CLI + Dev Server UI**: `adk` CLI(`create`, `run`, `web`, `api_server`, `deploy`)를 통한 스캐폴딩, 대화형 터미널 런타임 및 웹 디버그 UI 지원.

## ADK Python 호환성 현황

ADK Dart는 Dart 네이티브 정적 타입 시스템, 비동기 스트림(`Stream<Event>`), 패키지 구조 및 플랫폼 제약 조건을 준수하면서 `adk-python`과 동일하게 동작하도록 설계되었습니다. 현재 릴리즈 기준선은 `adk-python` `2.16.0`을 추적합니다.

상태 범례:

- `✅` 구현 완료 및 호환성/런타임 테스트 통과.
- `⚠️` 플랫폼, 자격증명 또는 환경 제약 조건 하에 구현됨.
- `🚧` 향후 계획 / 미구현.

| `adk-python` 영역 | Dart 상태 | Dart 구현 API 및 인터페이스 | 비고 |
| --- | --- | --- | --- |
| 패키지/버전 기준선 | ✅ | `adkVersion`, 패키지 버전 | `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, `adk_litertlm` 최신(`2026.12.4`) 정렬 완료; ADK 기준 버전은 `2.16.0`. |
| 에이전트 및 런너 | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 핵심 호출, 실시간 폴백, 세션 롤백 및 리와인드(Rewind), 세션 상태, 콜백 및 Agent Transfer 구현 완료. |
| LLM 플로우 프로세서 | ✅ | `flows/llm_flows` 하위 요청/응답 프로세서 | 지침, 정체성, 컨텐츠, 토큰 컴팩션, 컨텍스트 캐시, 코드 실행, 출력 스키마, 툴 확인(HITL), 사전 인증 및 에이전트 전환 처리. |
| 워크플로우 런타임 | ✅ | `Workflow`, `BaseNode`, 함수/도구/LLM-Agent 노드, `NodeTool`(도구화된 워크플로우), 조인, 라우트, 동적 노드, 리플레이 헬퍼 | 재시도, 타임아웃, 입력 요청/HITL, 병렬 워커, 워크플로우 리플레이 및 상태 복원(State Restoration), START 라우팅 가드, 완료 태스크 배칭, 엄격한 입력 스키마 검증, 그래프 직렬화, DOT 시각화 포팅 완료. |
| 이벤트 및 컨텐츠 변환 | ✅ | `Event`, `EventActions`, 컨텐츠/파트 모델, 노드 경로 헬퍼 | 구조화 이벤트 액션, 노드 경로 빌더, 함수/도구 응답 변환, A2A 메타데이터 보존 포함. |
| 세션 및 상태 | ✅ | In-Memory, SQLite, Database, Vertex AI 세션 서비스, 마이그레이션 헬퍼 | 로컬 및 원격 세션 API 구현 완료; 네트워크/클라우드 백엔드는 적절한 자격증명 및 엔드포인트 필요. |
| 메모리 및 아티팩트 | ✅ | In-Memory 메모리, Vertex AI 메모리/RAG, In-Memory/파일/GCS 아티팩트 | Pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl`, 로컬 RSA-SHA256 + IAM `signBlob`) 및 `RestVertexAiRagClient.uploadFile` 내장; 실제 클라우드 호출 시 자격증명 필요. |
| 도구 및 툴셋 | ✅ | 함수 도구, 에이전트 도구, OpenAPI 도구, Google API 도구, 검색/검색증강 도구, 환경 도구, 데이터 도구 | Google 검색, URL 컨텍스트, 코드 실행, 컴퓨터 사용, Google Maps, 엔터프라이즈 웹 검색, Vertex AI 검색, Vertex RAG 내장 지원. |
| MCP 통합 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP는 HTTP/CORS가 허용되는 VM/Flutter/Web 전반에서 동작. Stdio는 로컬 프로세스 실행이 필요하여 VM 전용. |
| 모델/제공자 | ✅ | Gemini REST/Live SSE, Anthropic Claude (`AnthropicLlm`), LiteLLM/OpenAI (`LiteLlm` for GPT-4o, o3-mini, Ollama, DeepSeek, Groq), Gemma, Apigee, Chat Completions, `LLMRegistry` | 모든 프로바이더에 걸쳐 SSE 실시간 토큰 스트리밍 및 동적 모델 라우팅 제공. |
| 인증 및 자격증명 | ✅ | 인증 스키마, 자격증명 매니저/서비스, OAuth2 교환/갱신, 서비스 계정 훅 | 도구 인증, 인증 응답 영속화, OAuth 검색, 토큰 교환/갱신 및 세션 상태 자격증명 저장 지원. |
| 평가 및 시뮬레이션 | ✅ | 평가 매니저/서비스, 지표 평가기, LLM-as-a-judge, 사용자 시뮬레이터 | 로컬/GCS 평가 세트 매니저, 궤적/최종응답/루브릭/안전성 지표, 시뮬레이터 기반 응답 생성 구현. |
| 플러그인 및 텔레메트리 | ✅ | 플러그인 매니저, 디버그/글로벌/반추/아티팩트저장 플러그인, OpenTelemetry/SQLite/클라우드 텔레메트리 | SQLite 트레이스 영속화, 메트릭스 계측, 자동 트레이싱 및 플러그인 생명주기 훅 지원. |
| CLI, 개발 서버, 배포 | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/conformance/migrate` | Dart CLI 환경에 맞춰 포팅 완료. |
| A2A 프로토콜 | ✅ | A2A 변환기, 실행기, 에이전트 카드, `HttpA2aClient`, JSON-RPC/REST 태스크 라우트, `RemoteA2aAgent` | Pure-Dart `HttpA2aClient` (`message/send`, SSE `message/stream`, VM/Web) 내장, 태스크 재개/취소/재구독, 푸시 알림 및 SQLite 기반 영속 푸시 큐 지원. |
| 코드 실행기 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor`, `VertexAiCodeExecutor` | LLM 플로우(`code_execution.dart`) + 로컬(Python/Dart/Node/shell), Docker, GKE(`HttpGkeApiClient`), Cloud Run 샌드박스, Gemini 내장 실행 즉시 동작; `AgentEngineSandboxCodeExecutor` 및 deprecated `VertexAiCodeExecutor`는 클라이언트 주입 필요; 실제 실행은 환경/정책에 의존. |
| 데이터/클라우드 연동 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | 런타임 클라이언트 및 파사드 구현 완료(리전 Secret Manager REST 포함); 실제 동작은 클라우드 자격증명 필요. |
| 스킬 (Skills) | ✅ | `Skill`, `SkillToolset`, 로컬/In-Memory/GCS 스킬 소스, 스킬 프롬프트 포맷팅 | 인라인 및 디렉토리 기반 스킬 구현 완료. 파일시스템 기반 로딩은 Flutter Web 미지원. |
| Flutter/Web-Safe API & UI Kit | ✅ | `adk_core`, `flutter_adk` (`material_ui`), 40+ Turnkey M3 위젯, 7종 리액티브 컨트롤러, `AdkTheme`, WASM 지원 | Flutter Web/WASM 컴파일 검증 완료(`flutter build web --wasm`). `package:material_ui` (`^1.12.0`) 마이그레이션 완료; `AdkChatView`, `AdkDevStudioView`, `AdkAgentManagementView`, 7종 컨트롤러 및 SSE 스트리밍 제공. |
| OpenAPI 외부 참조 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments`, 멀티 파일 스키마 해석기 | 로컬 포인터, 상대 경로 파일 참조 (`./`, `../`), 원격 HTTP/HTTPS `$ref` 심층 캐싱 및 순환 참조 방지 지원. |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Spanner PostgreSQL 방언(Dialect)의 JSONB 옵션 기반 근사 최근접 이웃(ANN) 벡터 검색 쿼리 완벽 지원. |
| 음성 텍스트 변환 런타임 | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | Pure-Dart Google Cloud Speech REST 인식기 (`AudioTranscriber.withGoogleCloudSpeech`) 기본 내장 및 커스텀 인식기 훅 지원. |
| Python 샘플 트리 커버리지 | 🚧 | 예제, `flutter_adk/example`, 문서 | 대표적인 Dart/Flutter 예제 제공; Python 전체 샘플 트리는 점진적 확장 중. |

## 생태계 아키텍처 및 패키지 선택 가이드

```
+-------------------------------------------------------------------------------+
|                                    adk                                        |
|              (공식 CLI 툴체인 실행 바이너리 & 최상위 통합 엔트리포인트)               |
+-------------------------------------------------------------------------------+
       |                                                    |
       v (의존)                                              v (의존)
+------------------------------------+   +------------------------------------+
|             adk_dart               |   |            flutter_adk             |
|   (에이전트 코어 런타임 및 SDK 엔진)  |   |  (Flutter 멀티플랫폼 & Web Safe API)|
+------------------------------------+   +------------------------------------+
       |                                                    |
       +--------------------+-------------------------------+
                            |
             +--------------+--------------+
             |                             |
             v                             v
+--------------------------+  +--------------------------+
|         adk_mcp          |  |       adk_litertlm       |
| (Model Context Protocol) |  | (온디바이스 LiteRT/Gemini) |
+--------------------------+  +--------------------------+
```

| 개발 환경 및 목적 | 권장 패키지 | 역할 및 핵심 가치 |
| :--- | :--- | :--- |
| 터미널에서 CLI 도구 실행 (`adk create`, `adk run`, `adk web`) 또는 백엔드 에이전트 개발 | [`adk`](https://pub.dev/packages/adk) | 공식 CLI 실행 바이너리 및 Dart VM 최상위 통합 엔트리포인트 |
| 코어 SDK 프리미티브 기반 백엔드/클라우드/서버 에이전트 개발 | [`adk_dart`](https://pub.dev/packages/adk_dart) | 에이전트, 러너, 워크플로우 2.0 엔진을 제공하는 SDK 핵심 라이브러리 |
| Flutter 클라이언트 앱 개발 (모바일, 데스크톱, Web, WASM) | [`flutter_adk`](https://pub.dev/packages/flutter_adk) | 40+ Turnkey 위젯, 6종 리액티브 컨트롤러, `AdkTheme` & `AdkCardStyle`, WASM 및 SSE 스트리밍 지원 UI Kit |
| MCP(Model Context Protocol) 클라이언트/서버 연동 | [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 독립형 표준 MCP 프로토콜 전송/세션 패키지 |
| 온디바이스 엣지 디바이스 Gemini Nano / LiteRT 가속 | [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | 온디바이스 경량 LLM 런타임 통합 패키지 |

빠른 선택 가이드:

- 터미널에서 `adk` CLI를 사용하거나 통합 패키지를 쓸 때는 `adk`를 선택하세요.
- 코어 SDK 라이브러리에 직접 의존할 때는 `adk_dart`를 선택하세요.
- Flutter 앱 개발 시에는 `flutter_adk`를 선택하세요.

## 플랫폼별 세부 지원 및 제약 사항 (Platform Matrix & Limitations)

| 기능 영역 | Dart VM (서버/CLI/데스크톱) | Flutter 모바일 (iOS/Android) | Flutter Web / WASM | 제약 사항 및 필요 환경 |
| :--- | :---: | :---: | :---: | :--- |
| **멀티 에이전트 및 워크플로우 2.0** | ✅ 완벽 지원 | ✅ 완벽 지원 | ✅ 완벽 지원 | DAG 그래프, 순차/병렬/루프 에이전트, HITL 일시정지 전 플랫폼 동작. |
| **Multi-LLM & SSE 실시간 스트리밍** | ✅ 완벽 지원 | ✅ 완벽 지원 | ✅ 완벽 지원 | Gemini, Claude, OpenAI, Ollama, Groq 토큰 단위 실시간 SSE 수신. |
| **OpenAPI 스펙 및 외부 `$ref` 해석** | ✅ 완벽 지원 | ✅ 완벽 지원 | ✅ 완벽 지원 | 인라인, 상대 경로, 원격 HTTP/HTTPS `$ref` 스키마 캐싱 및 순환 참조 방지. |
| **Gemini 내장 코드 실행기 (`BuiltIn`)** | ✅ 완벽 지원 | ✅ 완벽 지원 | ✅ 완벽 지원 | Google 서버 샌드박스에서 실행; 로컬 환경 설치 불필요. |
| **로컬 코드 실행기 (`UnsafeLocal`)** | ✅ 완벽 지원 | ⚠️ 권한 제약 | ❌ 브라우저 제약 | Dart, Python, Node, Shell 서브프로세스 실행. 브라우저/모바일 OS 프로세스 격리 정책 적용. |
| **컨테이너 / K8s / Cloud Run 샌드박스** | ⚠️ 인프라 필요 | ⚠️ 인프라 필요 | ⚠️ 인프라 필요 | 호스트 머신의 Docker 데몬, Kubernetes 클러스터, GCP 인증/IAM 권한 필요. |
| **MCP 연동 (Streamable HTTP)** | ✅ 완벽 지원 | ✅ 완벽 지원 | ✅ 완벽 지원 | 표준 HTTP/SSE 기반 JSON-RPC 통신 (웹은 서버의 CORS 허용 필요). |
| **MCP 연동 (Stdio 파이프)** | ✅ 완벽 지원 | ❌ 프로세스 제약 | ❌ 샌드박스 제약 | `dart:io` `Process` 기반 파이프 통신 (Dart VM / Desktop / Server 전용). |
| **GCP 데이터 연동 (Spanner/BQ 등)** | ⚠️ 인증 필요 | ⚠️ 인증 필요 | ⚠️ 인증 필요 | 클라이언트 SDK 로직 완비; 실제 호출 시 서비스 계정 JSON 또는 ADC 필요. |
| **음성 대화 (STT / TTS)** | 🔌 델리게이트 | 🔌 델리게이트 | 🔌 델리게이트 | 상태 제어 및 음파 UI 완비; 기기별 STT 패키지(`speech_to_text`, Web Speech API) 주입. |

## 설치 방법

### 최신 안정화 버전 (권장)

```bash
dart pub add adk_dart
```

또는 `pubspec.yaml`:

```yaml
dependencies:
  adk_dart: ^2026.12.4
  # 또는 통합 CLI 퍼사드 패키지:
  # adk: ^2026.12.4
```

짧은 import 패키지(`adk`)를 사용하는 경우:

```bash
dart pub add adk
```

### 개발 버전 (Git 참조)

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

## Gemini API 환경 변수 설정

ADK Dart는 다음 환경 변수명을 기본으로 권장합니다:

- `GOOGLE_API_KEY` (권장)

호환성을 위해 `GEMINI_API_KEY` 별칭도 함께 지원합니다.

### 옵션 A: Gemini API 모드 (기본값)

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

### 옵션 B: Vertex AI 모드

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

## 빠른 시작 (Quick Start)

환경 변수 또는 `.env` 파일에 `GOOGLE_API_KEY`(또는 `GEMINI_API_KEY`)를 설정한 뒤 아래 예제를 바로 실행할 수 있습니다.

### 1. 기본 Gemini 에이전트 (`Agent` + `InMemoryRunner`)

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

### 2. 커스텀 도구 연결 (`FunctionTool`)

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

### 3. 실시간 SSE 스트리밍 (`RunConfig` + `StreamingMode.sse`)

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

### 4. 멀티 에이전트 파이프라인 (`SequentialAgent` + 세션 상태)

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

### 5. MCP 서버 연결 (`McpToolset`)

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

ADK Dart는 MCP 지원을 기본 내장하며, 프로토콜 프리미티브를 별도 패키지로 제공합니다:

- `packages/adk_mcp`: Dart용 MCP 전송/생명주기 코어
- `adk_dart` MCP 계층: ADK 도구/런타임 연동 (`McpToolset`, `McpSessionManager`, `LoadMcpResourceTool`, `McpInstructionProvider`)

## AI 코딩 에이전트 스킬 (Antigravity, Claude Code, Codex, Gemini CLI)

본 저장소는 AI 코딩 에이전트가 ADK Dart 및 Flutter 패키지를 즉시 이해하고 정확한 코드를 작성할 수 있도록 루트 컨텍스트 파일([`AGENTS.md`](AGENTS.md), [`CLAUDE.md`](CLAUDE.md), [`GEMINI.md`](GEMINI.md))과 [`.agents/skills/`](.agents/skills/)(`.claude/skills/` 심볼릭 링크 포함) 하위 5종의 스킬을 기본 제공합니다:

| 스킬 이름 | 경로 | 주요 역할 |
| --- | --- | --- |
| **`adk-dart-setup`** | [`.agents/skills/adk-dart-setup/SKILL.md`](.agents/skills/adk-dart-setup/SKILL.md) | 패키지(`adk`, `adk_dart`, `flutter_adk`) 및 도메인 배럴 선택, API 키/Vertex AI 환경 설정, `adk` CLI 사용법 |
| **`adk-dart-agent-builder`** | [`.agents/skills/adk-dart-agent-builder/SKILL.md`](.agents/skills/adk-dart-agent-builder/SKILL.md) | `LlmAgent`, `FunctionTool`/`BaseTool`/`McpToolset`, ADK 2.0 `Workflow` DAG, 멀티 에이전트, 세션/상태, 콜백/플러그인, `pass@k`/`pass^k` 평가 작성 가이드 |
| **`flutter-adk-ui-builder`** | [`.agents/skills/flutter-adk-ui-builder/SKILL.md`](.agents/skills/flutter-adk-ui-builder/SKILL.md) | Flutter 완성형 뷰(`AdkChatView`, `AdkDevStudioView`), 7종 컨트롤러, 특화 도구/평가 카드, `AdkTheme` & `AdkCardStyle`, 세션 스토리지 연동 가이드 |
| **`adk-dart-architecture`** | [`.agents/skills/adk-dart-architecture/SKILL.md`](.agents/skills/adk-dart-architecture/SKILL.md) | 런타임 내부 구조, Web-safe(`adk_core.dart`) vs VM(`adk_dart.dart`) 경계 규칙 및 `adk-python` / `adk-web` 패리티 컨벤션 |
| **`adk-dart-debug`** | [`.agents/skills/adk-dart-debug/SKILL.md`](.agents/skills/adk-dart-debug/SKILL.md) | `Event` 스트림 검사, `DebugLoggingPlugin`, `adk web` 트레이스/실행 엔드포인트를 활용한 에이전트 및 워크플로우 디버깅 가이드 |

## 기능 하이라이트 코드 예제

### 단일 에이전트 정의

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

### 멀티 에이전트 시스템 구성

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

### 개발용 CLI 및 Web UI

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` 명령은 `http://127.0.0.1:8000`에서 로컬 개발 서버 및 대화형 디버그 UI를 호스팅합니다.

## 테스트

```bash
dart test
dart analyze
```

## 라이선스

이 프로젝트는 Apache 2.0 라이선스 하에 배포됩니다. 자세한 내용은 [LICENSE](LICENSE) 파일을 참조하세요.
