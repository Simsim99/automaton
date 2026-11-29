# automaton

A three-tier notes service — nginx → backend → database — rebuilt the way a platform team would: hardened containers, health-gated startup, self-healing restarts, CI on every push, and a scripted chaos drill. The goal is a machine that keeps running by itself. *(Subject 01, DevOps portfolio track — the failure-half companion to Inception's features-half.)*

## Architecture *(phases 3.4, 4.2; nginx/db arrive in steps 7 & 5)*

```text
browser ──► nginx ──► backend (gunicorn) ──► MariaDB
(future)   (future)   (built)               (future: volume + schema)
```

* **backend** — Python 3.13 + Flask. Application factory (`create_app`) so tests and production share one build path. Hosted by gunicorn, 2 prefork workers, logs on stdout/stderr. *(phase 3.4, 4.2)*
* **storage seam** — the app talks to `NoteStore` (`add`/`all`/`get`/`delete`), in-memory today; the MariaDB swap in step 5 changes no route. *(phase 3.3)*
* **database** — MariaDB on a named volume, init schema on first boot only. *(step 5, planned)*
* **nginx** — the only published port; proxies to backend with standard proxy headers. *(step 7, planned)*

## Stack, and why *(phase: market research before 3.1)*

**Python + Flask + gunicorn + MariaDB + nginx.** Python because it is the most recruiter-demanded language worldwide (~46% of recruiters) and appears in Morocco DevOps job ads alongside Bash. The subject is about operations — the language is chosen by the market, not by novelty.

## Status

- [x] Notes API: 5 routes, edge validation, 7 pytest tests green *(phase 3.5–3.6)*
- [x] Gunicorn handover: 100/100 requests answered 200 under 10-way parallel load *(phase 4.2)*
- [x] Guilty baseline measured before any hardening *(phase 4.1)*
- [ ] Multi-stage, non-root, slim image *(steps 4.3–4.5, in progress)*
- [ ] MariaDB + volume, health gates, nginx, caps, Makefile, chaos, CI *(steps 5–11)*

## Quick start *(current phase)*

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r backend/requirements-dev.txt
pytest backend                      # 7 tests, the contract guard
cd backend && docker build -t notes-backend:naive .
docker run --rm -d -p 8000:8000 --name notes notes-backend:naive
curl -i localhost:8000/healthz
```

*(The one-command `make up` story arrives in step 9.)*

## Decisions

* **Pin everything:** dependencies `==`-pinned, base image `python:3.13-bookworm` — reproducibility over convenience. *(phase 3.2, 4.1)*
* **Storage behind a swappable `NoteStore` interface** — the seam that makes the database swap a non-event. *(phase 3.3)*
* **`/healthz` exists from day one:** future container healthcheck, smoke-test and chaos probe target. *(phase 3.4)*
* **Validate at the edge, never trust the client** — corrupt input is an assumed failure, refused politely with `400`. *(phase 3.5)*
* **Guilty baseline first, measured:** 1.04 GB, runs as root, dev server warning caught in-container. Improvements get numbers, not vibes. *(phase 4.1)*
* **Gunicorn 23.0.0, 2 prefork workers, logs on stdout/stderr** (12-factor, R5 seeded). Worker-kill drill: master respawned the dead worker — self-healing at process level; the same philosophy scales to containers in R4/R7. *(phase 4.2)*
* **Rootless Docker on school PCs:** daemon per-PC, data in `/goinfre`. CPU limits not enforceable in rootless mode — documented, memory-only caps. *(phase 2)*
* **non-root user:** notes (UID 1000), least privilege; .dockerignore gates the context — caches, tests, dev deps, and .env can never enter an image. *(phase 4.4)*
* **PyMySQL:** (pure-Python, no native libs, keeps slim image slim) over the C mariadb connector; parameterized queries only; ping(reconnect=True) heals connections — armor for the chaos drill. Zero route and zero test changes in the swap. *(phase 5.4)*

## Evidence

| Claim | Number | Phase |
| :--- | :--- | :--- |
| Naive image size (before hardening) | 1.04 GB | 4.1 |
| Parallel load test | 100 × 200, 0 failures | 4.2 |
| Test suite | 7 passed in ~0.1 s | 3.6 |
| Red-proof (suite has teeth) | 1 surgical failure on sabotage | 3.7 |
| Multi-stage image | 137 MB (−87% vs 1.04 GB) | 4.3
down/up survival | 2 notes alive after full down/up | 5.5

The race that used to kill the backend on cold start (gunicorn booted before MariaDB could answer, worker died during boot → `HaltServer` → `Exited (1)`) is fixed by ordering + policy, not by babysitting:

- **`db` defines a healthcheck** — `healthcheck.sh --connect --innodb_initialized` — so “healthy” means InnoDB is initialized and ready to serve queries, not merely “the process started.”
- **`backend` uses `depends_on: { db: { condition: service_healthy } }`** — Compose waits for the healthy verdict before starting gunicorn.
- **Both services carry `restart: unless-stopped`** — mid-life deaths are Docker's problem now, not mine.

### Cold start

After `docker compose down -v` — one command, zero manual restarts:

```text
[+] Running 4/4
 ✔ Network automaton_default      Created   0.1s
 ✔ Volume "automaton_db-data"      Created   0.0s
 ✔ Container automaton-db-1        Healthy   5.7s
 ✔ Container automaton-backend-1   Started   5.9s
```

### Mid-life recovery

`docker compose restart db`, backend left alone; same `CREATED` timestamps, db restarted around a backend that never went down:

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

## Resilience

The stack starts in the right order and recovers from failures on its own:

- **Ordered startup** — `db` defines a healthcheck (`healthcheck.sh --connect --innodb_initialized`, provided by the MariaDB image). `backend` waits for it via `depends_on: condition: service_healthy`, and nginx waits for backend. The backend can no longer crash because MariaDB was not ready yet.
- **Auto-restart** — the services use `restart: unless-stopped`, so containers come back automatically after a crash or a Docker daemon restart.
- **Self-healing DB connection** — the backend re-pings MariaDB before each query (`ping(reconnect=True)` in `sqlstore.py`), so restarting the database does not require restarting the backend.

Verified locally:

```text
$ docker compose up -d
[+] Running 5/5
 ✔ Network automaton_default      Created    0.1s
 ✔ Volume "automaton_db-data"      Created    0.0s
 ✔ Container automaton-db-1        Healthy   10.7s
 ✔ Container automaton-backend-1   Started   10.8s
 ✔ Container automaton-nginx-1     Started   11.0s
```

`db` reports healthy at 10.7s, and only then do backend (10.8s) and nginx (11.0s) start. After `docker compose restart db`, the backend container stays up and `curl localhost:8080/notes` serves data again as soon as MariaDB is back — no manual restart needed.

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