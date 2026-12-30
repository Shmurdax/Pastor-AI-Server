# Future fixes

This file stores ideas for later work. Nothing listed here is implemented yet.

These notes describe **Shmurdax/Pastor-AI-Server**. They are not about the older `GavWrecker/Pastor-AI-Server` fork.

Checked against:

- `development` at `e466a0d` (this branch; all new work starts here)
- `master` at `a7e65a0` (production pin)
- live `don-nordin-prd`, which was running that `master` commit

`development` and `master` have diverged. The open ideas below were true on both branches unless a note says otherwise.

When a new idea comes up, add it under **Open ideas**. When an idea is finished, move it to **Done** and note the date.

How to recall this list later: ask an agent to read `FUTURE_FIXES.md`.

## Open ideas

### 1. Standardize names to the product name

- **Status:** open, not started
- **Added:** 2026-12-29
- **Area:** whole codebase, frontend and backend
- **Idea:** Standardize naming schemes across the entire codebase so frontend and backend names align with the product name.

**Why this is on the list**

The product people see is **Nordin's AI**. The code still uses several older or leftover names. That makes the project harder to learn and harder to instruct agents about.

**Names currently in use**

| Name | Where it shows up | Role today |
|---|---|---|
| Nordin's AI | Browser title, web manifest, landing text, chat system prompt | User-facing product name |
| Pastor-AI / Pastor-AI-Server | `README.md`, `RUNPOD.md`, `install.sh`, `start.sh`, GitHub repo | Server / repo name |
| Pastor Don / the Nordins | Chat prompts in `backend/app/core/basic_chat.py` and related files | Ministry identity in answers |
| Sermon Brain / `SermonBrainApp` | Flutter app class and `frontend/test/widget_test.dart` | Older internal name |
| `sermon_brain` | Qdrant collection name in config and ingest scripts | Search collection name |
| `flutter_application_1` | `frontend/pubspec.yaml`, Dart imports, `frontend/README.md` | Flutter starter leftover |
| `christianai` | vLLM served model name and LoRA-era paths | Served model name kept so existing clients do not change |
| `pastor_ai` | Django project package `backend/app/pastor_ai/` | Backend project name |

**What “done” would mean later**

- Choose one public product name.
- Choose matching internal names for the Flutter package, Django project, docs, and scripts.
- Keep technical names that must stay different, such as a served model id or Qdrant collection, only when a rename would break a running service.
- Update leftover starter labels such as `flutter_application_1`.

**Do not do this yet.** This is a saved idea only.

### 2. Update README.md and related docs to match the current codebase

- **Status:** open, not started
- **Added:** 2026-12-29
- **Area:** documentation, especially `README.md`
- **Idea:** Update `README.md` to the actual LLM being used and everything else that is new or changed in the codebase.

**Why this is on the list**

The root README is the first file a person or agent reads. Several docs still describe the older Qwen + LoRA stack. The install scripts and the live server no longer use that stack.

**What the current code and live server actually use**

`install.sh`, `start.sh`, and `config.env.example` now say:

- base model: `cyankiwi/gemma-4-26B-A4B-it-AWQ-4bit`
- served name: `christianai`
- no Qwen base and no LoRA adapter

On `don-nordin-prd`, `config.env` matches that Gemma base and served name. That pod is set to `VLLM_MODE=remote`, and no local vLLM process was running during the check.

**Docs and comments that still name the older models**

| File | What it still says |
|---|---|
| `README.md` | Production LLM is `Qwen/Qwen2.5-14B-Instruct-AWQ` + LoRA `apophaticai/qwen2.5-14b-christianai-v1` |
| `docs/AI_RESPONSE_PIPELINE.md` | Same Qwen base and Christian LoRA |
| `RUNPOD.md` | Serverless endpoint model is still the Qwen 14B id |
| `install.sh` header | Still says the install downloads Qwen + the private LoRA, and that `HF_TOKEN` needs that LoRA |
| `start.sh` line 38 | Early default `VLLM_MODEL` is still `RedHatAI/Meta-Llama-3.1-8B-Instruct-quantized.w4a16` |
| `backend/app/docker-compose.yml` | Still names the Llama 3.1 8B model |
| `backend/app/ingest_qdrant.py` | Comment about “Llama 3.2 3B” |
| `serverless/vllm.env.example` and `serverless/apply_vllm_coldstart.py` | Still describe Qwen2.5-14B AWQ |

**Other README gaps**

The README already covers git channels, install, admin ingest, Vimeo, and a short stack table. A later rewrite should also keep these current:

- user-facing product name **Nordin's AI**
- real login, Google sign-in, subscriptions, and saved chat history
- mock auth and mock prayer, which now default to **off**
- the live production pod name people actually use, if the docs still say `christian-ai-prd` while the running Pastor Don server is `don-nordin-prd`
- leftover docs, especially `frontend/README.md`, which is still the Flutter starter text

**What “done” would mean later**

- `README.md` names the real production LLM and how it is served.
- Related docs stop teaching Qwen + LoRA as the current stack, unless a leftover path still uses them.
- A new reader can tell which setup is current production.

**Do not do this yet.** This is a saved idea only.

### 3. Delete unused files and simplify the codebase

- **Status:** open, not started
- **Added:** 2026-12-29
- **Area:** whole codebase
- **Idea:** Clear out files that are no longer used, including Docker-related files and other unused leftovers, so the codebase is simpler.

**Why this is on the list**

The repo still contains older deploy files and starter leftovers. Those extras make the project harder to learn and easier to misunderstand.

**Important caution before any deletion**

“Older path” is not the same as proven unused. Current RunPod production uses `install.sh`, `start.sh`, `onboot.sh`, and `deploy_update.sh`. A later cleanup must confirm each file is unused before deleting it.

**Likely cleanup candidates to review later**

| Path | Why it is on the review list |
|---|---|
| `backend/app/docker-compose.yml` | Older Docker deploy path; still names the Llama 3.1 8B model |
| `backend/app/Dockerfile` | Used by that Docker path |
| `backend/app/nginx/` | Used by that Docker path |
| `backend/app/DEPLOY_PRODUCTION.md` | Human docs for that Docker path |
| `backend/app/.env.production.example` | Example settings for that Docker path |
| `docker-compose.christianai.yml` | Optional vLLM-only Compose file |
| `frontend/README.md` | Still the Flutter starter README |
| `frontend/android/`, `ios/`, `linux/`, `macos/`, `windows/` | Flutter platform scaffolding; current product is served as web |
| `frontend/pubspec.yaml` entry `scroll_to_index` | Listed as a dependency, but not imported in `frontend/lib/` |
| `backend/app/ingest_qdrant.py` Llama comment | Leftover comment inside a script that is still used |
| Qwen / LoRA serverless leftovers | Review after the README/model docs are corrected; some serverless files may still be in use |

**Do not treat these as unused without a later check**

| Path | Why it may still be needed |
|---|---|
| `install.sh`, `start.sh`, `onboot.sh`, `deploy_update.sh`, `apply-tokens.sh`, `ingest_sermons.sh` | Current RunPod path |
| `backend/app/ingest_qdrant.py` | Still used by ingest |
| `frontend/build/web/` | Generated site that Django serves |
| `frontend/web/` | Browser shell for the Flutter web app |
| `backend/app/pastor_ai/`, `backend/app/core/`, `backend/app/api/` | Live server code |
| `serverless/` | May still be used when chat or Whisper runs on a remote endpoint |

**What “done” would mean later**

- Confirm which files and packages are unused.
- Delete only the confirmed leftovers.
- Keep any older deploy path that is still intentionally supported, or document that it was removed.
- Leave the repo easier to read: current production files stay, unused extras go.

**Do not do this yet.** This is a saved idea only.

### 4. Make Stop fully cancel the in-flight chat answer

- **Status:** open, not started
- **Added:** 2026-12-29
- **Area:** frontend chat, backend chat generation, and saved chat history
- **Idea:** Add a proper Stop that fully closes the client for that answer, and do not leave a stopped or unwanted answer in Django chat history.

**Why this is on the list**

Stop is better than the old spare-client bug, but it still does not fully cancel the server work or keep history consistent.

**What already works**

1. `_submitMessage` creates one `http.Client` and passes that same client into the `/api/chat/` stream.
2. Stop calls `stopStream`, which closes that client and marks the stream cancelled.
3. The screen stops waiting and can show `_Response cancelled by user._` when no reply text had started yet.

**What still happens today**

1. Closing the browser client does not tell Django to stop. `_stream_events` keeps reading model tokens in a background thread.
2. After the full answer is assembled, Django still saves a `ChatMessage` and can mirror that turn into the signed-in user's sidebar history.
3. Stop also calls `_persistChatHistory`, so the cancelled or partial bubble can be saved to the account history.
4. The screen and the saved server history can disagree: the person sees a stopped reply, while Django may still keep the finished answer.

**What “done” would mean later**

- Stop closes the same client that sent that chat request. This part already happens.
- The in-flight server answer does not continue as if the person were still waiting.
- Django history does not keep an answer the person stopped.
- The screen and the saved history stay consistent.

**Do not do this yet.** This is a saved idea only.

### 5. Keep mock login and mock prayer from looking like real success

- **Status:** open, residual risk only
- **Added:** 2026-12-29
- **Area:** frontend auth and prayer form
- **Idea:** Clients should not be told that login or a prayer request succeeded when the real backend work did not happen.

**Why this is still on the list**

On this repo, mock auth and mock prayer are **not** the production default. The leftover risk is that the mock paths still exist and can be turned on at build time.

**What is true now**

- `USE_MOCK_AUTH` defaults to `false` in `frontend/lib/services/auth_service.dart`.
- `USE_MOCK_PRAYER` defaults to `false` in `frontend/lib/services/api_client.dart`.
- The committed web build calls `/api/auth/login/` and does not contain `mock-token`.
- Django has real routes for register, login, Google sign-in, logout, password reset, and prayer requests.
- Live `don-nordin-prd` has real users, profiles, auth tokens, and saved chat history.

**What can still go wrong**

- A build with `--dart-define=USE_MOCK_AUTH=true` still invents a fake token and shows the person as signed in. No Django user is created.
- A build with `--dart-define=USE_MOCK_PRAYER=true` still returns a fake prayer success and does not save the prayer.
- The mock-auth warning still says “Demo mode: auth is mocked until Django endpoints are ready,” even though those endpoints already exist.
- `README.md` still shows optional `--dart-define=USE_MOCK_AUTH=false --dart-define=USE_MOCK_PRAYER=false`, which can make the defaults look reversed.

**What “done” would mean later**

- A public client never sees a success message for login or prayer unless the real backend succeeded.
- Mock mode is either removed, or limited to local development and clearly labeled before the person submits.
- Production builds keep calling the real auth and prayer APIs.

**Do not do this yet.** This is a saved idea only.

## Done

### Real backend accounts and saved chat history

- **Status:** already present on Shmurdax/Pastor-AI-Server
- **Checked:** 2026-12-29
- **Area:** frontend auth, backend auth, and chat history

This was an open idea only because an older fork did not have it. On this repo it is already built:

- Register, login, Google sign-in, logout, and session restore talk to `/api/auth/`.
- A created account is a Django user, with a profile for subscription state.
- `ChatMessage` can be tied to the signed-in user.
- Signed-in users have `/api/chat/history/` and a `UserChatHistory` row.
- Live `don-nordin-prd` had users, profiles, tokens, chat messages, and saved user histories during the read-only check.

No further work is listed here unless a later check finds a real gap.
