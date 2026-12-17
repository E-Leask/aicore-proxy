# AICore Proxy

An Android HTTP proxy app specification that bridges **Android's Linux Terminal (AVF Debian VM)** to on-device **Gemini Nano** running on the Tensor TPU/NPU via **Android AICore** and the **ML Kit GenAI APIs**.

> **Status:** Specification & Architecture (`SPEC.md`) — Android app implementation coming next.

---

## Why This Exists

Processes running inside Android's AVF Debian VM cannot directly bind to Android's system-level **AICore** service or access the device's TPU for Gemini Nano inference. **AICore Proxy** runs an embedded local HTTP JSON server on the Android host and routes VM requests to the appropriate ML Kit GenAI client.

Because AICore does not allow side-loading custom LoRA files, task-specific LoRA behavior is selected by routing HTTP endpoints to Google's built-in ML Kit GenAI task APIs alongside the base Prompt API:

| Endpoint | ML Kit GenAI Client | Model / LoRA Adapter |
| :--- | :--- | :--- |
| `POST /generate` | `Generation.getClient()` | Gemini Nano base model (custom prompts, optional image) |
| `POST /summarize` | `Summarization.getClient(options)` | Summarization LoRA (1–3 bullets for articles or chats) |
| `POST /proofread` | `Proofreading.getClient(options)` | Proofreading LoRA (grammar & spelling fixes) |
| `POST /rewrite` | `Rewriting.getClient(options)` | Rewriting LoRA (style/tone presets) |
| `POST /describe` | `ImageDescription.getClient(options)` | Image Description LoRA (short alt-text for images) |
| `GET /status` | All clients | Live `FeatureStatus` per adapter + foreground state |

---

## Calling From the Debian VM

Discover the Android host IP from inside the Linux Terminal VM and call an endpoint:

```bash
HOST_IP=$(ip route | awk '/default/ {print $3; exit}')

# Check server & adapter status
curl http://$HOST_IP:8080/status

# Run the Summarization LoRA adapter (article > 400 chars)
curl -X POST http://$HOST_IP:8080/summarize \
  -H "Content-Type: application/json" \
  -d '{"text": "Your long article text here (over 400 characters)..."}'

# Run a custom prompt on the base Gemini Nano model
curl -X POST http://$HOST_IP:8080/generate \
  -H "Content-Type: application/json" \
  -d '{"prompt": "Explain what Android AICore does in one sentence."}'
```

---

## Key Caveats

- **Foreground requirement:** Android AICore restricts inference to the active foreground app (`BACKGROUND_USE_BLOCKED`). Keep **AICore Proxy** in the foreground (e.g., via split-screen with Linux Terminal, or with **Keep Screen On** enabled while SSH'd into the VM).
- **No prompt overrides on task APIs:** Task-specific APIs lock in their own prompt templates and LoRA weights; only their `Options` builder fields are configurable.
- **No custom LoRA weights:** AICore cannot load custom `.safetensors` / LoRA files. For custom adapters or models, use **MediaPipe / LiteRT-LM** in the Android app or **`llama.cpp`** directly in the Debian VM.

---

## Building & Installing (GitHub Actions CI)

APK builds and unit tests run automatically in **GitHub Actions** ([.github/workflows/android-ci.yml](.github/workflows/android-ci.yml)):

- Runs `./gradlew testDebugUnitTest` and `./gradlew assembleDebug` on `ubuntu-latest` (JDK 17)
- Stamps the short Git SHA into `versionName` and signs `main` debug builds with a persistent PKCS12 keystore from GitHub Secrets (`DEBUG_KEYSTORE_BASE64`, `DEBUG_KEYSTORE_PASSWORD`, `DEBUG_KEY_ALIAS`) when configured
- Uploads the built APK as the `AICoreProxy-debug-apk` artifact

Once built, install the latest passing CI APK directly onto the Android host over Wireless Debugging using `gh` and `adb`:

```bash
# If already connected via adb:
./scripts/install-latest.sh --launch

# Or connect wirelessly and install in one step:
./scripts/install-latest.sh --connect <PHONE_IP>:<ADB_PORT> --launch
```

---

## Documentation

- [SPEC.md](SPEC.md) — Full functional and technical specification (dependencies, HTTP JSON schemas, client lifecycle & `.close()` pooling, AICore foreground constraints, UI design, GitHub Actions CI/signing, and verification plan)
- [docs/original-notes.md](docs/original-notes.md) — Original Gemini design conversation notes
