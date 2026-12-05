# 23. OpenAPI Toolset (`OpenAPIToolset` + `RestApiTool`)

Demonstrates parsing an OpenAPI 3.0 specification with `OpenAPIToolset` to automatically generate `RestApiTool`s and invoke a local REST API from an ADK agent.

Runs offline with a local `HttpServer` mock Pet Store API and scripted `BaseLlm` by default, or uses `GEMINI_API_KEY` when set.

## Run

```bash
dart pub get
dart run bin/main.dart
```
