# AICore Proxy — Functional & Technical Specification

> **Package:** `com.aicoreproxy`  
> **Platform:** Android 14+ recommended (`minSdk = 26`, `targetSdk = 35`, `compileSdk = 35`; requires an AICore / Gemini Nano–capable device such as Pixel 9+)  
> **Stack:** Kotlin, Jetpack Compose (Material 3), Ktor CIO Embedded HTTP Server, `kotlinx-serialization-json`, `kotlinx-coroutines-guava`, ML Kit GenAI APIs (`genai-prompt`, `genai-summarization`, `genai-proofreading`, `genai-rewriting`, `genai-image-description`)

---

## 1. Purpose & Scope

**AICore Proxy** is a lightweight Android application that exposes on-device **Gemini Nano** inference—running on the device's TPU/NPU via Android's system-level **AICore** service—over a local HTTP JSON API so processes running inside Android's **Linux Terminal (AVF Debian VM)** can invoke on-device AI without needing direct Binder or TPU passthrough inside the VM.

Because AICore does not allow loading custom, user-supplied LoRA adapter files, AICore Proxy exposes multiple on-device capabilities by routing HTTP requests to Google's **ML Kit GenAI** clients:
- The **Prompt API** (`Generation.getClient()`) for direct access to the shared Gemini Nano base model with custom prompts.
- The **Task-Specific GenAI APIs** (`Summarization`, `Proofreading`, `Rewriting`, `ImageDescription`), each backed by its own fixed, pre-tuned LoRA adapter managed by AICore.

### Non-Goals
- **No custom LoRA / `.safetensors` loading:** AICore does not expose an API to side-load arbitrary model weights or LoRA files. Workloads requiring custom fine-tunes should run outside AICore (e.g., MediaPipe / LiteRT-LM in Android or `llama.cpp` inside the Debian VM).
- **No public internet exposure:** The HTTP server is strictly intended for local host-to-VM communication over the AVF virtual network bridge (and optionally LAN with Bearer token auth).

---

## 2. System Architecture

```text
┌──────────────────────────────────────────────────────────┐
│  Android Linux Terminal (AVF Debian VM)                  │
│  curl / Python / CLI tools                               │
│    └─► HTTP POST http://<HOST_GATEWAY_IP>:8080/<route>   │
└──────────────────────────┬───────────────────────────────┘
                           │ Virtual Ethernet / Host Bridge
                           ▼
┌──────────────────────────────────────────────────────────┐
│  Android Host — AICore Proxy App (Foreground Activity)   │
│                                                          │
│  Ktor CIO Embedded HTTP Server (:8080)                   │
│    ├─► Optional Bearer Auth Middleware                   │
│    ├─► Serialized Inference Gate (Mutex)                 │
│    └─► Task Router                                       │
│          ├── /generate  ─► Generation.getClient()        │
│          ├── /summarize ─► Summarization.getClient(opts) │
│          ├── /proofread ─► Proofreading.getClient(opts)  │
│          ├── /rewrite   ─► Rewriting.getClient(opts)     │
│          └── /describe  ─► ImageDescription.getClient()  │
└──────────────────────────┬───────────────────────────────┘
                           │ Android Binder IPC
                           ▼
┌──────────────────────────────────────────────────────────┐
│  Android System Service: AICore                          │
│    ├─► Shared Gemini Nano Base Model                     │
│    ├─► Task LoRA Adapters (downloaded independently)     │
│    └─► On-Device Tensor TPU / NPU Execution              │
└──────────────────────────────────────────────────────────┘
```

---

## 3. Dependencies

In `app/build.gradle.kts`, include the ML Kit GenAI clients, Guava-to-coroutines bridging for `ListenableFuture.await()`, and the embedded Ktor HTTP server:

```kotlin
dependencies {
    // Base model (custom prompts, no task-specific LoRA)
    implementation("com.google.mlkit:genai-prompt:1.0.0-beta5")

    // Task-specific APIs (each backed by its own fine-tuned LoRA adapter)
    implementation("com.google.mlkit:genai-summarization:1.0.0-beta1")
    implementation("com.google.mlkit:genai-proofreading:1.0.0-beta1")
    implementation("com.google.mlkit:genai-rewriting:1.0.0-beta1")
    implementation("com.google.mlkit:genai-image-description:1.0.0-beta1")

    // Coroutine .await() bridge for Guava ListenableFuture returned by Task APIs
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.11.0")

    // Embedded HTTP server & JSON serialization
    implementation("io.ktor:ktor-server-core:3.0.3")
    implementation("io.ktor:ktor-server-cio:3.0.3")
    implementation("io.ktor:ktor-server-content-negotiation:3.0.3")
    implementation("io.ktor:ktor-serialization-kotlinx-json:3.0.3")
}
```

> **Note:** Check the [ML Kit GenAI release notes](https://developers.google.com/ml-kit/genai) and bump versions if Gradle reports newer stable/beta releases (for example, `genai-prompt` moving to `1.0.0`+).

### Required Android Manifest Permissions
- `android.permission.INTERNET` — required to bind the local Ktor HTTP server socket.
- `android.permission.ACCESS_NETWORK_STATE` — used to display active host/bridge IP addresses in the UI.

---

## 4. HTTP API Specification

All JSON endpoints use `Content-Type: application/json; charset=utf-8`.
When Bearer authentication is enabled in settings, all routes except `GET /health` require `Authorization: Bearer <token>`.

### 4.1 Route Overview

| Method & Route | ML Kit Client | Built-in LoRA / Model Behavior |
| :--- | :--- | :--- |
| `GET /health` | — | Liveness check + foreground/background status |
| `GET /status` | All clients | Reports live `FeatureStatus` (`AVAILABLE`, `DOWNLOADABLE`, `DOWNLOADING`, `UNAVAILABLE`) for the base model and every task adapter |
| `POST /models/download` | Selected client | Triggers AICore download for a specific feature (`prompt`, `summarize`, `proofread`, `rewrite`, `describe`) |
| `POST /generate` | `Generation.getClient()` | Direct Gemini Nano base model access; no task LoRA, full custom prompt control (text + optional image) |
| `POST /summarize` | `Summarization.getClient(options)` | Fine-tuned LoRA for 1–3 bullet summaries of articles or conversations |
| `POST /proofread` | `Proofreading.getClient(options)` | Fine-tuned LoRA for grammar and spelling correction in short text |
| `POST /rewrite` | `Rewriting.getClient(options)` | Fine-tuned LoRA for rewording text into predefined styles (e.g., formal, friendly, shorter) |
| `POST /describe` | `ImageDescription.getClient(options)` | Fine-tuned LoRA for short image descriptions / alt-text |
| `POST /infer` *(Optional unified route)* | Dispatches by `"task"` field | Accepts `"task": "generate" \| "summarize" \| "proofread" \| "rewrite" \| "describe"` and delegates to the matching handler |

---

### 4.2 Health & Model Status

#### `GET /health`
```json
{
  "ok": true,
  "appInForeground": true,
  "busy": false,
  "port": 8080
}
```

#### `GET /status`
```json
{
  "appInForeground": true,
  "features": {
    "prompt": "AVAILABLE",
    "summarize": "DOWNLOADABLE",
    "proofread": "AVAILABLE",
    "rewrite": "DOWNLOADABLE",
    "describe": "UNAVAILABLE"
  }
}
```

#### `POST /models/download`
Request:
```json
{
  "feature": "summarize"
}
```
Response (`200 OK` when finished, or `202 Accepted` if asynchronous download started):
```json
{
  "feature": "summarize",
  "status": "AVAILABLE",
  "bytesDownloaded": 14820352
}
```

---

### 4.3 `POST /generate` — Base Model (Prompt API)

Provides direct access to Gemini Nano via `Generation.getClient()`.

**Request Body:**
```json
{
  "prompt": "Explain Android AICore in two concise sentences.",
  "imageBase64": null,
  "temperature": 0.2,
  "topK": 16,
  "maxOutputTokens": 256,
  "autoDownload": true
}
```

| Field | Type | Required | Default | Notes |
| :--- | :--- | :--- | :--- | :--- |
| `prompt` | `string` | Yes | — | Custom user prompt text |
| `imageBase64` | `string?` | No | `null` | Optional base64-encoded PNG/JPEG decoded to `Bitmap` (`ImagePart`) for multimodal prompting |
| `temperature` | `float?` | No | SDK default | Sampling temperature |
| `topK` | `int?` | No | SDK default | Top-K token sampling |
| `maxOutputTokens` | `int?` | No | SDK default | Upper bound on generated tokens |
| `autoDownload` | `boolean` | No | `true` | If `FeatureStatus.DOWNLOADABLE`, download before generating |

**Response Body (`200 OK`):**
```json
{
  "task": "generate",
  "text": "Android AICore is a system service that manages and runs on-device foundation models like Gemini Nano...",
  "latencyMs": 412
}
```

---

### 4.4 `POST /summarize` — Summarization LoRA

Backed by `Summarization.getClient(SummarizerOptions)`.

**Request Body:**
```json
{
  "text": "Your long article text here (over 400 characters)...",
  "inputType": "ARTICLE",
  "outputType": "THREE_BULLETS",
  "language": "ENGLISH",
  "autoTruncate": true,
  "autoDownload": true
}
```

| Field | Type | Required | Default | Allowed Values |
| :--- | :--- | :--- | :--- | :--- |
| `text` | `string` | Yes | — | Best results for inputs >400 characters and under ~3,000 words |
| `inputType` | `string` | No | `"ARTICLE"` | `"ARTICLE"`, `"CONVERSATION"` |
| `outputType` | `string` | No | `"THREE_BULLETS"` | `"ONE_BULLET"`, `"TWO_BULLETS"`, `"THREE_BULLETS"` |
| `language` | `string` | No | `"ENGLISH"` | Supported `SummarizerOptions.Language` values |
| `autoTruncate` | `boolean` | No | `true` | Maps to `.setLongInputAutoTruncationEnabled(...)` |
| `autoDownload` | `boolean` | No | `true` | Auto-downloads the Summarization LoRA adapter if `DOWNLOADABLE` |

**Response Body (`200 OK`):**
```json
{
  "task": "summarize",
  "summary": "* Bullet one...\n* Bullet two...\n* Bullet three...",
  "latencyMs": 530
}
```

---

### 4.5 `POST /proofread` — Proofreading LoRA

Backed by `Proofreading.getClient(ProofreaderOptions)`.

**Request Body:**
```json
{
  "text": "The praject is compleet but needs too be reviewd.",
  "inputType": "KEYBOARD",
  "language": "ENGLISH",
  "autoDownload": true
}
```

| Field | Type | Required | Default | Allowed Values |
| :--- | :--- | :--- | :--- | :--- |
| `text` | `string` | Yes | — | Short text to proofread |
| `inputType` | `string` | No | `"KEYBOARD"` | `"KEYBOARD"`, `"VOICE"` |
| `language` | `string` | No | `"ENGLISH"` | Supported `ProofreaderOptions.Language` values |
| `autoDownload` | `boolean` | No | `true` | Auto-downloads the Proofreading LoRA adapter if `DOWNLOADABLE` |

**Response Body (`200 OK`):**
```json
{
  "task": "proofread",
  "results": [
    "The project is complete, but it needs to be reviewed."
  ],
  "latencyMs": 285
}
```

---

### 4.6 `POST /rewrite` — Rewriting LoRA

Backed by `Rewriting.getClient(RewriterOptions)`.

**Request Body:**
```json
{
  "text": "Hey can you look at this later?",
  "outputType": "PROFESSIONAL",
  "language": "ENGLISH",
  "autoDownload": true
}
```

| Field | Type | Required | Default | Allowed Values |
| :--- | :--- | :--- | :--- | :--- |
| `text` | `string` | Yes | — | Short text to restyle |
| `outputType` | `string` | No | `"REPHRASE"` | `"ELABORATE"`, `"EMOJIFY"`, `"SHORTEN"`, `"FRIENDLY"`, `"PROFESSIONAL"`, `"REPHRASE"` |
| `language` | `string` | No | `"ENGLISH"` | Supported `RewriterOptions.Language` values |
| `autoDownload` | `boolean` | No | `true` | Auto-downloads the Rewriting LoRA adapter if `DOWNLOADABLE` |

**Response Body (`200 OK`):**
```json
{
  "task": "rewrite",
  "results": [
    "Could you please review this at your earliest convenience?"
  ],
  "latencyMs": 310
}
```

---

### 4.7 `POST /describe` — Image Description LoRA

Backed by `ImageDescription.getClient(ImageDescriberOptions)`.

Accepts either:
- `application/json` with `{"imageBase64": "<base64-png-or-jpeg>", "autoDownload": true}`
- `multipart/form-data` with a binary `image` file part

The server decodes the payload with `BitmapFactory.decodeByteArray(...)` (returning `400 Bad Request` on invalid image data) and passes the `Bitmap` into `ImageDescriptionRequest`.

**Response Body (`200 OK`):**
```json
{
  "task": "describe",
  "description": "A person holding a coffee mug next to a laptop on a wooden desk.",
  "latencyMs": 640
}
```

---

### 4.8 Error Response Contract

All failures return a consistent JSON error envelope:

```json
{
  "error": {
    "code": "BACKGROUND_USE_BLOCKED",
    "message": "AICore rejected inference because AICore Proxy is not in the foreground. Bring the app to the foreground (or use split-screen) and retry.",
    "mlkitErrorCode": 30
  }
}
```

| Condition | HTTP Status | Error `code` |
| :--- | :--- | :--- |
| Missing/invalid JSON fields or corrupt image | `400 Bad Request` | `INVALID_REQUEST` |
| Missing/invalid Bearer token (when auth enabled) | `401 Unauthorized` | `UNAUTHORIZED` |
| Device or adapter `FeatureStatus.UNAVAILABLE` | `501 Not Implemented` | `FEATURE_UNAVAILABLE` |
| Adapter `DOWNLOADABLE` and `autoDownload == false` | `409 Conflict` | `MODEL_DOWNLOAD_REQUIRED` |
| `GenAiException.ErrorCode.BACKGROUND_USE_BLOCKED` | `503 Service Unavailable` | `BACKGROUND_USE_BLOCKED` |
| `GenAiException.ErrorCode.BUSY` or request mutex timeout | `429 Too Many Requests` | `AICORE_BUSY` |
| Input exceeds token / character limits | `413 Payload Too Large` | `REQUEST_TOO_LARGE` |
| Unhandled inference exception | `500 Internal Server Error` | `INFERENCE_FAILED` |

---

## 5. Client Lifecycle, Caching & Download Management

### 5.1 Independent Per-Adapter Downloads
Each ML Kit GenAI task API checks and downloads its own LoRA adapter independently from the shared Gemini Nano base model. Even when `Generation.getClient()` reports `FeatureStatus.AVAILABLE`, a task client such as `Summarization` may initially return `FeatureStatus.DOWNLOADABLE` until its small LoRA adapter finishes downloading.

Standard request execution flow for task clients:
```kotlin
val summarizerOptions = SummarizerOptions.builder(context)
    .setInputType(SummarizerOptions.InputType.ARTICLE)
    .setOutputType(SummarizerOptions.OutputType.THREE_BULLETS)
    .setLanguage(SummarizerOptions.Language.ENGLISH)
    .setLongInputAutoTruncationEnabled(true)
    .build()

val summarizer = Summarization.getClient(summarizerOptions)

val status = summarizer.checkFeatureStatus().await()
when (status) {
    FeatureStatus.AVAILABLE -> Unit
    FeatureStatus.DOWNLOADABLE -> {
        // Trigger download and await completion (or return 409 if autoDownload == false)
        summarizer.downloadFeature(downloadCallback).await()
    }
    FeatureStatus.DOWNLOADING -> {
        // Wait for active download or return 202 / 503
    }
    FeatureStatus.UNAVAILABLE -> error("Summarization is unavailable on this device")
}
```

### 5.2 Client Pool & Mandatory `.close()`
- Maintain a small bounded client manager (`GenAiClientRegistry`) keyed by `(taskType, optionsKey)` so repeated requests with identical options reuse the warmed client without re-initializing Binder sessions on every HTTP call.
- Evict least-recently-used clients if the cache exceeds a small cap (e.g., 6 clients), calling `.close()` on every evicted client.
- **Always call `.close()`** on every active ML Kit client (Prompt and Task clients) when the server stops or the owning `ViewModel` / `Service` / `Activity` is destroyed.

### 5.3 Concurrency Control
AICore runs on a single shared on-device TPU/NPU and will return `BUSY` under concurrent generation calls. Guard all inference invocations with a single Kotlin `Mutex` (with configurable queue timeout, e.g., 30 seconds) so concurrent requests from the Debian VM queue cleanly rather than failing immediately.

---

## 6. Android OS Constraints & VM Networking

### 6.1 Critical Constraint: AICore Foreground Execution Requirement
Android's **AICore** enforces that on-device GenAI inference is only permitted when the calling app is the **active foreground application**.
- A standard `ForegroundService` (with a persistent notification) **does not bypass** this restriction if the app's UI is not visible—AICore throws `GenAiException.ErrorCode.BACKGROUND_USE_BLOCKED`.
- `checkStatus()` / `checkFeatureStatus()` may succeed in the background, but actual inference calls will be blocked.

**Required App Mitigations:**
1. **Track foreground state** via `ProcessLifecycleOwner` / `Activity.onResume()` & `onPause()` and expose `appInForeground` in `GET /health` and `GET /status`.
2. **Keep-screen-on toggle** (`FLAG_KEEP_SCREEN_ON`) in the main Activity so the app remains active while serving a batch of requests from the VM (e.g., when SSH'd into the Debian VM from a laptop, or running automated scripts).
3. **Multi-window / split-screen support** (`android:resizeableActivity="true"`) so the user can keep **AICore Proxy** visible in one pane while interacting with **Linux Terminal** in the other pane on the phone.
4. **Explicit error surfacing:** Catch `BACKGROUND_USE_BLOCKED` and return HTTP `503` with actionable instructions rather than a generic `500`.

### 6.2 VM-to-Host Networking (AVF Debian Linux Terminal)
- The Ktor CIO server binds to `0.0.0.0:8080` by default (configurable port; optional toggle to restrict to non-Wi-Fi / bridge interfaces or enforce a Bearer token).
- Inside the Android Linux Terminal Debian VM, the Android host is typically reachable via the VM's default gateway IP:
  ```bash
  HOST_IP=$(ip route | awk '/default/ {print $3; exit}')
  curl http://$HOST_IP:8080/health
  ```
- **Security:** Because binding to `0.0.0.0` can also be reachable on a shared Wi-Fi network, the app should support an optional auto-generated **Bearer API token** (enabled by default, toggleable for local testing) stored in `SharedPreferences` / `DataStore`.

---

## 7. Android UI Specification

A single-screen **Jetpack Compose (Material 3)** dashboard designed for minimal friction in full-screen or split-screen mode:

1. **Server Control Card**
   - Status indicator (`Running` / `Stopped`), Start/Stop switch, listening port (`8080`), detected host IP(s), and a one-tap **Copy `curl` Command** button.
   - Live **Foreground Status Pill** (`Foreground Active — AICore Ready` vs. `Backgrounded — Inference Blocked`) and a **Keep Screen On** switch.
2. **Adapters & Models Section**
   - Five compact status rows: **Base Prompt**, **Summarization**, **Proofreading**, **Rewriting**, and **Image Description**.
   - Each row displays its live `FeatureStatus` badge (`AVAILABLE`, `DOWNLOADABLE`, `DOWNLOADING` with progress, `UNAVAILABLE`) and a **Download** button when `DOWNLOADABLE`, plus a global **Refresh Status** action.
3. **Security & Settings Row**
   - Toggle **Require Bearer Token**, view/copy/regenerate token, and edit listening port.
4. **Live Request Log**
   - Scrollable ring buffer (last 50 requests) showing timestamp, HTTP route, HTTP status code, latency (`ms`), and any error code (`BACKGROUND_USE_BLOCKED`, `BUSY`, etc.).

---

## 8. Important Caveats & Limitations

1. **No prompt override on task APIs:** Task-specific ML Kit GenAI APIs (`Summarization`, `Proofreading`, `Rewriting`, `ImageDescription`) lock in their internal prompt templates and LoRA weights. Callers can only adjust exposed builder options (such as `ARTICLE` vs. `CONVERSATION` or output bullet count for `Summarization`). Use `POST /generate` whenever custom prompting is required.
2. **No custom LoRA adapters in AICore:** AICore does not provide any mechanism to side-load user-supplied `.safetensors` or LoRA weight files. If custom fine-tuned adapters or arbitrary open-weight models are needed, run them outside AICore via **MediaPipe / LiteRT-LM** inside the Android app or **`llama.cpp`** inside the Debian VM.
3. **Input size limits:** Each task API has tailored input-length expectations (e.g., `Summarization` expects >400 characters and under ~3,000 words with auto-truncation enabled; `Proofreading` and `Rewriting` are tuned for short text).
4. **Device eligibility:** Requires a device with AICore and Gemini Nano support; unsupported devices will report `FeatureStatus.UNAVAILABLE` across endpoints.

---

## 9. Build, Testing, GitHub Actions CI & Deployment

Because development and testing happen from inside the Android Linux Terminal (AVF `aarch64` Debian VM) without a local Android SDK toolchain, **all APK builds and unit tests are executed in GitHub Actions**, modeled after `E-Leask/desk-touchpad`.

### 9.1 Gradle Versioning & Debug Keystore Signing (`app/build.gradle.kts`)
- **Commit-stamped `versionName`:** Resolve the short Git SHA at Gradle configuration time (`git rev-parse --short HEAD`, falling back to `"dev"`) and expose it in both `versionName = "0.1.0-$gitShortSha"` and `BuildConfig.GIT_SHA` (displayed in the app UI).
- **Persistent CI debug signing:** Configure `signingConfigs.getByName("debug")` to read optional `DEBUG_KEYSTORE_PATH`, `DEBUG_KEYSTORE_PASSWORD`, and `DEBUG_KEY_ALIAS` environment variables (PKCS12 keystore). When present on `main` CI builds, the APK is signed with the persistent key so wireless `adb install -r` upgrades preserve app data and settings (including the Bearer API token). Fork PRs and local builds automatically fall back to AGP's default debug keystore.
- **Toolchain:** JDK 17 (`temurin`), Android `compileSdk = 35`, `targetSdk = 35`, `minSdk = 26`, Gradle wrapper (`./gradlew`).

### 9.2 Unit Test Suites (`./gradlew testDebugUnitTest`)
Keep core routing, request validation, options mapping, and client-pool eviction logic decoupled from Android runtime classes so they run fast on the JVM in CI:
- `RequestValidationTest` — Verifies JSON deserialization, defaults, enum parsing, Bearer token auth middleware, and `400`/`401` responses via Ktor `testApplication`.
- `ErrorMappingTest` — Verifies mapping of `FeatureStatus` (`UNAVAILABLE`, `DOWNLOADABLE`) and `GenAiException.ErrorCode` (`BACKGROUND_USE_BLOCKED` → `503`, `BUSY` → `429`, `REQUEST_TOO_LARGE` → `413`) to the error JSON envelope.
- `ClientRegistryTest` — Verifies client caching by options key, LRU eviction, and guaranteed `.close()` invocation on eviction and shutdown.

### 9.3 GitHub Actions Workflow (`.github/workflows/android-ci.yml`)
- Runs on `ubuntu-latest` for pushes and pull requests to `main` touching Android/Gradle sources, plus manual `workflow_dispatch`.
- Steps:
  1. Checkout repository (`actions/checkout@v4`).
  2. Set up JDK 17 (`actions/setup-java@v5`, `temurin`) and Gradle (`gradle/actions/setup-gradle@v4`).
  3. Run JVM unit tests: `./gradlew testDebugUnitTest --stacktrace`.
  4. Decode persistent PKCS12 debug keystore from `secrets.DEBUG_KEYSTORE_BASE64` into `${RUNNER_TEMP}/debug.p12` (`chmod 600`) if configured, exporting `DEBUG_KEYSTORE_PATH`.
  5. Build APK: `./gradlew assembleDebug --stacktrace` with `DEBUG_KEYSTORE_PASSWORD` and `DEBUG_KEY_ALIAS`.
  6. Remove `${RUNNER_TEMP}/debug.p12` in an `if: always()` cleanup step.
  7. Upload `app/build/outputs/apk/debug/*.apk` as the `AICoreProxy-debug-apk` workflow artifact (`actions/upload-artifact@v4`).

### 9.4 Wireless Deployment (`scripts/install-latest.sh`)
- Downloads the latest passing `AICoreProxy-debug-apk` artifact via `gh` (with automatic retry on transient network/API errors) and installs it onto the Android host over Wireless Debugging via `adb install -r`.
- Supports `--pair <ip:port>`, `--connect <ip:port>`, `--serial <serial>`, `--run <run-id>`, `--repo <owner/repo>`, and `--launch` (launches `com.aicoreproxy/.MainActivity`).
- Automatically handles `INSTALL_FAILED_UPDATE_INCOMPATIBLE` by uninstalling and reinstalling if the signing key changes.

---

## 10. Verification & Acceptance Plan

| # | Milestone | Command / Check | Expected Outcome |
| :--- | :--- | :--- | :--- |
| **1** | **CI Build & Unit Tests** | Push Android project to `main` (or trigger `Android CI` via `workflow_dispatch`) | `testDebugUnitTest` and `assembleDebug` pass in GitHub Actions with all 5 ML Kit GenAI artifacts and upload `AICoreProxy-debug-apk` |
| **2** | **Wireless Install & Launch** | `./scripts/install-latest.sh --connect <HOST_IP>:<ADB_PORT> --launch` from the Debian VM | Installs the CI-built APK onto the phone and launches `AICoreProxy`, starting Ktor on `:8080` |
| **3** | **Health & Adapter Status** | `curl http://$HOST_IP:8080/status` from the Debian VM | Returns `200 OK` with `appInForeground: true` and per-adapter `FeatureStatus` values |
| **4** | **Summarization Adapter Download & Inference** | `curl -X POST http://$HOST_IP:8080/summarize -H "Content-Type: application/json" -d '{"text": "<article >400 chars, <3000 words>"}'` | Downloads the Summarization LoRA adapter if `DOWNLOADABLE` and returns a strict 3-bullet JSON summary from AICore |
| **5** | **Adapter Routing Verification** | Compare `POST /summarize` vs. `POST /generate` on the same article text | `/summarize` returns strict 1–3 bullet output from the Summarization LoRA; `/generate` returns free-form base-model completion |
| **6** | **Foreground Constraint Handling** | Background the proxy app and send `POST /generate` from the Debian VM | Returns `503 Service Unavailable` with `error.code == "BACKGROUND_USE_BLOCKED"` (not an unhandled crash) |
| **7** | **Resource Cleanup** | Stop the server and close the app | All cached ML Kit clients have `.close()` invoked and port `8080` is released cleanly |
