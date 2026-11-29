# 20. Agent Evaluation Suite (`AgentEvaluator` + `dart test`)

`adk_dart`의 평가 프레임워크를 사용해 **도구 호출 경로(Trajectory)**, **최종 응답 일치도**, **커스텀 평가 지표**, **효율성 지표**를 한 번에 검증하는 실행 가능한 예제입니다.

## 구성 파일

- [`lib/weather_assistant.dart`](./lib/weather_assistant.dart): `get_weather` `FunctionTool`을 가진 에이전트, 오프라인 결정론적 LLM(`DeterministicWeatherLlm`), 커스텀 메트릭(`noApologyResponseMetric`)
- [`evals/weather_agent.test.json`](./evals/weather_agent.test.json): 기대 도구 호출(`tool_uses`)과 기대 응답(`final_response`)이 정의된 `EvalSet` 데이터셋
- [`evals/test_config.json`](./evals/test_config.json): 평가 기준(`tool_trajectory_avg_score`, `response_match_score`, `no_apology_response`) 설정
- [`bin/main.dart`](./bin/main.dart): `AgentEvaluator.evaluate`를 실행하고 케이스별 점수를 출력하는 CLI 엔트리포인트
- [`test/weather_agent_eval_test.dart`](./test/weather_agent_eval_test.dart): 정상 통과 및 회귀 실패 감지를 검증하는 `dart test` 스위트

## 실행 방법

```bash
cd examples/20_agent_evaluation_suite
dart pub get
dart run bin/main.dart
dart test
```

실제 Gemini 모델로 평가하려면 `--live` 플래그와 함께 API 키를 설정해 실행합니다:

```bash
export GEMINI_API_KEY="your-gemini-api-key"
dart run bin/main.dart --live
```
