# ADK Go Daily Change Report

- Date (UTC): 2026-12-16
- Source: `google/adk-go`
- Latest SHA: `ad02f1a78a382733d4847f20a130cbbdc0bb1e5f`
- Previous SHA: `7587ce36f95e18a95b4de4e065fcf728daa70d2a`

## Summary

- New commits: 7

## Commits

- [ad02f1a](https://github.com/google/adk-go/commit/ad02f1a78a382733d4847f20a130cbbdc0bb1e5f) fix(memory): keep combining marks in in-memory search words (#2922) (Gangavarapu Vivek, 2026-12-16)
- [2163498](https://github.com/google/adk-go/commit/2163498b80d35af108d63646a0229336670b8453) chore(main): release 2.10.0 (#2741) (ADK Go Bot, 2026-12-15)
- [633a856](https://github.com/google/adk-go/commit/633a8563a7d7ab935909cf0168dc571c177edc99) fix(session/firestore): decode adk-python times the way Python rounds them (#2974) (João Westerberg, 2026-12-15)
- [5981e14](https://github.com/google/adk-go/commit/5981e1498c3fa2dc2dc7c2a9dd117e45dea1b4a4) fix(adkrest): validate artifact load and delete requests before calling service (#2967) (Karthik Thota, 2026-12-15)
- [c03dc7b](https://github.com/google/adk-go/commit/c03dc7bdaf7671fe74902c547a6afd72379f73b8) feat(artifact): add path layout package for fileartifact (#2961) (Artsiom Shut, 2026-12-15)
- [0ba99e9](https://github.com/google/adk-go/commit/0ba99e9161d711f4b852ab3ea7cfa87d0878e267) feat(session/firestore): read event_data maps written by adk-python 2.13 and earlier (#2818) (Alisson Rosa, 2026-12-15)
- [d7798ec](https://github.com/google/adk-go/commit/d7798ec10a00481b745141bc8b07dce470e08203) test(agentanalytics): run TestResolveUploads_BatchLevelUploadTimeout under synctest (#2762) (Haiyuan Cao, 2026-12-15)

## Changed Files

- `M	.github/.release-please-manifest.json`
- `M	CHANGELOG.md`
- `A	artifact/fileartifact/internal/layout/layout.go`
- `A	artifact/fileartifact/internal/layout/layout_test.go`
- `M	internal/version/version.go`
- `M	memory/inmemory.go`
- `M	memory/inmemory_search_test.go`
- `M	plugin/agentanalytics/gcs_offloader_test.go`
- `M	server/adkrest/controllers/artifacts.go`
- `M	server/adkrest/controllers/artifacts_test.go`
- `M	session/firestore/doc.go`
- `M	session/firestore/service.go`
- `M	session/firestore/service_test.go`
- `M	session/firestore/session_test.go`
