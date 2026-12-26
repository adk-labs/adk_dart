#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MODE="full"
SETUP_CI_OVERRIDES=0
WRITE_CI_OVERRIDES=0

for arg in "$@"; do
  case "$arg" in
    --fast)
      MODE="fast"
      ;;
    --full)
      MODE="full"
      ;;
    --setup-ci-overrides)
      SETUP_CI_OVERRIDES=1
      ;;
    --write-ci-overrides)
      WRITE_CI_OVERRIDES=1
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./tool/shift_left_check.sh [--fast|--full] [--setup-ci-overrides|--write-ci-overrides]

Modes:
  --fast                Run sync, docs/mermaid, adk_core web compile, skill/tool tests,
                        and static analysis across all 5 packages.
  --full                Run all --fast checks plus full test suites across all 5 packages (default).

Override helpers (for CI; never overwrite existing developer files):
  --setup-ci-overrides  Create missing local-path pubspec_overrides.yaml and clean up on exit.
  --write-ci-overrides  Create missing local-path pubspec_overrides.yaml and leave them on disk.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 64
      ;;
  esac
done

CREATED_OVERRIDES=()

cleanup_overrides() {
  for file in "${CREATED_OVERRIDES[@]:-}"; do
    if [ -n "$file" ] && [ -f "$file" ]; then
      rm -f "$file"
    fi
  done
}

write_override_if_missing() {
  local target="$1"
  local content="$2"
  if [ ! -f "$target" ]; then
    printf '%s\n' "$content" > "$target"
    CREATED_OVERRIDES+=("$target")
    echo "[shift-left] created temporary $target"
  fi
}

if [ "$SETUP_CI_OVERRIDES" -eq 1 ] || [ "$WRITE_CI_OVERRIDES" -eq 1 ]; then
  if [ "$SETUP_CI_OVERRIDES" -eq 1 ]; then
    trap cleanup_overrides EXIT
  fi
  write_override_if_missing "pubspec_overrides.yaml" \
"dependency_overrides:
  adk_mcp:
    path: packages/adk_mcp
  adk_litertlm:
    path: packages/adk_litertlm"

  for pkg in adk adk_litertlm flutter_adk; do
    write_override_if_missing "packages/${pkg}/pubspec_overrides.yaml" \
"dependency_overrides:
  adk_dart:
    path: ../..
  adk_mcp:
    path: ../adk_mcp"
  done
fi

echo "=== [1/5] Package Sync & Skill Mirror Check ==="
dart run tool/check_package_sync.dart

echo "=== [2/5] Docs, Mermaid & Skill Link Check ==="
dart run tool/check_docs_and_mermaid.dart

echo "=== [3/5] adk_core Web Compile Smoke ==="
./tool/check_adk_core_web_compile.sh

echo "=== [4/5] Fast Shift-Left Tests (skills & tools) ==="
dart test test/repo_agent_skills_test.dart test/tool_shift_left_checks_test.dart

echo "=== [5/5] Static Analysis across 5 packages ==="
(cd "$ROOT_DIR/packages/adk_mcp" && dart analyze)
(cd "$ROOT_DIR/packages/adk_litertlm" && dart analyze)
(cd "$ROOT_DIR" && dart analyze lib test)
(cd "$ROOT_DIR/packages/adk" && dart analyze)
if command -v flutter >/dev/null 2>&1; then
  (cd "$ROOT_DIR/packages/flutter_adk" && flutter analyze --no-pub)
else
  echo "[shift-left] flutter not found on PATH; skipping flutter_adk analyze."
fi

if [ "$MODE" = "full" ]; then
  echo "=== [FULL] Running test suites across 5 packages ==="
  (cd "$ROOT_DIR/packages/adk_mcp" && dart test)
  (cd "$ROOT_DIR/packages/adk_litertlm" && dart test)
  (cd "$ROOT_DIR" && dart test)
  (cd "$ROOT_DIR/packages/adk" && dart test)
  if command -v flutter >/dev/null 2>&1; then
    (cd "$ROOT_DIR/packages/flutter_adk" && flutter test --no-pub)
  else
    echo "[shift-left] flutter not found on PATH; skipping flutter_adk tests."
  fi
fi

echo "=== Shift-Left Check (${MODE}) PASSED ==="
