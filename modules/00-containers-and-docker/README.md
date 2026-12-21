# Module 00 — Containers & Docker Foundations

> ⏱ **Estimated Duration:** ~1h 45m – 2h *(reading + hands-on lab + verification)*

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — building OCI images, non-root runtime contracts, image archives, and cluster image loading.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

> [!TIP]
> **New to Docker? You're in the right place.** This guide walks you through every concept from first principles using Linux ideas you already know, gives you a fully annotated mini-example before every exercise, and holds your hand step by step through every file and command. Take your time reading — there's no rush here.

---

## The Problem Today *(~10 min)*

Imagine you just wrote **TaskPulse** — two tiny Python scripts sitting in [`../../app/api/server.py`](../../app/api/server.py) and [`../../app/worker/worker.py`](../../app/worker/worker.py). On your laptop, `python3 server.py` works on the first try. Then you hand those files to a teammate running Ubuntu 20.04 with Python 3.8, no `/data` directory, different permissions, and another app already squatting on port `8080`. Everything breaks.

You *could* ship a whole Virtual Machine (VM) with its own 2 GB guest operating system and its own Linux kernel just to run a 100-line Python script. That's heavy, slow to boot, and wastes gigabytes of RAM.

Instead, Docker uses features that **already exist inside your Linux kernel** to package your app, its exact Python version, its folders, and its startup command into a tiny, self-contained box called a **container**.

### How Containers Actually Work on Linux (From First Principles)

> [!NOTE]
> **Vocabulary Box — Core Container Terms**
> - **Container** — A normal Linux process isolated from the rest of your machine. Unlike a Virtual Machine, it shares your host's Linux kernel and starts in milliseconds.
> - **Image (OCI Image)** — A read-only blueprint (following the open OCI standard) containing your app code, runtime (like Python 3.12), users, folders, and startup settings. You launch running *containers* from an *image*. Think of an image like a compiled program on disk, and a container like a running process launched from it.
> - **Namespace** — A Linux kernel wall that gives a process its own private view of process IDs (`pid`), network interfaces and ports (`net`), mounted filesystem (`mnt`), and hostname (`uts`).
> - **cgroup (Control Group)** — A Linux kernel resource cap limiting how much CPU and RAM a container can consume, so one runaway app can't starve the host.
> - **`overlay2` / Image Layer** — How Docker stacks read-only filesystem snapshots (**image layers**) underneath one temporary, erasable top sheet (**writable container layer**) that vanishes when the container is deleted.
> - **Docker Engine (Daemon + CLI)** — The background Linux service (`dockerd`) that builds images and manages containers, plus the `docker` command-line tool you type in your terminal to talk to it.
> - **`kind` (Kubernetes in Docker)** — A local practice tool that runs entire Kubernetes cluster nodes inside Docker containers right on your machine.

Forget the myth that a container is a "tiny VM." If you run `ps aux` on the host Linux machine while a container is running, you can literally see the container's Python process right there in the host's process list!

**A container is just a normal Linux process** running directly on your host Linux kernel, wrapped in three kernel features:

1. **Private views (Linux Namespaces):**
   When Linux launches the container process, the kernel puts it inside isolated namespaces:
   - **`pid` namespace:** The process cannot see your host's processes. Inside the container, your Python script genuinely believes it is **PID 1** on a brand-new computer.
   - **`net` namespace:** The process gets its own private network card, IP address, and port table (`1..65535`). Even if your host already uses port `8080`, the container's own port `8080` is wide open.
   - **`mnt` namespace:** The process gets its own private root directory (`/`) built from the image (similar to a supercharged `chroot`), so it only sees the exact `/usr/bin/python3`, `/app`, and `/data` inside the image.
   - **`uts` namespace:** The process gets its own private hostname.
2. **Hardware budgets (Linux cgroups v2):**
   The kernel enforces CPU and memory limits on the process so a memory leak inside a container cannot freeze the rest of the server.
3. **Stacked filesystems (`overlay2` image layers):**
   Think of an image as a stack of transparent plastic sheets laid on top of each other. Each sheet adds or changes files (Sheet 1 = Alpine Linux, Sheet 2 = Python 3.12, Sheet 3 = your user & folders, Sheet 4 = `server.py`). All of these image layers are **strictly read-only**, which means 10 containers launched from the same image safely share the exact same disk blocks!
   When you start a container, Docker puts **one thin writable scratch sheet** on top. Any file the running container creates or edits lands on that scratch sheet — and the moment you delete the container, that scratch sheet disappears.

```text
  [ Writable scratch sheet ]   <-- Ephemeral! Created per container; gone when deleted
  ==========================
  [ Layer 4: server.py     ]   <-- Your app code (changes often -> keep near the bottom!)
  [ Layer 3: appuser, /app ]   <-- User & dirs (rarely changes -> stays cached!)
  [ Layer 2: Python 3.12   ]   <-- Shared across all TaskPulse images
  [ Layer 1: Alpine Linux  ]   <-- ~7 MB minimal Linux rootfs
```

### Initialize Your Module 00 Workspace

Before we write our first Dockerfile, move into the Module 00 directory and run `./setup.sh` so you start from a clean slate:

```bash
cd ~/ckad-lab/modules/00-containers-and-docker
./setup.sh
```

Take a quick peek at the folder layout so you know where everything lives:

```bash
ls -la
ls -la ../../app/api ../../app/worker
```

You'll see:
- `starter/Dockerfile.api.starter` and `starter/Dockerfile.worker.starter` — blank-with-TODOs templates we will copy and fill in step by step.
- `../../app/api/server.py` — the TaskPulse HTTP API source file.
- `../../app/worker/worker.py` — the TaskPulse batch worker script.
- `verify.sh` — an automated script you will run at the end to verify everything worked.
- `solution/` — reference answers (save these as a final comparison *after* `./verify.sh` passes!).

---

## Part 1: Blueprints, Layers & Building `taskpulse-api` *(~40 min)*

> [!NOTE]
> **Vocabulary Box — Dockerfile Directives & Build Concepts**
> - **`Dockerfile`** — A plain-text recipe file (usually one instruction per line, written in UPPERCASE like `FROM`, `RUN`, `COPY`) telling Docker step-by-step how to assemble a container image.
> - **Build Context** — The local folder you pass as the *last* argument to `docker build` (e.g., `../../app/api`). Docker sends that folder to the build engine, and `COPY` instructions can **only** read files inside that folder.
> - **`FROM`** — Always the first real instruction of a build stage; chooses the starting base image to build on top of (e.g., `python:3.12-alpine`).
> - **`RUN`** — Executes a Linux shell command *during the image build* (such as creating users or directories) and snapshots the filesystem changes as a new read-only layer.
> - **`COPY`** — Copies files from your local **build context** into the image filesystem. Supports `--chown=<uid>:<gid>` to set file ownership in the same layer.
> - **`WORKDIR`** — Sets the default working directory inside the image (just like running `mkdir -p <dir> && cd <dir>`). Subsequent `RUN`, `COPY`, and `ENTRYPOINT` commands run from here.
> - **`ARG` (Build Argument)** — A temporary variable that exists **only while `docker build` is running** (you can override it from the CLI with `--build-arg KEY=VAL`). Once the build ends, `ARG` vanishes.
> - **`ENV` (Environment Variable)** — A permanent `KEY=VAL` environment variable baked *into* the finished image so your running app (`os.environ` in Python) can read it later.
> - **`USER` (UID/GID)** — Sets which Linux user runs the container process at startup. Always use a **numeric UID** (e.g., `USER 1000`) instead of a username so Kubernetes can prove it isn't root (`0`).
> - **`EXPOSE`** — Documentation metadata recording which TCP port your app listens on inside the container (it does *not* publish or open the port on your host by itself).
> - **`ENTRYPOINT`** — The fixed executable that always starts when a container launches from this image. Always write it as a JSON array (**exec form**, e.g. `["python3", "/app/server.py"]`) so your process runs directly as PID 1.
> - **`SIGTERM` / `SIGKILL`** — Standard Linux signals. `SIGTERM` politely asks a process to finish in-flight work and exit cleanly; `SIGKILL` (`kill -9`) kills it instantly if it ignores `SIGTERM`.
> - **`kubelet`** — The Kubernetes agent running on each worker node that checks image settings (like `USER`) and starts containers.
> - **Multi-Stage Build** — A Dockerfile containing two or more `FROM` lines: compile code in a big build stage (`FROM golang:1.23 AS builder`), then copy only the compiled binary (`COPY --from=builder ...`) into a tiny final runtime stage (`FROM alpine:3.20`).

### Deep Dive: How Docker Reads a `Dockerfile`

When you run `docker build`, Docker reads your `Dockerfile` strictly **from top to bottom**, executing one instruction at a time:

1. **Every instruction starts from the layer above it.**
   `FROM python:3.12-alpine` pulls a tiny (~50 MB) Alpine Linux image that already has Python 3.12 installed. Every `RUN` or `COPY` below it adds a new read-only layer on top.
2. **Layer caching makes rebuilds instant — if you order lines smartly.**
   Docker hashes each instruction (and for `COPY`, hashes the contents of the copied files). If nothing changed compared to your last build, Docker prints `CACHED` and skips straight to the next line in 0.0 seconds!
   **The catch:** The moment *one* line changes (for example, you edit `server.py` or pass a different `--build-arg`), Docker must re-run that line **and every single line underneath it**. That's why experienced engineers put slow, rarely-changing setup (`adduser`, `mkdir`, installing packages) near the top, and constantly-changing source code (`COPY server.py ...`) near the bottom.
3. **Why combine commands in a single `RUN` with `&&` and `\`?**
   Every separate `RUN` creates a new layer. Chaining related setup commands with `&&` (standard bash "run next only if previous succeeded") and trailing `\` (line continuation so it's readable across multiple lines) keeps your image neat and compact:
   ```dockerfile
   RUN addgroup -g 1000 appuser \
       && adduser -D -u 1000 -G appuser appuser \
       && mkdir -p /app /data \
       && chown -R 1000:1000 /app /data
   ```
4. **Alpine Linux user commands (`addgroup` / `adduser`) vs. Debian/Ubuntu (`useradd`):**
   If you're used to Ubuntu or Fedora, you probably know `groupadd` and `useradd`. **Alpine Linux** uses lightweight **BusyBox** tools instead, which have slightly different flags:
   - `addgroup -g 1000 appuser` — creates a Linux group named `appuser` with numeric GID `1000`.
   - `adduser -D -u 1000 -G appuser appuser` — creates a user named `appuser` where:
     - `-D` = don't prompt for a password (essential during a non-interactive build!)
     - `-u 1000` = assign numeric UID `1000`
     - `-G appuser` = add the user to the `appuser` group we just created
5. **Two Python-in-Docker quality-of-life `ENV` variables:**
   You'll often see these two standard settings in Python Dockerfiles:
   - `PYTHONDONTWRITEBYTECODE=1` — stops Python from scattering `__pycache__/*.pyc` files into your container filesystem.
   - `PYTHONUNBUFFERED=1` — forces Python to flush `print()` / `stdout` / `stderr` immediately instead of buffering output in memory, so `docker logs` and `kubectl logs` show every log line in real time.

### Three Beginner Traps to Defuse Right Now

**Trap 1: Build-time `ARG` vanishes before your app ever wakes up.**
An `ARG` only exists while `docker build` is running. Once the image is saved, `ARG` is gone. If `server.py` reads `os.environ.get("APP_VERSION")` when the container starts, you **must** copy the `ARG` value into an `ENV`:

```dockerfile
❌ Broken (Python never sees APP_VERSION at runtime — ARG vanished after build!)
ARG APP_VERSION=1.0

✅ Fixed (ARG accepts --build-arg at build time; ENV bakes it into runtime!)
ARG APP_VERSION=1.0
ENV APP_VERSION=${APP_VERSION}
```

**Trap 2: Kubernetes rejects usernames in `USER`.**
By default, containers run as `root` (UID `0`) — a major security risk if an attacker exploits your app. So we switch to a non-root user. Later in Kubernetes, security policies enforce `runAsNonRoot: true`. Before starting a container, `kubelet` checks the image's `USER` metadata — and it refuses to crack open `/etc/passwd` to verify whether the name `"appuser"` is secretly UID `0`.

```dockerfile
❌ Broken in Kubernetes with runAsNonRoot: true  -->  CreateContainerConfigError
USER appuser

✅ Fixed (unambiguously non-root UID 1000 to both Docker and kubelet)
USER 1000
```

**Trap 3: Shell form vs. Exec form in `ENTRYPOINT`.**
Always write `ENTRYPOINT` as a JSON array of strings (double quotes, square brackets):

```dockerfile
❌ Broken (Shell form: Docker wraps it in /bin/sh -c "...", so /bin/sh becomes PID 1!)
ENTRYPOINT python3 /app/server.py

✅ Fixed (Exec form: python3 runs directly as PID 1 and receives SIGTERM cleanly!)
ENTRYPOINT ["python3", "/app/server.py"]
```
Why does PID 1 matter? When Kubernetes shuts down a Pod, it sends `SIGTERM` to PID 1. `/bin/sh` does *not* forward `SIGTERM` to child processes, so your app hangs for 30 seconds until Kubernetes brutally kills it with `SIGKILL`. Exec form avoids `/bin/sh` completely!

> **Quick CKAD Side-Note — Multi-Stage Builds:**
> TaskPulse uses only the Python standard library (zero `pip` packages or C compilers), so a single `python:3.12-alpine` stage is already tiny (~50 MB). For compiled languages (Go, Rust, C/C++), CKAD tests **multi-stage builds**: put two `FROM` lines in one Dockerfile — compile in stage 1 (`FROM golang:1.23 AS builder`), then start a clean stage 2 (`FROM alpine:3.20`) and pull only the finished binary over with `COPY --from=builder /src/myapp /usr/local/bin/myapp`. None of the 800 MB compiler toolchain ends up in the final image!

---

### Annotated Worked Example: A Complete Dockerfile for `hello-notes`

Before you touch TaskPulse, study this complete, real, working Dockerfile for a fictional mini app called **`hello-notes`** (whose code lives in `~/demo/notes/app.py` and listens on port `9000`). Notice what **every single line** does and why it sits in that exact position:

```dockerfile
# 1. Start from an official minimal Linux + Python 3.12 base image.
FROM python:3.12-alpine

# 2. Declare a build-time variable with a default value ("0.1").
#    You can override it during build with: --build-arg RELEASE_TAG=0.2
ARG RELEASE_TAG=0.1

# 3. Bake environment variables permanently into the image.
#    - Hand RELEASE_TAG from ARG into ENV so app.py can read os.environ["RELEASE_TAG"].
#    - Set Python flags so logs flush immediately and no .pyc clutter is written.
ENV RELEASE_TAG=${RELEASE_TAG} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# 4. Still running as root during build: create group/user (UID/GID 1000)
#    and prepare /srv/notes and /var/notes owned by 1000:1000.
RUN addgroup -g 1000 notesuser \
    && adduser -D -u 1000 -G notesuser notesuser \
    && mkdir -p /srv/notes /var/notes \
    && chown -R 1000:1000 /srv/notes /var/notes

# 5. Set the default working directory inside the container to /srv/notes.
WORKDIR /srv/notes

# 6. Copy app.py from the local build context into /srv/notes/app.py,
#    setting its owner to 1000:1000 in the very same layer.
COPY --chown=1000:1000 app.py /srv/notes/app.py

# 7. Drop root privileges! From here on (and when the container boots),
#    run as numeric UID 1000 so Kubernetes can statically verify non-root.
USER 1000

# 8. Document that this container listens on TCP port 9000.
EXPOSE 9000

# 9. Exec-form ENTRYPOINT: launches python3 directly as PID 1.
ENTRYPOINT ["python3", "/srv/notes/app.py"]
```

#### Anatomy of the `docker build` Command

Here is how you would build that `hello-notes` image if the Dockerfile sits in your current directory (`Dockerfile.notes`) while `app.py` sits in `../../demo/notes`:

```bash
docker build -t hello-notes:0.1 -f Dockerfile.notes ../../demo/notes
#            │                  │                   │
#            │                  │                   └─ BUILD CONTEXT: the local folder where
#            │                  │                      COPY looks for `app.py`!
#            │                  └─ -f: path to the Dockerfile recipe itself
#            │                         (needed whenever the file isn't named `Dockerfile`
#            │                          inside the build context folder)
#            └─ -t: image name and version tag (<name>:<tag>)
```

And to build version `0.2` from the **exact same Dockerfile** without editing a single line:

```bash
docker build -t hello-notes:0.2 --build-arg RELEASE_TAG=0.2 -f Dockerfile.notes ../../demo/notes
#                               └─ feeds "0.2" into `ARG RELEASE_TAG` during this build!
```

> **Why does `docker build` take BOTH `-f Dockerfile.notes` AND `../../demo/notes`?**
> Think of `-f` as **"where is the recipe written?"** and the trailing folder as **"where are the ingredients (`app.py`) sitting?"**. Because our starter Dockerfiles live inside `~/ckad-lab/modules/00-containers-and-docker/` while TaskPulse's Python files live in `~/ckad-lab/app/api/`, we pass both!

---

### Mission 1: Step-by-Step Guide — Author `Dockerfile.api` & Build `1.0` and `2.0`

> [!NOTE]
> **Vocabulary Box — `docker build` & Inspection Commands**
> - **`-t <name>:<tag>`** — Names and tags the image you build (e.g., `taskpulse-api:1.0`).
> - **`-f <file>`** — Points `docker build` to a specific Dockerfile path.
> - **`--build-arg KEY=VAL`** — Overrides a Dockerfile `ARG` during that build (e.g., `--build-arg APP_VERSION=2.0`).
> - **`docker history <image>`** — Lists every layer stacked inside an image, its size, and the instruction that created it.
> - **`docker image inspect <image>`** — Prints the image's baked-in OCI JSON metadata (`User`, `Env`, `Entrypoint`, `Cmd`).

Now let's build **`taskpulse-api:1.0`** and **`taskpulse-api:2.0`** together, one step at a time!

#### Step 1: Copy the starter template and open it

Make sure you are inside `~/ckad-lab/modules/00-containers-and-docker`, copy the starter file to `Dockerfile.api`, and open it in your favorite editor (`nano`, `vim`, or VS Code):

```bash
cd ~/ckad-lab/modules/00-containers-and-docker
cp starter/Dockerfile.api.starter Dockerfile.api
nano Dockerfile.api
```
*(Tip: in `nano`, save with `Ctrl+O` then `Enter`, and exit with `Ctrl+X`.)*

You'll see 6 `# TODO` comments inside `Dockerfile.api`. Let's fill in each block right underneath its matching `# TODO`!

#### Step 2: Fill in `Dockerfile.api` block by block

1. **Under `# TODO 1` (Base image):** Start from Alpine Python 3.12:
   ```dockerfile
   FROM python:3.12-alpine
   ```
2. **Under `# TODO 2` (Build arg + runtime env):** Declare `ARG APP_VERSION=1.0` and hand it into `ENV` (along with the two Python log/bytecode settings):
   ```dockerfile
   ARG APP_VERSION=1.0
   ENV APP_VERSION=${APP_VERSION} \
       PYTHONDONTWRITEBYTECODE=1 \
       PYTHONUNBUFFERED=1
   ```
3. **Under `# TODO 3` (Non-root user & writable folders):** While the build is still running as root, create group `appuser` (GID `1000`), user `appuser` (UID `1000`), and directories `/app` and `/data` owned by `1000:1000`:
   ```dockerfile
   RUN addgroup -g 1000 appuser \
       && adduser -D -u 1000 -G appuser appuser \
       && mkdir -p /app /data \
       && chown -R 1000:1000 /app /data
   ```
4. **Under `# TODO 4` (Working directory & app code):** Set `/app` as the working directory and copy `server.py` from the build context (`../../app/api`) into `/app/server.py`, owned by `1000:1000`:
   ```dockerfile
   WORKDIR /app
   COPY --chown=1000:1000 server.py /app/server.py
   ```
5. **Under `# TODO 5` (Drop root & document port):** Switch to numeric `USER 1000` (not `appuser`!) and document port `8080`:
   ```dockerfile
   USER 1000
   EXPOSE 8080
   ```
6. **Under `# TODO 6` (Startup command):** Launch `server.py` directly as PID 1 using JSON-array exec form:
   ```dockerfile
   ENTRYPOINT ["python3", "/app/server.py"]
   ```

Save and close `Dockerfile.api`.

#### Step 3: Build `taskpulse-api:1.0`

Run the build command from `~/ckad-lab/modules/00-containers-and-docker`:

```bash
docker build -t taskpulse-api:1.0 -f Dockerfile.api ../../app/api
```

**What Docker is doing right now:**
1. Downloads `python:3.12-alpine` (the first time only — ~15–20 MB compressed).
2. Sends `../../app/api` (containing `server.py`) as the build context.
3. Steps through your instructions top-to-bottom, creating cached layers and tagging the finished image as `taskpulse-api:1.0`.

Wait until you see `naming to docker.io/library/taskpulse-api:1.0 done` (or `Successfully tagged taskpulse-api:1.0`).

#### Step 4: Your Turn (Small Guided Tweak) — Build `taskpulse-api:2.0`

> **Before You Run It — Predict!**
> You're about to run `docker build` a second time, changing only the tag to `taskpulse-api:2.0` and adding `--build-arg APP_VERSION=2.0`. Look back at your `Dockerfile.api`: because `ARG APP_VERSION` sits *above* `RUN addgroup ...`, will Docker mark `RUN addgroup ...` as `CACHED`, or will it re-run it? Make a guess before running!

Take the exact `docker build` command from Step 3 and make just **two** small tweaks:
1. Change `-t taskpulse-api:1.0` to `-t taskpulse-api:2.0`.
2. Add `--build-arg APP_VERSION=2.0` before `-f Dockerfile.api`.

<details>
<summary>Double-check your Step 4 command</summary>

```bash
docker build -t taskpulse-api:2.0 --build-arg APP_VERSION=2.0 -f Dockerfile.api ../../app/api
```
*(Did your prediction match? Notice how changing `ARG APP_VERSION` invalidated `ENV` and everything below it — if you wanted `adduser` to stay `CACHED` across version bumps, you could move `ARG APP_VERSION` / `ENV APP_VERSION` right below `RUN addgroup ...`!)*

</details>

#### Watch What's Happening Under the Hood

Inspect the layers and the OCI config metadata Docker just baked into both images:

```bash
docker history taskpulse-api:1.0
docker image inspect taskpulse-api:1.0 --format 'User={{.Config.User}} Env={{.Config.Env}}'
docker image inspect taskpulse-api:2.0 --format 'User={{.Config.User}} Env={{.Config.Env}}'
```

**What healthy output looks like:**
- Both `inspect` commands start with `User=1000`.
- `taskpulse-api:1.0` includes `APP_VERSION=1.0` in its `Env` list.
- `taskpulse-api:2.0` includes `APP_VERSION=2.0` in its `Env` list.
- `docker history` displays each layer you added on top of the base `python:3.12-alpine` layers.

---

## Part 2: `ENTRYPOINT` + `CMD` — Making One Worker Do Three Jobs *(~20 min)*

> [!NOTE]
> **Vocabulary Box — `CMD` & Ephemeral Runs**
> - **`CMD`** — The default arguments (or default fallback command) for a container. Unlike `ENTRYPOINT`, anything you type *after* the image name in `docker run` **replaces `CMD`**.
> - **`ENTRYPOINT` + `CMD` Together** — Putting the fixed program in `ENTRYPOINT` and its default flags in `CMD` turns a container image into a flexible CLI tool (pass new flags at runtime without rebuilding the image).
> - **`docker run --rm`** — Launches a container, prints its output, and automatically deletes the container the instant it exits — keeping your machine clean of stopped containers.

### Deep Dive: How `ENTRYPOINT` and `CMD` Team Up

TaskPulse also has a batch utility script, [`../../app/worker/worker.py`](../../app/worker/worker.py), that supports three different modes via CLI flags:
- `--mode=seed` (creates 2 starter tasks in `/data/tasks.json`)
- `--mode=process` (simulates crunching one batch job; accepts `--sleep=1`)
- `--mode=report` (prints a summary of stored tasks)

We do **not** want to maintain three separate Dockerfiles just to change a CLI flag! Instead, Docker lets us split the startup command in two:

- **`ENTRYPOINT`** = the **fixed executable** that always runs.
- **`CMD`** = the **default arguments** appended to `ENTRYPOINT` if the caller doesn't pass any.

Watch how Docker combines them at runtime:

| What you run | `ENTRYPOINT` | Effective `CMD` | Final command executed as PID 1 |
|---|---|---|---|
| `docker run --rm demo-cli:1.0` | `["python3", "/app/cli.py"]` | `["--action=ping"]` *(default)* | `python3 /app/cli.py --action=ping` |
| `docker run --rm demo-cli:1.0 --action=status` | `["python3", "/app/cli.py"]` | `["--action=status"]` *(overridden!)* | `python3 /app/cli.py --action=status` |

Notice how cleanly that maps to Kubernetes later in Module 01:
- Dockerfile **`ENTRYPOINT`** ↔ Kubernetes Pod **`command`**
- Dockerfile **`CMD`** ↔ Kubernetes Pod **`args`**

### Annotated Worked Example: `Dockerfile.cli` for `demo-cli`

Look at how a worker/CLI Dockerfile differs from a web-server Dockerfile — it's actually **even simpler** (no `ARG`, no `EXPOSE`, just add `CMD` on the last line!):

```dockerfile
FROM python:3.12-alpine

# Keep Python logs unbuffered so batch output appears immediately
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Same non-root UID/GID 1000 user & directory setup
RUN addgroup -g 1000 cliuser \
    && adduser -D -u 1000 -G cliuser cliuser \
    && mkdir -p /app /data \
    && chown -R 1000:1000 /app /data

WORKDIR /app
COPY --chown=1000:1000 cli.py /app/cli.py

USER 1000

# Fixed executable + overridable default flag!
ENTRYPOINT ["python3", "/app/cli.py"]
CMD ["--action=ping"]
```

---

### Mission 2: Step-by-Step Guide — Author `Dockerfile.worker` & Build `taskpulse-worker:1.0`

Since you already built `Dockerfile.api`, this one is a breeze — only three tiny things change!

#### Step 1: Copy the starter template and open it

```bash
cd ~/ckad-lab/modules/00-containers-and-docker
cp starter/Dockerfile.worker.starter Dockerfile.worker
nano Dockerfile.worker
```

#### Step 2: Fill in `Dockerfile.worker` (Your Turn — Small Guided Tweak!)

Compare with your working `Dockerfile.api` (and the `demo-cli` example above) and fill in the 5 TODOs:
1. **`# TODO 1`:** `FROM python:3.12-alpine` (and add `ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1` if you like, just like `Dockerfile.api`!).
2. **`# TODO 2`:** Use the exact same `RUN addgroup ... && adduser ... && mkdir -p /app /data && chown -R 1000:1000 /app /data` block from `Dockerfile.api`.
3. **`# TODO 3`:** Set `WORKDIR /app`, and `COPY --chown=1000:1000 worker.py /app/worker.py` *(change `server.py` → `worker.py`!)*.
4. **`# TODO 4`:** Switch to numeric `USER 1000` *(no `EXPOSE` needed — the worker doesn't open a network port!)*.
5. **`# TODO 5`:** Set both `ENTRYPOINT` and `CMD` in JSON-array exec form:
   ```dockerfile
   ENTRYPOINT ["python3", "/app/worker.py"]
   CMD ["--mode=process"]
   ```

<details>
<summary>Double-check your completed Dockerfile.worker</summary>

```dockerfile
FROM python:3.12-alpine

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN addgroup -g 1000 appuser \
    && adduser -D -u 1000 -G appuser appuser \
    && mkdir -p /app /data \
    && chown -R 1000:1000 /app /data

WORKDIR /app
COPY --chown=1000:1000 worker.py /app/worker.py

USER 1000

ENTRYPOINT ["python3", "/app/worker.py"]
CMD ["--mode=process"]
```

</details>

#### Step 3: Build `taskpulse-worker:1.0`

Remember the build context for the worker is `../../app/worker` (where `worker.py` lives):

```bash
docker build -t taskpulse-worker:1.0 -f Dockerfile.worker ../../app/worker
```

#### Watch What's Happening Under the Hood

Inspect the baked-in metadata, then launch two quick ephemeral containers (`--rm`) overriding `CMD` on the fly:

```bash
docker image inspect taskpulse-worker:1.0 --format 'User={{.Config.User}} Entrypoint={{.Config.Entrypoint}} Cmd={{.Config.Cmd}}'

# Override CMD to run in process mode with a 1-second sleep
docker run --rm taskpulse-worker:1.0 --mode=process --sleep=1

# Override CMD again to run in report mode
docker run --rm taskpulse-worker:1.0 --mode=report
```

**What healthy output looks like:**
- `inspect` prints `User=1000 Entrypoint=[python3 /app/worker.py] Cmd=[--mode=process]`.
- The first `docker run` prints `Starting batch work (duration=1.0s)...` followed by `Batch item processed successfully.` and exits cleanly.
- The second `docker run` prints `Scheduled summary report: 0 tasks currently recorded in /data/tasks.json.`
- Same image, totally different behavior — without rebuilding a single byte!

---

## Part 3: Kick the Tires on a Live Container *(~15 min)*

> [!NOTE]
> **Vocabulary Box — Running & Inspecting Live Containers (`docker run` Flags)**
> - **`-d` (Detached Mode)** — Starts the container in the background and returns your terminal prompt immediately instead of attaching to its logs.
> - **`-p <host-port>:<container-port>` (Port Publishing)** — Forwards TCP traffic arriving on `<host-port>` of your Linux machine (`18080`) into `<container-port>` inside the container's private network namespace (`8080`).
> - **`--name <name>`** — Gives your container a friendly name (`taskpulse-api-test`) instead of a random name like `quirky_turing`.
> - **`docker ps` / `docker ps -a`** — `docker ps` lists currently running containers; adding `-a` lists *all* containers including stopped ones.
> - **`docker exec <container> <cmd>`** — Drops a second temporary process (like `id` or `ls`) *inside* an already-running container's namespaces so you can inspect it live.
> - **`docker logs <container>`** — Prints everything the container's PID 1 wrote to `stdout` and `stderr`.
> - **`docker rm -f <container>`** — Force-stops and deletes a container in one command.

### Deep Dive: Networking & Peeking Inside a Running Container

Earlier we learned that a container runs inside its own isolated `net` namespace. That means `server.py` is listening on port `8080` *inside* the container, completely unreachable from your host terminal unless you explicitly punch a hole with `-p`:

```text
  Your terminal (Host Linux)             Inside Container (Private net namespace)
  curl http://127.0.0.1:18080/   ──(-p 18080:8080)──▶   python3 server.py (:8080)
```

Notice the order of `-p <host>:<container>` — **outside first, inside second** (`18080:8080`).

### Worked Example: Testing `hello-notes:0.1` Live

```bash
# 1. Start in background (-d), named "notes-test", forwarding host 19000 -> container 9000
docker run -d --name notes-test -p 19000:9000 hello-notes:0.1

# 2. Check that it's running
docker ps

# 3. Call its HTTP endpoint from your host
curl -s http://127.0.0.1:19000/

# 4. Run `id` inside its live namespaces to verify UID 1000
docker exec notes-test id

# 5. Read its stdout logs
docker logs notes-test

# 6. Stop and delete the test container cleanly
docker rm -f notes-test
```

---

### Mission 3: Step-by-Step Guide — Run, Poke, Inspect, and Clean Up `taskpulse-api-test`

Let's smoke-test our `taskpulse-api:1.0` image before handing it to Kubernetes!

#### Step 1: Launch `taskpulse-api:1.0` in the background

```bash
docker run -d --name taskpulse-api-test -p 18080:8080 taskpulse-api:1.0
docker ps
```

**What healthy output looks like:** `docker ps` shows `taskpulse-api-test` with status `Up ...` and ports `0.0.0.0:18080->8080/tcp`.

#### Step 2: Query its live HTTP endpoints, verify UID `1000`, and inspect logs

```bash
# Hit the root endpoint and the health endpoint (piped through jq for pretty JSON)
curl -s http://127.0.0.1:18080/ | jq .
curl -s http://127.0.0.1:18080/healthz | jq .

# Confirm the live process inside the container is UID 1000 (not root!)
docker exec taskpulse-api-test id

# Read the HTTP request logs printed to stdout by server.py
docker logs taskpulse-api-test
```

**What healthy output looks like:**
- `/` returns JSON with `"version": "1.0"`, `"environment": "development"`, and a short random hex `"hostname"` (that's the container's isolated `uts` namespace!).
- `/healthz` returns `{"status": "ok"}`.
- `id` prints `uid=1000(appuser) gid=1000(appuser)...` — proving non-root execution works!
- `docker logs` prints the `[taskpulse-api v1.0]` request lines immediately (thanks to `PYTHONUNBUFFERED=1`!).

#### Step 3: Clean up the test container

Stop and remove `taskpulse-api-test`, then confirm no stray container remains:

```bash
docker rm -f taskpulse-api-test
docker ps -a
```

---

## Part 4: Shipping Images Without a Registry (Export & Load Into `kind`) *(~15 min)*

> [!NOTE]
> **Vocabulary Box — Image Archives, `containerd` & Loading Into `kind`**
> - **Container Registry** — A remote server (like Docker Hub or Google Artifact Registry) that stores container images so other machines can `docker pull` them over the network.
> - **Image Archive (`.tar`)** — A single portable tar file bundling all of an image's layers, tags, and config metadata so you can transfer it offline without a registry.
> - **`docker save` vs. `docker export`** — `docker save` archives a complete **image** (preserving all layers, `ENV`, `USER`, `ENTRYPOINT`, and `manifest.json`/`oci-layout`); `docker export` dumps only a **container's** flat files and strips all image metadata.
> - **`containerd` (and `crictl`)** — The container runtime running inside every Kubernetes worker node that stores images and starts containers for `kubelet`. `crictl` is the CLI used inside a node to list images in `containerd`.
> - **`kind load docker-image`** — Copies locally built images from your host Docker engine directly into the `containerd` image store inside your `kind` Kubernetes cluster nodes.

### Deep Dive: Why Kubernetes Can't See Your Local Docker Images Yet

Right now, your three images (`taskpulse-api:1.0`, `taskpulse-api:2.0`, `taskpulse-worker:1.0`) live inside your **host's Docker Engine**.

Our local Kubernetes cluster runs using **`kind` (Kubernetes in Docker)** — which means the Kubernetes worker nodes (`ckad-lab-worker` and `ckad-lab-worker2`) are actually containers running their **own separate container runtime (`containerd`)** with their **own private image store**:

```text
  [ Your Host Docker Engine ]             [ kind Cluster Worker Nodes (containerd) ]
   - taskpulse-api:1.0   ──kind load──▶    - taskpulse-api:1.0
   - taskpulse-api:2.0   ──kind load──▶    - taskpulse-api:2.0
   - taskpulse-worker:1.0                  - taskpulse-worker:1.0
         │
         └──docker save -o ...──▶ /tmp/taskpulse-api-1.0.tar (portable OCI archive)
```

If we skip `kind load`, then in Module 01 when Kubernetes tries to start `taskpulse-api:1.0`, `kubelet` will look in `containerd`, find nothing, try to download `taskpulse-api:1.0` from the public internet (Docker Hub), and fail with `ErrImagePull`!

### The Classic CKAD Trap: `docker save` vs. `docker export`

On the real CKAD exam, you are often asked to save an image to a `.tar` file (instead of pushing to an internet registry). Docker has **two** commands that make `.tar` files, and picking the wrong one is a very common mistake:

> **Before You Run It — Predict!**
> If you use the wrong command, `verify.sh` will complain that `manifest.json` / `oci-layout` is missing and that `ENTRYPOINT`, `ENV`, and `USER` disappeared. Which command saves a complete **image** (layers + metadata), and which one just flattens a **container's** files?

```bash
❌ Wrong for CKAD image archives (flattens a container's filesystem; destroys ENV/USER/ENTRYPOINT!)
docker export <container> > archive.tar

✅ Right (serializes the full OCI/Docker image with layers, tags, and config metadata)
docker save -o /tmp/hello-notes-0.1.tar hello-notes:0.1
```

### Exam Alert: What If the CKAD Terminal Uses `podman` Instead of `docker`?

Several CKAD exam environments ship **`podman`** instead of `docker` for image-building tasks. Good news: you don't have to learn a new tool — Podman was deliberately built as a drop-in CLI clone of Docker!

> [!NOTE]
> **Vocabulary Box — Podman & Archive Formats**
> - **`podman`** — A daemonless, rootless container engine whose CLI mirrors `docker` almost flag-for-flag (no background `dockerd` daemon required — just type `podman` where you would type `docker`).
> - **`oci-archive` vs. `docker-archive`** — Two image tarball formats written by `podman save --format ...`. `oci-archive` writes the open OCI Image Layout (`oci-layout`, `index.json`, `blobs/`); `docker-archive` writes the classic Docker `manifest.json` tarball (and is `podman save`'s default when `--format` is omitted).

| Task | `docker` Command | `podman` Equivalent |
|---|---|---|
| Build image | `docker build -t app:1.0 -f Dockerfile .` | `podman build -t app:1.0 -f Dockerfile .` |
| List local images | `docker images` | `podman images` |
| Run detached container | `docker run -d --name web -p 8080:8080 app:1.0` | `podman run -d --name web -p 8080:8080 app:1.0` |
| List all containers | `docker ps -a` | `podman ps -a` |
| View container logs | `docker logs web` | `podman logs web` |
| Save as OCI tarball | `docker save -o image.tar app:1.0` *(hybrid OCI+Docker on Docker 25+; no `--format` flag)* | `podman save --format oci-archive -o image.tar app:1.0` |
| Save as Docker tarball | `docker save -o image.tar app:1.0` *(classic Docker format on older engines)* | `podman save --format docker-archive -o image.tar app:1.0` |
| Load image from tarball | `docker load -i image.tar` | `podman load -i image.tar` |

> [!WARNING]
> **Read the Archive Format Carefully on Exam Day!**
> `docker save` has no `--format` flag — on Docker 25+ it writes a **hybrid** tarball containing `oci-layout`, `index.json`, *and* `manifest.json` (valid as both). By contrast, `podman save` defaults to `docker-archive` if you omit `--format`. If an exam question uses `podman` and asks for **OCI archive format** (`oci-archive`), you **must** pass `--format oci-archive` explicitly (`podman save --format oci-archive -o /path/image.tar <img:tag>`). Verify with `tar -tf /path/image.tar | grep -v '^blobs/'` — an `oci-archive` contains `oci-layout` and `index.json`.

---

### Mission 4: Step-by-Step Guide — Export an OCI Archive & Load All 3 Images Into `kind`

#### Step 1: Export `taskpulse-api:1.0` to `/tmp/taskpulse-api-1.0.tar`

Use `docker save -o <output-file> <image:tag>`:

```bash
docker save -o /tmp/taskpulse-api-1.0.tar taskpulse-api:1.0
```

#### Step 2: Load all 3 TaskPulse images into the `ckad-lab` `kind` cluster

`kind load docker-image` accepts multiple image names in one command, plus `--name ckad-lab` to target our lab cluster:

```bash
kind load docker-image taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0 --name ckad-lab
```

**What `kind` is doing right now:** It archives each image from your host Docker daemon, copies it into both `ckad-lab-worker` and `ckad-lab-worker2`, and imports it into `containerd`. (This takes ~10–15 seconds.)

#### Watch What's Happening Under the Hood

Inspect the tar archive contents, then ask `containerd` inside the `ckad-lab-worker` node directly what images it now holds:

```bash
# Check the archive size and peek inside (you should see manifest.json / oci-layout!)
ls -lh /tmp/taskpulse-api-1.0.tar
tar -tf /tmp/taskpulse-api-1.0.tar | head -n 15

# Ask containerd inside the kind worker node to list all taskpulse images
docker exec ckad-lab-worker crictl images | grep taskpulse
```

**What healthy output looks like:**
- `/tmp/taskpulse-api-1.0.tar` is ~50–60 MB and `tar -tf` lists `oci-layout` and/or `manifest.json`.
- `crictl images | grep taskpulse` prints three rows: `taskpulse-api` (`1.0`), `taskpulse-api` (`2.0`), and `taskpulse-worker` (`1.0`). That proves they are sitting right where `kubelet` will look for them in Module 01!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to confirm all 3 local images, numeric UID `1000`, `APP_VERSION` env vars, `/tmp/taskpulse-api-1.0.tar`, and the `kind` worker node image store:

```bash
cd ~/ckad-lab/modules/00-containers-and-docker
./verify.sh
```

Once every check is green, take a quick look at [solution/solution.md](solution/solution.md) to compare your Dockerfiles and review the "Why Each Line Matters" summary.

### Teach It Back (Quick Active Recall)

Answer these in your own words before clicking to check:

1. **Your coworker built a clean Alpine image ending with `USER appuser`. Locally `docker run` works great, but Kubernetes rejects the Pod with `CreateContainerConfigError` under `runAsNonRoot: true`. Why?**
   <details><summary>Check your explanation</summary>
   <code>kubelet</code> checks the image's <code>USER</code> metadata before starting the container and will not parse <code>/etc/passwd</code> to verify whether <code>appuser</code> is UID 0. Using a numeric UID (<code>USER 1000</code>) proves it is non-root unambiguously.
   </details>

2. **Someone edits one comment line in `server.py`, runs `docker build`, and complains that Docker re-ran `adduser` and took 20 seconds. What's wrong with their Dockerfile?**
   <details><summary>Check your explanation</summary>
   They put <code>COPY server.py</code> <em>above</em> <code>RUN adduser ...</code>. Because Docker caches layers top-to-bottom, any changed layer invalidates every layer below it. Frequently changing code belongs near the bottom.
   </details>

3. **You ran `docker build -t taskpulse-api:2.0 --build-arg APP_VERSION=2.0 ...`, started the container, and `GET /` still reports version `1.0`. What line did you forget in the Dockerfile?**
   <details><summary>Check your explanation</summary>
   You declared <code>ARG APP_VERSION</code> without bridging it into <code>ENV APP_VERSION=${APP_VERSION}</code>. <code>ARG</code> disappears after the build finishes; only <code>ENV</code> survives into the running container.
   </details>

**Up next →** In **Module 01**, we stop running `docker run` by hand and hand our three images over to Kubernetes — learning how **Pods** work, how to read and write Kubernetes YAML comfortably, and how to move fast with `kubectl`.
