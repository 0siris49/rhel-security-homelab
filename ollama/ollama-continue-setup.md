# Local LLM Lab: Ollama + Continue + RHEL VM Integration

**Environment:** Windows host (RTX 5070, 12GB VRAM, 32GB DDR5) · RHEL 9 VMs on VMware Workstation · Primary model: `qwen3.5:9b`

---

## 0. Architecture at a glance

```
                    WINDOWS HOST (GPU lives here)
   +-------------------------------------------------------+
   |  Ollama service  ->  loads model into RTX 5070 VRAM   |
   |  listening on 11434                                    |
   |        ^                        ^                      |
   |        |                        |                      |
   |   Continue (VS Code)      (0.0.0.0 for remote)         |
   +--------|------------------------|---------------------+
            | localhost              | vmnet8 host IP
            |                        |
      same machine            RHEL 9 VM  ->  curl / ask() / scripts
```

**Key mental model:** Ollama is the *engine*. Everything else — `ollama run`, Claude Code, Continue, curl from the VM — is a *client* that talks to the engine on port 11434. The model only ever loads once into VRAM; all clients share that loaded instance.

**The hard ceiling is VRAM (12GB).** A model must fit as `weights + KV cache (context)`. At Q4, multiply parameters (in billions) by ~0.6 for weights, then add 1–2GB for context. `qwen3.5:9b` ≈ 6.6GB weights, leaving ~5GB for context — comfortable. Confirm any load with `ollama ps` (the `PROCESSOR` column must read `100% GPU`).

---

## Part 1 — Ollama setup on the Windows host

### 1.1 Install
1. Download the Windows installer from **ollama.com/download** and run it.
2. Installing the *latest* build matters — the Claude Code / agentic integrations only exist in recent versions. An old install throws `unknown command "launch"`.
3. It runs as a background service (tray icon) and auto-detects the NVIDIA GPU.

### 1.2 Verify
```cmd
ollama --version
ollama list
```
`ollama list` returning a header row (even with no models) means the **server is up and responding**. If it errors with "could not connect," the background service isn't running — launch Ollama from the Start Menu.

### 1.3 Pull and run a model
```cmd
ollama pull qwen3.5:9b
ollama run qwen3.5:9b
```
- The pull is the *only* step that needs internet. After that the model runs fully offline.
- **Always specify the size tag** (`:9b`). Bare `qwen3.5` resolves to `:latest`, which may pull a larger variant that overflows VRAM and silently offloads to CPU.

### 1.4 Confirm the fit
```cmd
ollama ps
```
`100% GPU` = fully on the card. A CPU split means something else is eating VRAM (browser hardware accel, a game) or the context was set too high — close hogs and reload.

### 1.5 Optional: flash attention (bigger context headroom)
Set the environment variable `OLLAMA_FLASH_ATTENTION=1` (System Properties → Environment Variables), restart Ollama from the tray. Stretches the VRAM left after weights so a larger context fits — useful before driving context-hungry tools.

### 1.6 Where models live
```
C:\Users\<user>\.ollama\models
```
Contains `blobs/` (the weight data, content-addressed by hash) and `manifests/` (name → blob maps). Shared layers are deduplicated across models. Manage with `ollama list` / `ollama rm <model>`. Relocate the whole store with the `OLLAMA_MODELS` env var if the OS drive gets tight.

---

## Part 2 — Continue in VS Code (host)

Continue is the in-editor client: chat panel, inline autocomplete, and code-edit shortcuts. It ships with **zero models** — it uses whatever local Ollama models you point it at. Since VS Code and Ollama are both on the host, everything is over `localhost` — no networking, no firewall.

### 2.1 Prerequisites
- Install the **Continue** extension.
- Install the **Red Hat YAML** extension. *Without it, Continue's `config.yaml` silently fails to load its schema.*

### 2.2 Config file
Location: `C:\Users\<user>\.continue\config.yaml`

```yaml
name: Main Config
version: 1.0.0
schema: v1
models:
  - name: Qwen3.5 9B
    provider: ollama
    model: qwen3.5:9b
    roles:
      - chat
      - edit
  - name: Qwen2.5-Coder 1.5B
    provider: ollama
    model: qwen2.5-coder:1.5b     # NOTE: no "-base" suffix
    roles:
      - autocomplete
  # - name: Nomic Embed             # add later, only when you index multi-file repos
  #   provider: ollama
  #   model: nomic-embed-text:latest
  #   roles:
  #     - embed
```

**Role logic — match the model to the job:**
- `chat` / `edit` → a general reasoning model (`qwen3.5:9b`).
- `autocomplete` → a small **fill-in-the-middle (FIM)** coder (`qwen2.5-coder:1.5b`). Fires on every keystroke, so it must be tiny and fast. A chat model does this badly regardless of size.
- `embed` → an embedding model (`nomic-embed-text`) that indexes your whole project so `@codebase` searches work. Only worth pulling once you're editing real multi-file repos.

Since it's all localhost, `apiBase` can be omitted entirely (Ollama's default is `localhost:11434`).

### 2.3 Pull whatever the config names
Config entries are just *text* — writing a model's name does not download it. Pull each one:
```cmd
ollama pull qwen3.5:9b
ollama pull qwen2.5-coder:1.5b
```
Then **reload VS Code** (`Ctrl+Shift+P` → "Developer: Reload Window").

### 2.4 Feature vocabulary
- **edit** — highlight code, trigger edit, it rewrites *only the selection*. You point, it acts.
- **autocomplete** — greyed-out ghost text as you type; accept with `Tab`.
- **codebase indexing** (`@codebase`) — the embed model fingerprints every file so the chat model can pull relevant code from across the project into context, even files you don't have open.

### 2.5 Continue vs Claude Code — which "hands"
- **`ollama run`** = mouth only. Talks.
- **Continue** = *assisted* hands. It edits, but **you steer** — you select the target, trigger the action, accept each suggestion. Bounded tasks.
- **Claude Code** = *autonomous* hands. It decides what to touch and loops on its own.

**A 9b model suits Continue far better than Claude Code.** Assisted edits and autocomplete are small bounded tasks the 9b handles well; autonomous multi-step agentic work is exactly where a 9b fumbles. Co-pilot is the right mode for a 12GB card.

---

## Part 3 — Issues faced and how they were resolved

| Symptom | Cause | Fix |
|---|---|---|
| `pull model manifest: open ...\.ollama\id_ed25519: The system cannot find the file specified` | Ollama's identity key (generated by the *server* on startup) was missing — the `.ollama` folder had been deleted and the server hadn't regenerated it. `pull` signs registry requests with this key; `list` doesn't, which is why `list` worked while `pull` failed. | Ensure the Ollama **server** is running (launch the app so it regenerates the key). If it still won't rebuild: `ssh-keygen -t ed25519 -f %USERPROFILE%\.ollama\id_ed25519 -N ""` (empty passphrase — Ollama can't use an encrypted key). Last resort: reinstall the app to regenerate the whole `.ollama` structure. |
| Model claims to be "Opus 5/4.8" (or "Alibaba cloud API") | Hallucinated identity. Small models parrot whatever the surrounding harness's system prompt implies; they have no awareness of what they actually are. | Ground truth is the header / `ollama ps`, which shows the real model. Never trust a model's self-description. |
| Autocomplete does nothing (no ghost text) | A stale `config.ts` sitting next to `config.yaml` in `.continue`. On Windows, chat reads the YAML fine but the autocomplete pipeline dead-ends on the `.ts` with no error. | Rename `config.ts` → `config.ts.bak`, reload VS Code. Leave `tsconfig.json`, `package.json`, and the internal folders alone. |
| Autocomplete still silent after that | GitHub Copilot competing for the same ghost-text slot. | Disable the Copilot extension (Extensions panel → gear → Disable), reload. |
| Garbage / empty completions | Wrong autocomplete tag (`-base` variant) whose FIM template Continue didn't auto-match. | Use plain `qwen2.5-coder:1.5b`, pulled directly via `ollama pull` so the correct FIM template is applied. |
| Model promises "I'll now generate X" then stops or drifts | (1) Context exhaustion — after several turns the history + generated code fills the 9b's limited context window and it loses the thread. (2) Small models mimic the *pattern* of follow-through without the capacity to deliver on large asks. | Start a **new session** often (`Ctrl+L` in the Continue panel). Ask for **one bounded thing per turn** ("write just the `load_yaml` method"), not a whole system. Optionally raise `contextLength` (costs VRAM). Treat the 9b as a sprinter, not a marathon runner. Always verify generated code — it produces plausible output that doesn't always run. |

### Refreshing Continue (clearing model working memory)
- **New session:** `Ctrl+L` (or the `+` icon in the panel). Clears the *conversation*; does **not** unload the model from VRAM, so the next reply is still instant. Old sessions are saved in `.continue\sessions`.
- **Full model reset in VRAM (rarely needed):** `ollama stop qwen3.5:9b` unloads it; it reloads fresh on the next call.

---

## Part 4 — Linking a RHEL 9 VM to the host's Ollama

**Goal:** the GPU work stays on the host; the VM is just another client calling `11434` over the network. Nothing leaves the host — no internet, no API key.

### 4.1 Host side — make Ollama listen beyond localhost
By default Ollama binds to `127.0.0.1:11434`, so only the host can reach it. Rebind it:
1. Set environment variable `OLLAMA_HOST=0.0.0.0:11434` (System Properties → Environment Variables).
2. Restart Ollama from the tray.

### 4.2 Host side — open the Windows Firewall
Even with `0.0.0.0`, the Windows firewall blocks inbound `11434` from the VM subnet. Add an inbound rule for **TCP 11434**. PowerShell (as Administrator):
```powershell
New-NetFirewallRule -DisplayName "Ollama 11434" -Direction Inbound -Protocol TCP -LocalPort 11434 -Action Allow
```
(Or GUI: Windows Defender Firewall → Advanced → Inbound Rules → New Rule → Port → TCP 11434 → Allow.)

### 4.3 Find the host's vmnet8 IP
The VM reaches the host over the NAT adapter — **no bridging required**. On the host:
```cmd
ipconfig
```
Look for **VMware Network Adapter VMnet8**. The host's address on that subnet (typically `192.168.x.1`) is what the VM calls.

> NAT is enough for host↔VM traffic. Bridged mode is only needed to reach the *wider LAN*, and it exposes the VM to your whole home network. Host-only works too but has no internet — a good fit if the VM lives on an isolated management net and only needs to talk to the host.

### 4.4 VM side — test the link
```bash
curl http://<host-vmnet8-ip>:11434/api/tags
```
A JSON list of models = linked. `Connection refused` = firewall or `OLLAMA_HOST` not applied.

### 4.5 VM side — a reusable wrapper
Typing raw curl every time is painful. Add to `~/.bashrc` on the VM:
```bash
ask() {
  curl -s http://<host-vmnet8-ip>:11434/api/generate -d "{
    \"model\": \"qwen3.5:9b\",
    \"stream\": false,
    \"prompt\": \"$1\"
  }" | jq -r '.response'
}
```
Then `source ~/.bashrc` once, and thereafter:
```bash
ask "explain Wazuh rule 5712 in 3 lines"
```

> **Caveat:** hand-stitching JSON with `\"$1\"` breaks the moment a prompt contains a quote or newline — which real alert JSON will. When you wire in actual Wazuh alerts, let `jq` *build* the JSON payload instead of string-interpolating it.

### 4.6 What the link is actually for
The highest-payoff lab use: **Wazuh alert enrichment**. Pull a real alert (SSH brute-force rules 5710/5712), send it to the model, get a plain-English triage note back — fully offline.
```bash
curl -s http://<host-ip>:11434/api/generate -d '{
  "model": "qwen3.5:9b",
  "stream": false,
  "prompt": "You are a SOC analyst. Explain this Wazuh alert in 3 lines: what happened, likely intent, what to check next. Alert: rule 5712, multiple failed SSH logins from 10.0.0.5, level 12."
}' | jq -r '.response'
```
Swap the hardcoded alert for real alert JSON and this becomes the seed of an enrichment pipeline: read alert → send to model → parse `.response` → attach summary.

> **Discipline:** the model's triage note is a first-pass draft, not truth. It will invent CVE details and misread logs with full confidence. Verify anything headed for a report or a detection rule against the actual source. Treat it as a fast junior analyst whose work you always check.

---

## Quick command reference

```cmd
:: Host — Ollama
ollama list                       :: what's downloaded (also proves server is up)
ollama pull qwen3.5:9b            :: download a model
ollama run qwen3.5:9b            :: bare chat
ollama ps                        :: what's loaded in VRAM + GPU/CPU split
ollama rm <model>                :: delete a model
ollama stop qwen3.5:9b           :: unload from VRAM
```
```bash
# VM — test + use
curl http://<host-vmnet8-ip>:11434/api/tags          # link test
ask "your prompt here"                                # wrapper (after ~/.bashrc setup)
```
```
Continue (VS Code):  Ctrl+L = new session   ·   Ctrl+Shift+P > Reload Window = re-read config
```
