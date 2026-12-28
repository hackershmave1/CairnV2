# Deploy Cairn with an OpenRouter model

How to stand up Cairn (server + dispatcher) and drive the worker with a cheap
OpenRouter model through the **`pi`** backend, then launch one of the
[template goals](../goals/README.md). Works on Linux, macOS, or Windows via WSL2 +
Docker Desktop. Work top to bottom; each step has a check.

> This guide never names a target. Supply the system under test only at launch
> time, in a filled-in copy of a template goal, and only where you are authorized.

---

## 0. What you are deploying

Two long-lived processes from one image, plus one worker container per project:

- **Server** — FastAPI + SQLite + the live fact-graph UI on `:8000`. Persists to
  `./datas/cairn/`.
- **Dispatcher** — reads the graph, schedules Bootstrap / Reason / Explore tasks,
  and spawns one worker container per project via the Docker socket.
- **Worker container** (`ghcr.io/oritera/cairn-worker-container`) — the Kali
  toolbox where the agent CLI runs. Your OpenRouter model drives it.

**Why `pi`:** OpenRouter is OpenAI-compatible, so it plugs into the `pi` worker
(`PI_PROVIDER_API: openai-completions`). It does **not** fit the `claudecode`
worker (expects the Anthropic Messages API) or `codex` (expects the OpenAI
Responses API). The `pi` CLI is already baked into the worker image.

---

## 1. Prerequisites

- **Docker** (Desktop with WSL2 integration on Windows; confirm `docker version`
  works from your shell). Python ≥ 3.12 only if you use local mode.
- **An OpenRouter account and API key** from `openrouter.ai/settings/keys`.
  **Set a hard credit limit on the key** — an autonomous loop can spend. Note:
  OpenRouter also enforces a separate per-key/workspace **guardrail** budget; if
  requests start returning `402/403 budget` errors, raise the guardrail at
  `openrouter.ai/settings`, not just the key limit.
- **~10–15 GB free disk** — the Kali worker image is multi-GB.
- **Written authorization** for whatever you will point it at, with scope and a
  test window.

Run this in a **disposable environment** (a throwaway VM or WSL distro), not your
daily machine — it is an autonomous offensive agent. On WSL2, keep the repo on the
**Linux filesystem** (`~/…`), never `/mnt/c`, or the Docker socket and the worker's
`git init` misbehave.

---

## 2. Clone and pull images

```bash
git clone https://github.com/hackershmave1/cairnv2.git
cd cairnv2

docker pull --platform=linux/amd64 ghcr.io/oritera/cairn-worker-container:latest
docker pull ghcr.io/astral-sh/uv:python3.13-trixie
```

**Check:** both images show in `docker images`, and the repo root has
`docker-compose.yaml`, `dispatch.example.yaml`, and the `cairn/` directory.

### If you are outside China: fix the PyPI mirror

The `Dockerfile` installs Python deps from the Aliyun mirror, which is slow or
unreachable elsewhere and will fail the build. Swap it for PyPI:

```bash
sed -i 's#https://mirrors.aliyun.com/pypi/simple/#https://pypi.org/simple/#g' Dockerfile
```

---

## 3. Configure `dispatch.yaml` for OpenRouter

```bash
cp dispatch.example.yaml dispatch.yaml
```

Edit `dispatch.yaml`:

1. **Enable a `pi` worker on OpenRouter** and disable the default `claudecode`
   worker (comment it out or delete it). A cheap flash model is fine:

   ```yaml
   workers:
     - name: "pi_openrouter_flash"
       type: "pi"
       task_types: [bootstrap, reason, explore]
       max_running: 2
       priority: 0
       env:
         PI_MODEL: "<provider/model>"          # a cheap flash/mini model
         PI_BASE_URL: "https://openrouter.ai/api/v1"
         PI_API_KEY: "sk-or-v1-<your real OpenRouter key>"
         PI_PROVIDER_API: "openai-completions"
         PI_MODEL_CONTEXT_WINDOW: "1048576"
   ```

   To split cost, add a second `pi` worker on `task_types: [explore]` with an even
   cheaper model and a higher `priority` number.

2. **Set `container.network_mode` for your target.** It is a **required** field:

   ```yaml
   container:
     image: "ghcr.io/oritera/cairn-worker-container:latest"
     network_mode: "bridge"      # external web target — safer, works on Docker Desktop
     completed_action: "stop"    # keep finished workers so you can copy artifacts out
   ```

   Use `network_mode: "host"` **only** for a LAN or `localhost` target.

3. Leave `runtime.prompt_group: "default"` unless you have a custom prompt set.
   `max_running_projects` caps how many campaigns run at once.

**Check:**
`grep -E 'PI_MODEL|PI_API_KEY|network_mode|type:' dispatch.yaml`
shows your model, a key starting `sk-or-v1-`, `network_mode`, and `type: "pi"`.

> Keep `dispatch.yaml` out of git — it holds your key. It is already gitignored
> in this repo.

---

## 4. Build and start

```bash
docker compose up --build -d
docker compose ps
docker compose logs -f
```

The image builds once (shared by both services); `cairn-server` starts on `:8000`,
passes its health check, then `cairn-dispatcher` starts with `dispatch.yaml`
mounted and connects to the Docker socket.

**Check:** `docker compose ps` shows `cairn-server` **healthy** and
`cairn-dispatcher` **running**. If the dispatcher exited, go to step 5 — the
startup healthcheck log says why.

---

## 5. Verify health

```bash
curl -s http://localhost:8000/projects          # [] when no projects yet
```

Open the UI at **http://localhost:8000**.

Confirm the dispatcher reached OpenRouter. You can run the startup healthcheck on
its own without scheduling anything:

```bash
docker compose run --rm cairn-dispatcher uv run cairn dispatch --config dispatch.yaml --startup-healthcheck-only
```

**Check:** the healthcheck reports the `pi` worker reachable. Common failures:
`401` = bad key; `404` on the model = wrong slug; `402/403 budget` = raise the
OpenRouter guardrail/credit limit; timeout = network/proxy. Fix `dispatch.yaml`,
then `docker compose up -d` again.

---

## 6. Launch a template goal

Pick a [template](../goals/README.md), fill in its placeholders
([ADAPTATION.md](../goals/ADAPTATION.md)) into a gitignored copy, and POST it:

```bash
cp goals/00-recon-surface-map.json my-run.json     # edit placeholders in my-run.json
echo 'my-run.json' >> .gitignore

curl -X POST http://localhost:8000/projects \
  -H 'Content-Type: application/json' --data @my-run.json
```

The response returns the new project with its `id` and the two seed facts
(`origin`, `goal`). Within a tick or two, `docker ps` shows a `cairn-dispatch-proj_*`
container, and Facts begin to accumulate in the UI.

**Run order:** for a clean first pass, run `00` (recon) and `01` (access), then one
vulnerability-class goal at a time, and finish with `09` (triage + report). Let
each conclude before starting the next unless you deliberately want them parallel.

---

## 7. Observe, steer, and collect

- **Watch the graph** at `http://localhost:8000`: Facts accumulate; Intents are
  directions not yet explored; the project flips to complete when a Reason step
  decides the goal (including its report gate) is met.
- **Steer mid-run with a Hint** from the UI — the agents absorb it on their next
  read without a restart.
- **Follow a worker live:**

  ```bash
  docker ps --filter name=cairn-dispatch-proj_
  docker logs -f <worker-container-id>
  ```

- **See the reasoning step-by-step:** in OpenRouter → Observability, turn on
  Input & output logging (browser), and/or add a Traces destination (e.g. Langfuse)
  to query generations from an MCP. Traces arrive as individual generations, not
  grouped per project — filter by model and time.
- **Mind the spend:** a flash model is cheap, but the loop runs until the goal is
  met or tasks time out. Watch the OpenRouter dashboard; the credit cap is your
  backstop.
- **Get the report out:** the agent writes its markdown report inside the worker.
  Copy it to the host:

  ```bash
  docker cp <worker-container-id>:/home/kali/workspace/REPORT.md ./REPORT.md
  ```

---

## 8. Teardown

```bash
# Stop the stack (keeps ./datas/cairn and the graph)
docker compose down

# Remove any lingering worker containers
docker ps -a --filter name=cairn-dispatch-proj_ -q | xargs -r docker rm -f

# Full reset, including the fact-graph database
docker compose down -v && rm -rf ./datas/cairn
```

Rotate any test credentials you put in a campaign file after the run.

---

## Safety checklist

- [ ] Running in a **disposable** VM/distro, not your daily environment.
- [ ] `network_mode: "bridge"` for an external target; `host` only for LAN/localhost.
- [ ] OpenRouter key has a **hard credit cap** (and guardrail) set.
- [ ] Scope and stop-conditions are in `origin`/`goal`, matching written authorization.
- [ ] `completed_action: "stop"` so finished workers remain for audit/artifact copy.
- [ ] Key and creds live only in gitignored files; rotate test creds afterward.
- [ ] You understand the agent runs its CLI with approvals/sandbox **disabled**
      inside the worker, and that **prompt injection from target responses** is a
      real risk.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Build fails pulling Python deps | Aliyun mirror unreachable | Run the `sed` mirror swap in step 2 |
| Dispatcher exits at startup | Worker healthcheck failed | Logs: `401` bad key, `404` wrong model slug, `402/403` budget, timeout = network; fix `dispatch.yaml`, `docker compose up -d` |
| `402/403 budget` mid-run | OpenRouter guardrail/credit cap hit | Raise the key limit **and** the workspace guardrail in OpenRouter settings |
| Config validation error on start | `container.network_mode` missing | It is required — set `bridge` (or `host` for LAN) |
| Dispatcher can't reach Docker | Socket not mounted / perms | Confirm `/var/run/docker.sock` is mounted (it is in compose) and `docker ps` works in your shell |
| Worker starts but never acts on target | DNS/egress or wrong scope in `origin` | Check worker logs; confirm the host is in `origin` and reachable from the container |
| UI unreachable at `:8000` | Port not forwarded / server unhealthy | `docker compose ps`; curl `/projects` from inside the shell first |
| Slow builds, odd permissions (WSL2) | Repo on `/mnt/c` | Move it onto the Linux filesystem under `~` |
| Model slow or rate-limited | Flash model under load | Lower `max_running`, raise task `timeout`, or switch model slug |

For anything the healthcheck surfaces, the dispatcher log line names the exact
HTTP status — start there before changing config.
