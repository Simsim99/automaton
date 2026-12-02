
# automaton

[![CI](https://github.com/Simsim99/automaton/actions/workflows/ci.yml/badge.svg)](https://github.com/Simsim99/automaton/actions/workflows/ci.yml)

A three-tier notes service — nginx → backend → database — rebuilt the way a platform team would: hardened containers, health-gated startup, self-healing restarts. The goal is a machine that keeps running by itself. *(Subject 01, DevOps portfolio track — the failure-half companion to Inception's features-half.)*

Still on the roadmap: nginx serving static files itself, healthchecks on every container, memory caps, a one-command Makefile, a scripted chaos drill, CI on every push — tracked in [Status](#status).

## Architecture

```text
              host port 8080
                    │
          ┌─────────▼─────────┐
          │       nginx       │  reverse proxy — the only
          │  nginx:1.27-      │  published port, runs as
          │     alpine        │  the `nginx` user
          └─────────┬─────────┘
                    │ internal Docker network
          ┌─────────▼─────────┐
          │      backend      │  gunicorn on :8000,
          │  automaton-       │  multi-stage image,
          │    backend        │  non-root user `notes`
          └─────────┬─────────┘
                    │ PyMySQL
          ┌─────────▼─────────┐
          │    mariadb:11     │  named volume `db-data`,
          │        db         │  schema on first boot
          └───────────────────┘
```

- **backend** — Python 3.13 + Flask. Application factory (`create_app`) so tests and production share one build path. Hosted by gunicorn, 2 prefork workers, logs on stdout/stderr. *(phase 3.4, 4.2)*
- **storage seam** — the app talks to `NoteStore` (`add`/`all`/`get`/`delete`); MariaDB sits behind the same interface, so the swap changed no route and no test. *(phase 3.3, 5.4)*
- **database** — MariaDB 11 on the named volume `db-data`, init schema on first boot only. *(step 5)*
- **nginx** — the only published port; proxies to backend with standard proxy headers, config baked into the image, unprivileged. *(step 7)*

## Repository layout

```text
.
├── compose.yaml              # the whole stack: nginx → backend → db
├── .env.example              # template for secrets (real .env is gitignored)
├── backend/
│   ├── Dockerfile            # multi-stage build, non-root user `notes`
│   ├── requirements.txt      # runtime deps, ==-pinned
│   ├── requirements-dev.txt  # pytest & co.
│   ├── src/
│   │   ├── app.py            # app factory, routes, /healthz
│   │   ├── store.py          # in-memory NoteStore (DB_HOST unset)
│   │   └── sqlstore.py       # MariaDB-backed store (PyMySQL)
│   └── tests/                # 7 pytest tests, the contract guard
├── nginx/
│   ├── Dockerfile            # nginx:1.27-alpine + baked-in config
│   └── nginx.conf            # :8080 → backend:8000
└── db/
    └── init/
        └── 01_schema.sql     # notes table, applied on first boot
```

## Stack, and why

*(Phase: market research before 3.1)*

**Python + Flask + gunicorn + MariaDB + nginx.** Python because it is the most recruiter-demanded language worldwide (~46% of recruiters) and appears in Morocco DevOps job ads alongside Bash. The subject is about operations — the language is chosen by the market, not by novelty.

## Status

- [x] Notes API: 5 routes, edge validation, 7 pytest tests green *(phase 3.5–3.6)*
- [x] Gunicorn handover: 100/100 requests answered 200 under 10-way parallel load *(phase 4.2)*
- [x] Guilty baseline measured before any hardening: 1.04 GB, root, dev-server warning *(phase 4.1)*
- [x] Multi-stage, non-root, slim image: 137 MB, −87% *(steps 4.3–4.5)*
- [x] MariaDB on a named volume, init schema, `SqlStore` swap — zero route/test changes *(step 5)*
- [x] Health-gated startup + restart policies: the cold-start race is dead *(step 6)*
- [x] nginx reverse proxy: single published port, unprivileged *(step 7)*
- [ ] Memory caps (CPU caps not enforceable under rootless — documented) *(step 8)*
- [ ] Makefile: one-command interface *(step 9)*
- [ ] Scripted chaos drill *(step 10)*
- [ ] CI on every push *(step 11)*
- [ ] nginx serves static files itself; gzip, timeouts, body size limit (R2 remainder, step 7.3)
- [ ] Healthchecks on every container; compose ps all (healthy) (R4 completion, step 7.4)

## Quick start

**Requirements:** Docker Engine + Compose plugin. Rootless Docker works — that is what this project was developed with.

```bash
cp .env.example .env        # then set your own MariaDB password
docker compose up -d --build
curl -i localhost:8080/notes
```

The whole stack — proxy, backend, database — comes up health-gated and in order; first boot applies `db/init/01_schema.sql` automatically.

Development loop (tests only, no containers needed):

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r backend/requirements-dev.txt
pytest backend              # 7 tests, the contract guard
```

*(Step 9 collapses the Compose commands into `make up` & friends.)*

## API

All routes are reached through the proxy on port 8080 — the backend itself publishes nothing.

| Method | Path | Description |
| --- | --- | --- |
| GET | `/notes` | List all notes |
| POST | `/notes` | Create a note — `{"title": "..."}` |
| GET | `/notes/{id}` | Fetch a single note |
| PUT | `/notes/{id}` | Update a note |
| DELETE | `/notes/{id}` | Delete a note |
| GET | `/healthz` | Liveness probe |

Example round trip through the front door:

```bash
curl -s -X POST localhost:8080/notes \
  -H 'Content-Type: application/json' \
  -d '{"title": "front-door"}'
curl -s localhost:8080/notes
curl -s -X DELETE localhost:8080/notes/1
```

Edge validation refuses politely, even through the proxy — a missing or empty title answers:

```json
{"error":"title is required and must be non-empty"}
```

## Decisions

- **Pin everything:** dependencies `==`-pinned, base image `python:3.13-bookworm` — reproducibility over convenience. *(phase 3.2, 4.1)*
- **Storage behind a swappable `NoteStore` interface** — the seam that made the database swap a non-event. *(phase 3.3)*
- **`/healthz` exists from day one:** container healthcheck, smoke-test and chaos probe target. *(phase 3.4)*
- **Validate at the edge, never trust the client** — corrupt input is an assumed failure, refused politely with `400`. *(phase 3.5)*
- **Guilty baseline first, measured:** 1.04 GB, runs as root, dev server warning caught in-container. Improvements get numbers, not vibes. *(phase 4.1)*
- **Gunicorn 23.0.0, 2 prefork workers, logs on stdout/stderr** (12-factor). Worker-kill drill: master respawned the dead worker — self-healing at process level; the same philosophy scales to containers. *(phase 4.2)*
- **Rootless Docker on school PCs:** daemon per-PC, data in `/goinfre`. CPU limits not enforceable in rootless mode — documented, memory-only caps. *(phase 2)*
- **Non-root user:** `notes` (UID 1000), least privilege; `.dockerignore` gates the context — caches, tests, dev deps, and `.env` can never enter an image. *(phase 4.4)*
- **PyMySQL** (pure-Python, no native libs, keeps the slim image slim) over the C `mariadb` connector; parameterized queries only; `ping(reconnect=True)` heals connections — armor for the chaos drill. *(phase 5.4)*
- **One door, baked shut:** only nginx publishes a host port — backend and db have no published host ports — and `nginx.conf` is baked into the image (no bind mounts), so the image is self-contained wherever it runs. *(step 7)*
- **Ordering + policy over babysitting:** healthcheck gates (`service_healthy`) and `restart: unless-stopped` killed the cold-start race, no retry loops in application code. *(step 6)*

## Evidence

| Claim | Number | Phase |
| --- | --- | --- |
| Naive image size (before hardening) | 1.04 GB | 4.1 |
| Parallel load test | 100/100 answered 200, 0 failures (10-way) | 4.2 |
| Test suite | 7 passed in ~0.1 s | 3.6 |
| Red-proof (suite has teeth) | 1 surgical failure on sabotage | 3.7 |
| Multi-stage image | 137 MB (−87% vs 1.04 GB) | 4.3 |
| Down/up survival | 2 notes alive after full down/up | 5.5 |
| Front door through the proxy | 200 OK, `Server: nginx/1.27.5` | 7 |
| Back door closed | `:8000` refused from the host | 7 |
| Unprivileged proxy | `whoami` → `nginx` | 7 |
**gzip** — the landing page crosses the wire compressed:

    $ curl -s -D - -o /dev/null -H 'Accept-Encoding: gzip' localhost:8080/ | grep -iE 'content-encoding|vary'
    Vary: Accept-Encoding
    Content-Encoding: gzip

## Resilience

The race that used to kill the backend on cold start (gunicorn booted before MariaDB could answer, worker died during boot → `HaltServer` → `Exited (1)`) is fixed by ordering + policy, not by babysitting:

- **`db` defines a healthcheck** — `healthcheck.sh --connect --innodb_initialized` — so “healthy” means InnoDB is initialized and ready to serve queries, not merely “the process started.”
- **`backend` uses `depends_on: { db: { condition: service_healthy } }`** — Compose waits for the healthy verdict before starting gunicorn; nginx likewise waits for the backend.
- **Every service carries `restart: unless-stopped`** — mid-life deaths are Docker's problem now, not mine.
- **Self-healing DB connection** — PyMySQL `ping(reconnect=True)` in `sqlstore.py` re-establishes dead connections, so restarting the database does not require restarting the backend.

### Cold start

`docker compose up -d` — one command, zero manual restarts:

```text
[+] Running 5/5
 ✔ Network automaton_default      Created    0.1s
 ✔ Volume "automaton_db-data"     Created    0.0s
 ✔ Container automaton-db-1        Healthy   10.7s
 ✔ Container automaton-backend-1    Started   10.8s
 ✔ Container automaton-nginx-1      Started   11.0s
```

`db` is pronounced healthy at 10.7s, and only then do backend (10.8s) and nginx (11.0s) start.

### Mid-life recovery

`docker compose restart db`, backend left alone; db came back around a backend that never went down:

```text
NAME                  IMAGE               COMMAND                  SERVICE   CREATED          STATUS                    PORTS
automaton-backend-1   automaton-backend   "gunicorn app:create…"   backend   25 minutes ago   Up 25 minutes             0.0.0.0:8000->8000/tcp, :::8000->8000/tcp
automaton-db-1        mariadb:11          "docker-entrypoint.s…"   db        25 minutes ago   Up 27 seconds (healthy)   3306/tcp
```

First query after the db restart (backend untouched; the connection was re-established by PyMySQL's `ping(reconnect=True)`):

```text
% curl localhost:8000/notes
[]
```

*(Transcript from step 5, when the backend still published `:8000` for direct testing; the same drill now targets `localhost:8080` through the proxy, with the same result.)*

## Reverse proxy (nginx)

nginx is the only entry point of the stack:

- **Single published port** — only nginx maps a host port (`8080:8080`). Backend (`8000`) and db (`3306`) stay on the internal Docker network without published host ports.
- **Baked-in config** — `nginx/Dockerfile` builds on `nginx:1.27-alpine` and copies `nginx/nginx.conf` into the image, so the image is self-contained and identical everywhere it runs.
- **Unprivileged** — the container runs as the nginx user (`USER nginx`) and listens on port 8080 inside the container.
- **Proxying** — requests are forwarded to the backend service on port 8000; the hostname `backend` is resolved by Docker's built-in DNS.

Verified locally:

```text
$ curl -i localhost:8080/notes
HTTP/1.1 200 OK
Server: nginx/1.27.5
Content-Type: application/json
...

$ docker compose exec nginx whoami
nginx

$ docker image inspect automaton-nginx --format '{{.Config.User}}'
nginx
```

## Data persistence

Notes survive a full stack restart, and wiping the volume gives a genuinely fresh database:

```bash
docker compose down            # removes containers, keeps db-data
docker compose up -d
curl -s localhost:8080/notes   # notes created earlier are still there

docker compose down -v         # also removes db-data
docker compose up -d           # db/init/01_schema.sql runs again from scratch
curl -s localhost:8080/notes
# []
```

## Secrets stay out of git

```text
$ git ls-files .env*
.env.example

$ git check-ignore .env
.env
```

Only the template is tracked; the real `.env` is ignored — and `.dockerignore` keeps it (plus caches, tests and dev deps) out of every image.

## Every Container Answers for Itself

Three heartbeats, one rule: a container reports its own health, not its neighbor's.

* **`db`** — The MariaDB image's own `healthcheck.sh`: can I connect, is InnoDB up.
* **`backend`** — `backend/healthcheck.sh`, baked into the image. The slim image ships no `curl` and no `wget`, but it always ships Python — so the heartbeat is one question: is `/healthz` answering 200 right now?
* **`nginx`** — BusyBox `wget` against its own landing page on `8080`.

Startup is a chain, not a race: `db` healthy before the `backend` starts, `backend` healthy before the front door opens.

`docker compose up` prints the chain:

```text
✔ Container automaton-db-1       Healthy
✔ Container automaton-backend-1  Healthy
✔ Container automaton-nginx-1    Started
```

And once the stack settles, every tier reports in:

```bash
$ docker compose ps
NAME                 STATUS                    PORTS
automaton-db-1       Up 2 minutes (healthy)
automaton-backend-1  Up 2 minutes (healthy)
automaton-nginx-1    Up 2 minutes (healthy)    0.0.0.0:8080->8080/tcp
```

## Every Tier on a Budget

| Service | Cap | Why this number |
| :--- | :--- | :--- |
| **`db`** | `512m` | MariaDB idles ~250-300 MB on our dataset — 2x headroom |
| **`backend`** | `256m` | Gunicorn master + 2 sync workers peak ~130 MB — 2x headroom |
| **`nginx`** | `64m` | Alpine Nginx idles under 10 MB |

**Form:** `deploy.resources.limits.memory` — the Compose-Spec canonical form; plain `docker compose up` enforces it. The kernel does the collecting: cross the line and the OOM killer pays the container a visit.

### The Rootless Footnote (CPU)
CPU caps (`limits.cpus`) require the CPU cgroup controller delegated to the user. The school's rootless Docker has no such delegation — enabling it needs root — so this stack caps memory and leaves CPU uncapped. Documented, not pretended.

---

### The Caps, as the Kernel Sees Them

```bash
$ for s in db backend nginx; do docker inspect automaton-$s-1 --format '{{.Name}}: {{.HostConfig.Memory}} bytes'; done
/automaton-db-1: 536870912 bytes        # 512 MiB
/automaton-backend-1: 268435456 bytes    # 256 MiB
/automaton-nginx-1: 67108864 bytes       # 64 MiB
```

### Real Usage Against Those Budgets (Live Output)

```bash
$ docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}'
<paste your real table here>
```



## Requirements coverage

| Requirement | Where | Verified by |
| --- | --- | --- |
| Notes API with CRUD endpoints | `backend/src/app.py` | curl round trip through the proxy |
| Backend packaged as a Docker image | `backend/Dockerfile` | `docker compose up -d --build` |
| Multi-stage, non-root backend image | `backend/Dockerfile` | `whoami` / image inspect |
| Database with persistent storage | `compose.yaml` (volume), `db/init/` | down/up and `down -v` transcripts |
| Resilient, ordered startup | `compose.yaml` (healthcheck, `depends_on`, restart) | cold-start log + db restart drill |
| nginx reverse proxy as single entry point | `nginx/`, `compose.yaml` | `Server: nginx` header, closed ports |
| Secrets never committed | `.env` + `.gitignore` + `.env.example` | `git ls-files` / `git check-ignore` |

Each feature was developed on its own branch and merged into `main` with `--no-ff`, so the history shows one merge bubble per feature.
Remaining before final acceptance: steps 7.3–11

## Operating the Stack — The Makefile

The Makefile provides five commands for operating and checking the stack:

```bash
make up
make down
make clean
make logs
make check
```

- **`make up`** — Build the images and start the stack in the background. Compose waits for the healthcheck chain: MariaDB must be healthy before the backend starts, and the backend must be healthy before Nginx starts. Displays the container status afterward.
- **`make down`** — Stop and remove the containers and network. The named database volume is preserved, so your notes survive.
- **`make clean`** — Stop the stack and remove its named volumes. **This deletes the stored notes.**
- **`make logs`** — Follow the logs from all Compose services. Press `Ctrl+C` to stop following.
- **`make check`** — Run the smoke tests against the running stack.

---

### Smoke Test — `make check`

The `check` target runs four HTTP checks in sequence:

1. Request the landing page through Nginx.
2. Request `GET /notes` through the Nginx proxy.
3. Send `POST /notes` with a JSON note titled `smoke`.
4. Request `GET /notes` again and verify that the response contains `smoke`.

If a command fails, Make stops at that command. If all checks pass, the target prints `OK`.

#### Example Output:

```text
$ make check
curl -sf localhost:8080/ -o /dev/null
curl -sf localhost:8080/notes -o /dev/null
curl -sf -X POST localhost:8080/notes -H 'Content-Type: application/json' -d '{"title":"smoke"}' -o /dev/null
curl -sf localhost:8080/notes | grep -q smoke
OK
```
## Chaos: Break It on Purpose, Watch It Heal

`scripts/chaos.sh`: green before (`make check` — no point breaking an already-broken stack), the universe picks a victim at random (`db`, `backend`, or `nginx`), the script finds its container's main process on the host and sends it `SIGKILL` (`kill -9`). This simulates an unexpected process crash, allowing Docker's restart policy to fire.

The script then waits for the same container to become running and healthy, with a 90-second timeout. It prints the `RestartCount` and restart policy as evidence that Docker restarted the container.

But a healthy container does not necessarily mean the whole application is ready. So the script retries `make check` until the complete application works again, also with a 90-second timeout.

`set -eu` makes unexpected command failures stop the script; the `ERR` trap prints a failure message. The bar: green before, the victim recovers, and green after. Repeat with different victims.

### Example Run from the Actual Test

```text
chaos: the universe picks: db
chaos: killing db main process (host PID 3648994)
chaos: waiting for db  healthy
chaos: RestartCount=1 Policy=unless-stopped
chaos: waiting for the full application . green
chaos: OK — broke db, healed, green before and after
```

The same test passed with `nginx` and `backend` as victims. We also repeated tests with `db` and `nginx`.

When the victim is the `backend`, `nginx` stays running and can continue answering requests at the front door, even though the API may temporarily return `502 Bad Gateway` while the backend is unavailable. This demonstrates R4's *"killing the backend does not take nginx down with it."*

#### Monitor Response Codes
Watch the API response codes from another terminal while running `make chaos`:

```bash
while true; do
    curl -s -o /dev/null -w '%{http_code}\n' localhost:8080/notes
    sleep 1
done
```
*(Stop the monitor with `Ctrl+C`)*

---

### Acceptance Evidence — Database Restart

The script uses the host PID to kill the database's main process. This is important: `docker compose kill` was not suitable for this experiment because it behaved like a manual stop and did not trigger the restart policy in our environment.

The equivalent manual drill is:

```bash
container_id=$(docker compose ps -q db)
host_pid=$(docker inspect --format '{{.State.Pid}}' "$container_id")

kill -9 "$host_pid"

docker inspect --format \
  'Status={{.State.Status}} RestartCount={{.RestartCount}}' "$container_id"
```

Expected evidence after recovery:

```text
Status=running RestartCount=1
```

The healthcheck should subsequently report `healthy`. The R7 script also verifies that the complete application works again with `make check`.

**Result:** Docker automatically restarted the crashed service, healthchecks confirmed its recovery, and the end-to-end smoke tests confirmed that the application was usable again — without manually restarting the container.

## Two Kinds of Death

`restart: unless-stopped` decides by **who dealt the death**, not **what died**:

| Who dealt it | Examples | Daemon's verdict | Result |
| :--- | :--- | :--- | :--- |
| The daemon itself (an explicit order) | `docker stop`, `docker kill`, `compose stop/kill` | a human said stop — obeys | stays down |
| Anyone else (daemon only witnessed it) | host `kill -9`, OOM, crash | a crash — restart it | auto-restart, same container ID, `RestartCount+1` |

### Receipts
*(dev box, rootless engine, `docker [VERSION]`)*

```bash
# daemon-issued death → frozen, same output 10 s later
$ docker kill automaton-db-1

$ docker inspect -f '{{.State.Status}} {{.RestartCount}} {{.HostConfig.RestartPolicy.Name}}' automaton-db-1
exited 2 unless-stopped
```

```bash
# witnessed death → right back (what scripts/chaos.sh exploits)
$ kill -9 $(docker inspect -f '{{.State.Pid}}' automaton-nginx-1)

$ docker inspect -f '{{.State.Status}} {{.RestartCount}}' automaton-nginx-1
running [N]        # RestartCount went up by one
```

A manually stopped container returns via `docker compose up -d`, and the policy resumes guarding it afterwards.

> **Dev box is rootless:** container processes run under our own host UID, so `kill -9` needs no `sudo`. **CI runners are rootful:** container processes belong to root, hence `sudo make chaos` in the workflow.


