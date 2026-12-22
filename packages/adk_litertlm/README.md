# adk_litertlm

English | [한국어](README.ko.md) | [日本語](README.ja.md) | [中文](README.zh.md)

LiteRT-LM model integration for ADK Dart packages.

This package provides a pure-Dart (no Flutter dependency) `LiteRtLmModel` implementation that connects [litertlm_dart](https://pub.dev/packages/litertlm_dart) on-device models to the ADK Dart agent runtime, enabling fully offline, on-device AI agent execution.

## Features

- **On-device inference**: Run agents entirely on-device using LiteRT-LM models.
- **ADK runtime integration**: Drop-in `BaseLlm` implementation compatible with `LlmAgent` and the full ADK pipeline.
- **Streaming support**: Real-time token-by-token streaming responses.

## Installation

```bash
dart pub add adk_litertlm
```

Or add to your `pubspec.yaml`:

```yaml
dependencies:
  adk_litertlm: ^2026.12.22+1
```

## Getting Started

```dart
import 'package:adk_dart/adk_dart.dart';
import 'package:adk_litertlm/adk_litertlm.dart';
import 'package:litertlm_dart/litertlm_dart.dart';

final model = LiteRtLmModel.fromConfig(
  EngineConfig(modelPath: '/path/to/model.litertlm'),
  model: 'gemma-4-e2b',
);
final agent = LlmAgent(
  name: 'local_agent',
  model: model,
  instruction: 'Help the user locally.',
);
```

## ADK 2.0 Compatibility

This package is aligned with ADK 2.0, supporting v2 Workflows (declarative node-graph scheduling) and Managed Agent integration for hybrid on-device + cloud execution.
