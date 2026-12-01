# Neko Cloud Shared Core (`shared/`)

Single source of truth for the wire contract, business rules, and cross-platform conformance fixtures shared by **Android (Kotlin)**, **Apple (Swift)**, **Windows (Rust)**, **Linux (Rust)**, **Web (ES Module / TypeScript)**, and **Server (`nekod`, Go)**.

## Architecture & Anti-Smell Principles

1. **100% Native UI & OS Integration** — Each platform keeps its native UI (Jetpack Compose, SwiftUI, WinUI 3, GTK 4 + libadwaita, Web DOM) and native network/media stack (OkHttp + Coil3/Media3, URLSession + PhotoKit, ureq + Cloud Files API, ureq + GStreamer, `fetch`). No duplicate network stacks or thin FFI wrappers.
2. **Single Source of Truth (`contract.json`)** — All shared DTOs, REST paths (`ApiPaths`), and rule constants (`NekoRules`) are defined once in [contract.json](contract.json).
3. **Zero-Dependency Native Codegen (`gen.mjs`)** — Generates clean, single-file, idiomatic native code for each platform:
   - Android: `android/app/src/main/java/cloud/neko/app/NekoCore.kt`
   - Apple: `apple/NekoCloud/NekoCore.swift`
   - Windows: `windows/src/neko_core.rs`
   - Linux: `linux/src/neko_core.rs`
   - Web: `shared/web/contract.js` + `shared/web/contract.d.ts` (re-exported by `shared/web/neko-core.js` along with `NekoClient`, `Marks`, `Feed`, `geo`, and `justifyRows`)
4. **Cross-Platform Golden Conformance Tests (`fixtures.json`)** — Go (`server/contract_test.go`), Rust (`windows/src/api.rs`, `linux/src/api.rs`), Kotlin (`android/.../NekoCoreTest.kt`), and Web (`shared/web/neko-core.test.mjs`) all verify identical behavior against [fixtures.json](fixtures.json).
5. **Ready for Phase 2** — When Neko Cloud adds a server Change Feed + local SQLite offline sync engine / E2EE, that heavy stateful engine can live cleanly in a Rust `core/` crate without throwing away this contract layer.

## Commands

```powershell
# Regenerate all platform core files after editing shared/contract.json
node shared/gen.mjs

# Drift check (for CI / pre-commit)
node shared/gen.mjs --check

# Run all conformance tests
node --test shared/web/neko-core.test.mjs
cd server; go test ./...
cd windows; cargo test
cd linux; cargo test
cd android; .\gradlew.bat testDebugUnitTest
```
