# ADK Python Daily Change Report

- Date (UTC): 2026-12-27
- Source: `google/adk-python`
- Latest SHA: `580c24ee4a96436b039dbabd41f403f1719c791d`
- Previous SHA: `229e79b64a74cfabbec5672c37380e4289f97979`

## Summary

- New commits: 3

## Commits

- [580c24ee](https://github.com/google/adk-python/commit/580c24ee4a96436b039dbabd41f403f1719c791d) fix(auth): keep the refresh token when a refresh does not rotate it (wei, 2026-12-27)
- [2fe7a495](https://github.com/google/adk-python/commit/2fe7a495f361342fe1349c1040658164e2170808) fix(auth): defer the OAuth stack until an auth response is stored (Divyansh Kulshrestha, 2026-12-26)
- [a946fefa](https://github.com/google/adk-python/commit/a946fefa483946fe0de7ca02219900f21026bf09) fix(slack): do not post model thoughts as replies (Drakaryz, 2026-12-26)

## Changed Files

- `M	src/google/adk/auth/auth_preprocessor.py`
- `M	src/google/adk/auth/oauth2_credential_util.py`
- `M	src/google/adk/integrations/slack/slack_runner.py`
- `M	tests/unittests/auth/test_oauth2_credential_util.py`
- `M	tests/unittests/integrations/slack/test_slack_runner.py`
- `M	tests/unittests/test_import_loading.py`
