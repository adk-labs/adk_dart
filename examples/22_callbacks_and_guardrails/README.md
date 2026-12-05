# 22. Callbacks & Guardrails

Demonstrates `beforeAgentCallback`, `beforeModelCallback` (input guardrail blocking forbidden keywords), `afterModelCallback` (output annotation), `beforeToolCallback` (tool argument validation), and `afterToolCallback`.

Runs offline with a scripted `BaseLlm` by default, or uses `GEMINI_API_KEY` when set.

## Run

```bash
dart pub get
dart run bin/main.dart
```
