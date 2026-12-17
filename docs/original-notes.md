# Original Gemini Conversation Notes

The following notes capture the initial Gemini conversation used as the seed for [SPEC.md](../SPEC.md).

---

You cannot load custom, user-supplied LoRA adapter files into AICore from your proxy app. Instead, you configure different LoRA adapters by routing requests to different task-specific ML Kit GenAI clients inside the proxy app—each built-in task API uses its own fixed, pre-tuned LoRA adapter on top of the shared Gemini Nano base model.

### 1. Add the Task-Specific Dependencies

In your proxy app's `build.gradle.kts`, add the ML Kit GenAI client for each task adapter you want to expose alongside the Prompt API (`kotlinx-coroutines-guava` helps convert the task APIs' `ListenableFuture` results with `.await()`):

```kotlin
dependencies {
    // Base model (custom prompts, no task-specific LoRA)
    implementation("com.google.mlkit:genai-prompt:1.0.0-beta5")

    // Task-specific APIs (each backed by its own fine-tuned LoRA adapter)
    implementation("com.google.mlkit:genai-summarization:1.0.0-beta1")
    implementation("com.google.mlkit:genai-proofreading:1.0.0-beta1")
    implementation("com.google.mlkit:genai-rewriting:1.0.0-beta1")
    implementation("com.google.mlkit:genai-image-description:1.0.0-beta1")

    // For .await() on ListenableFuture
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.11.0")
}
```

*(Exact library versions can update over time; check the ML Kit release notes if Gradle flags a newer version.)*

### 2. Map HTTP Endpoints to Each Client

In your proxy app's HTTP server (e.g., Ktor or NanoHTTPD), expose separate routes—or pass a `"task"` field in the JSON body—that dispatch to the corresponding ML Kit client:

| HTTP Route / Task | ML Kit Client | Built-in LoRA Behavior |
|---|---|---|
| `POST /generate` | `Generation.getClient()` | Direct base model access; no task LoRA, full custom prompt control |
| `POST /summarize` | `Summarization.getClient(options)` | Fine-tuned for 1–3 bullet summaries of articles or chats |
| `POST /proofread` | `Proofreading.getClient(options)` | Fine-tuned to fix grammar/spelling in short text |
| `POST /rewrite` | `Rewriting.getClient(options)` | Fine-tuned to reword text into predefined styles (e.g., formal, casual) |
| `POST /describe` | `ImageDescription.getClient(options)` | Fine-tuned for short image descriptions |

**Verification:** Start the proxy app and confirm it builds and initializes without missing-dependency errors.

### 3. Instantiate Clients With Task Options & Handle Downloads

Each task API is configured through its options builder before calling `getClient(options)`. For example, to wire up the Summarization LoRA adapter inside your request handler:

```kotlin
val summarizerOptions = SummarizerOptions.builder(context)
    .setInputType(SummarizerOptions.InputType.ARTICLE)
    .setOutputType(SummarizerOptions.OutputType.THREE_BULLETS)
    .setLanguage(SummarizerOptions.Language.ENGLISH)
    .setLongInputAutoTruncationEnabled(true)
    .build()

val summarizer = Summarization.getClient(summarizerOptions)

// Check status for this specific adapter feature before inference
val status = summarizer.checkFeatureStatus().await()
if (status == FeatureStatus.DOWNLOADABLE) {
    summarizer.downloadFeature(downloadCallback).await()
}
```

Note that each task API checks and downloads its own LoRA adapter feature independently—so even if `Generation.getClient()` reports `AVAILABLE`, calling `summarizer.checkFeatureStatus()` for the first time may still return `DOWNLOADABLE` until that small adapter finishes downloading.

Always call `.close()` on each client you create when your ViewModel, Service, or Activity is destroyed.

**Verification:** Call `POST /summarize` from the Debian VM with an article longer than 400 characters (under ~3,000 words). You should get a 3-bullet JSON response back from AICore.

### 4. Calling From the Debian VM

With the routes wired up, your Debian script simply selects the endpoint for the adapter it wants:

```bash
curl -X POST http://<HOST_IP>:8080/summarize \
  -H "Content-Type: application/json" \
  -d '{"text": "Your long article text here (over 400 characters)..."}'
```

**Verification:** Compare the output format of `POST /summarize` (strict 1–3 bullets) with `POST /generate` (free-form completion) to confirm requests are routed to the right adapter.

### Important Caveat: Fixed Prompts & Custom Adapters

- **No prompt override on task APIs:** Task-specific APIs lock in their own prompt templates and LoRA weights. You can only tweak the builder options (like `ARTICLE` vs. `CONVERSATION` or output bullet count for Summarization).
- **If you need custom LoRAs:** Because AICore does not expose an API to side-load your own `.safetensors` or LoRA weight files, you must run them outside AICore using a runtime like MediaPipe / LiteRT-LM in the proxy app (or `llama.cpp` inside Debian).
