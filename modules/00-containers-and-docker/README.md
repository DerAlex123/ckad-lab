# Module 00 — Containers & Docker Foundations

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — building OCI images, non-root runtime contracts, image archives, and cluster image loading.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

---

## The Problem Today

Imagine you just wrote **TaskPulse** — two tiny Python scripts sitting in [`../../app/api/server.py`](../../app/api/server.py) and [`../../app/worker/worker.py`](../../app/worker/worker.py). On your laptop, `python3 server.py` works on the first try. Then you hand it to a teammate on Ubuntu 20.04 with Python 3.8, a missing `/data` directory, and something else already squatting on port 8080. Everything breaks.

You *could* ship a whole Virtual Machine with its own 2 GB guest operating system and kernel just to run a 100-line Python script. Or you can use the trick Linux already has built into its own kernel: **containers**.

### The 10-Second Mental Model

> [!NOTE]
> **Vocabulary Box — Core Container Terms**
> - **Container** — A normal Linux process isolated from the rest of your machine. Unlike a Virtual Machine, it shares your host's Linux kernel and starts in milliseconds.
> - **Image (OCI Image)** — A read-only blueprint (following the open OCI standard) containing your app code, runtime (like Python), and startup settings. You launch running *containers* from an *image*.
> - **Namespace** — A Linux kernel wall that gives a process its own private view of process IDs (`pid`), network ports (`net`), root filesystem (`mnt` / `rootfs`), and hostname (`uts`).
> - **cgroup (Control Group)** — A Linux kernel resource cap limiting how much CPU and RAM a container can consume, so one runaway app can't starve the host.
> - **`overlay2` / Image Layer** — How Docker stacks read-only filesystem snapshots (**image layers**) underneath one temporary, erasable top sheet (**writable container layer**) that vanishes when the container is deleted.
> - **`kind` (Kubernetes in Docker)** — A local practice tool that runs entire Kubernetes cluster nodes inside Docker containers right on your machine.

Forget the myth that a container is a "tiny VM." **A container is just a normal Linux process** running directly on your host kernel, wearing three pieces of gear:

1. **Noise-canceling headphones (Namespaces):** The process gets its own private view of PIDs (`pid`), network interfaces and ports (`net`), root filesystem (`mnt`), and hostname (`uts`). It genuinely thinks it is PID 1 on a brand-new machine.
2. **A hardware budget cap (cgroups v2):** The Linux kernel caps how much CPU and RAM it's allowed to burn, so one runaway script can't starve the host.
3. **A glass-top notebook (`overlay2`):** Underneath sit read-only stacked pages (your **image layers**). On top sits a single erasable scratch sheet (the **writable container layer**). Delete the container, and anything scribbled on that top sheet vanishes.

```text
  [ Writable scratch sheet ]   <-- Ephemeral! Gone when the container stops/is removed
  ==========================
  [ Layer 4: server.py     ]   <-- Changes often (keep near the bottom!)
  [ Layer 3: appuser, /app ]   <-- Rarely changes (stays cached!)
  [ Layer 2: Python 3.12   ]   <-- Shared across all TaskPulse images
  [ Layer 1: Alpine Linux  ]   <-- ~7 MB base rootfs
```

> **Before we touch anything**, spin up a clean workspace for Module 00:
> ```bash
> cd ~/ckad-lab/modules/00-containers-and-docker
> ./setup.sh
> ```
> **Golden rule of the lab:** Build everything yourself using the templates in `starter/`. Save `solution/solution.md` until *after* `./verify.sh` goes green!

---

## Part 1: Blueprints, Layers & Building `taskpulse-api`

> [!NOTE]
> **Vocabulary Box — Dockerfile Directives & Build Concepts**
> - **`Dockerfile`** — A plain-text recipe file telling Docker step-by-step how to assemble a container image.
> - **Build Context** — The local folder you pass to `docker build` (e.g., `../../app/api`). Instructions like `COPY` can only see files inside this folder.
> - **`FROM`** — The first line of a stage; picks the starting base image to build on top of (e.g., `python:3.12-alpine`).
> - **`RUN`** — Executes a shell command *during the build* (like creating users or folders) and saves the result as a new image layer.
> - **`COPY`** — Copies files from your local build context into the image filesystem.
> - **`WORKDIR`** — Sets the default working directory inside the image (like running `cd`, creating the folder if it doesn't exist yet).
> - **`ARG` (Build Argument)** — A temporary variable passed in *only while building the image* (`docker build --build-arg KEY=VAL`). Once the build finishes, `ARG` disappears.
> - **`ENV` (Environment Variable)** — A permanent `KEY=VAL` setting baked *into* the image so your running app (`os.environ`) can read it later.
> - **`USER` (UID/GID)** — Sets which Linux user runs the container process. Always use a numeric **UID** (User ID, e.g., `1000`) and **GID** (Group ID) instead of a name so Kubernetes can verify it isn't root (`0`).
> - **`EXPOSE`** — Documentation metadata recording which network port your app listens on inside the container (it does *not* publish the port by itself).
> - **`ENTRYPOINT`** — The fixed program that always runs when the container starts. Always use JSON-array **exec form** (`["python3", "/app/server.py"]`) so your app runs directly as PID 1.
> - **`SIGTERM` / `SIGKILL`** — Linux process signals. `SIGTERM` politely asks an app to save state and exit; `SIGKILL` immediately kills it if it ignores `SIGTERM`.
> - **`kubelet`** — The Kubernetes worker-node agent that checks image settings (like `USER`) and actually starts your containers on a cluster node.
> - **Multi-Stage Build** — A Dockerfile with multiple `FROM` blocks: compile your code in a big build stage (`AS builder`), then `COPY --from=builder` only the finished binary into a tiny final image.

A `Dockerfile` is a recipe that builds those read-only layers from top to bottom. Every `RUN` or `COPY` creates a new layer, and Docker caches each layer as long as nothing above it changed. That's why smart Dockerfiles create users and directories *first*, and `COPY` your constantly changing source code *last* — so a one-line edit in `server.py` rebuilds in half a second instead of re-running everything.

Two subtle details trip up almost every Kubernetes beginner on their first Dockerfile, so let's defuse them right now:

**Trap 1: Build-time `ARG` vanishes before your app ever wakes up.**
An `ARG` only exists while `docker build` is running. Once the image is built, `ARG` disappears. If Python needs `os.environ["APP_VERSION"]` at runtime, you have to hand the baton from `ARG` to `ENV`:

```dockerfile
❌ Broken (Python never sees APP_VERSION at runtime)
ARG APP_VERSION=1.0

✅ Fixed (baked into the image's runtime environment)
ARG APP_VERSION=1.0
ENV APP_VERSION=${APP_VERSION}
```

**Trap 2: Kubernetes hates usernames in `USER`.**
Later in Kubernetes, security policies enforce `runAsNonRoot: true`. Before starting your container, `kubelet` checks the image's `USER` metadata — and it refuses to crack open `/etc/passwd` to guess whether `"appuser"` is secretly UID `0` (root).

```dockerfile
❌ Broken in Kubernetes with runAsNonRoot: true  -->  CreateContainerConfigError
USER appuser

✅ Fixed (unambiguously non-root to kubelet)
USER 1000
```

> **Wait — why not just use `ENTRYPOINT python3 /app/server.py` without the square brackets?**
> Without brackets (shell form), Docker secretly wraps your command in `/bin/sh -c "..."`. That makes `/bin/sh` PID 1 instead of Python. When Kubernetes sends `SIGTERM` to gracefully shut down your Pod, `/bin/sh` swallows the signal and Kubernetes has to wait 30 seconds and brutally `SIGKILL` your app. Always use JSON array **exec form**: `["python3", "/app/server.py"]`.

> **Quick CKAD Side-Note — Multi-Stage Builds:**
> TaskPulse uses only the Python standard library (zero pip packages), so one lean `python:3.12-alpine` stage is already tiny. For compiled apps (Go, Rust, C extensions), CKAD expects you to know **multi-stage builds**: compile in stage 1 (`FROM golang:1.23 AS builder`), then start a fresh tiny stage 2 (`FROM alpine:3.20`) and pull only the finished binary over with `COPY --from=builder /src/app /app`.

### Mission 1: Author `Dockerfile.api` & Build `1.0` and `2.0`

> [!NOTE]
> **Vocabulary Box — `docker build` & Inspection Flags**
> - **`-t <name>:<tag>`** — Names and versions the image you build (e.g., `taskpulse-api:1.0`).
> - **`-f <file>`** — Points `docker build` to a specific Dockerfile path instead of looking for a default file named `Dockerfile`.
> - **`--build-arg KEY=VAL`** — Feeds a value into a Dockerfile `ARG` during the build (e.g., `--build-arg APP_VERSION=2.0`).
> - **`docker history` / `docker image inspect`** — `history` lists every layer inside an image; `image inspect` prints the image's baked-in metadata (`User`, `Env`, `Entrypoint`, `Cmd`).

Copy `starter/Dockerfile.api.starter` to `Dockerfile.api` right here in this module directory, fill in the TODOs, and build **two** images using the build context `../../app/api` (`~/ckad-lab/app/api`):

- **Image tags:** `taskpulse-api:1.0` (default version) and `taskpulse-api:2.0` (built with `--build-arg APP_VERSION=2.0`)
- **Base image:** `python:3.12-alpine`
- **Version wiring:** `ARG APP_VERSION=1.0` bridged into `ENV APP_VERSION=${APP_VERSION}`
- **Non-root user & folders:** Create group/user `appuser` with UID/GID `1000`, create `/app` and `/data` owned by `1000:1000`, and switch to numeric `USER 1000`
- **App code:** Copy `server.py` into `/app/server.py` (owned by `1000:1000`)
- **Runtime contract:** `EXPOSE 8080` and exec-form `ENTRYPOINT ["python3", "/app/server.py"]`

> **Before You Run It — Predict!**
> When you build `taskpulse-api:2.0` right after `1.0` with `--build-arg APP_VERSION=2.0`, will Docker re-run `adduser` and `mkdir`, or will those steps say `CACHED`? (Hint: it depends on *where* you placed `ARG APP_VERSION`!)

<details>
<summary>Stuck? Open a nudge</summary>

- Alpine uses BusyBox `addgroup`/`adduser`, not Debian's `useradd`. Check flags with `docker run --rm python:3.12-alpine adduser --help`.
- Creating UID/GID 1000 on Alpine looks like: `addgroup -g 1000 appuser && adduser -D -u 1000 -G appuser appuser`.
- Do all `adduser`, `mkdir -p /app /data`, and `chown -R 1000:1000 /app /data` *before* switching to `USER 1000`.
- Remember `docker build` takes `-f Dockerfile.api` and the build context `../../app/api` separately:
  `docker build -t taskpulse-api:1.0 -f Dockerfile.api ../../app/api`
  `docker build -t taskpulse-api:2.0 --build-arg APP_VERSION=2.0 -f Dockerfile.api ../../app/api`

</details>

#### Watch What's Happening Under the Hood

Inspect the layers and the OCI config metadata Docker just baked into both images:

```bash
docker history taskpulse-api:1.0
docker image inspect taskpulse-api:1.0 --format 'User={{.Config.User}} Env={{.Config.Env}}'
docker image inspect taskpulse-api:2.0 --format 'User={{.Config.User}} Env={{.Config.Env}}'
```

You should see `User=1000` on both, `APP_VERSION=1.0` in the first, and `APP_VERSION=2.0` in the second. Notice how `docker history` shows every layer you created — and notice whether your `2.0` build reused the cached user-creation layer!

---

## Part 2: `ENTRYPOINT` + `CMD` — Making One Worker Do Three Jobs

> [!NOTE]
> **Vocabulary Box — `CMD` & Ephemeral Runs**
> - **`CMD`** — The default arguments (or fallback command) for a container. Unlike `ENTRYPOINT`, anything you type after the image name in `docker run` replaces `CMD`.
> - **`ENTRYPOINT` + `CMD` Together** — Putting the fixed program in `ENTRYPOINT` and its default flags in `CMD` lets one image behave like a flexible CLI tool (pass new flags at runtime without rebuilding).
> - **`docker run --rm`** — Tells Docker to automatically delete the container the instant it exits, keeping your machine free of leftover stopped containers.

TaskPulse also has a batch utility, [`../../app/worker/worker.py`](../../app/worker/worker.py), that supports three flags: `--mode=seed`, `--mode=process`, and `--mode=report`. We don't want to build three separate Docker images just to pass different CLI flags.

Here's the cleanest pattern in Docker: split the **fixed executable** (`ENTRYPOINT`) from its **default flags** (`CMD`).

- `ENTRYPOINT ["python3", "/app/worker.py"]` — always runs Python on `worker.py`.
- `CMD ["--mode=process"]` — the default flag if nobody passes anything else.

Now watch the magic: if you run `docker run --rm taskpulse-worker:1.0 --mode=report`, anything you type after the image name **replaces `CMD`** and gets handed straight to `ENTRYPOINT`. (Remember this! In Module 01, Kubernetes maps `ENTRYPOINT` -> `command` and `CMD` -> `args`.)

### Mission 2: Author `Dockerfile.worker` & Build `taskpulse-worker:1.0`

Copy `starter/Dockerfile.worker.starter` to `Dockerfile.worker` and build `taskpulse-worker:1.0` from build context `../../app/worker`:

- **Base image:** `python:3.12-alpine`
- **Non-root user & folders:** Create `appuser` (UID/GID `1000`), prepare `/app` and `/data` owned by `1000:1000`, switch to numeric `USER 1000`
- **App code:** Copy `worker.py` into `/app/worker.py` (owned by `1000:1000`)
- **Runtime contract:** `ENTRYPOINT ["python3", "/app/worker.py"]` and `CMD ["--mode=process"]`

<details>
<summary>Stuck? Open a nudge</summary>

This Dockerfile is almost identical to `Dockerfile.api`, minus `ARG`/`ENV`/`EXPOSE`, plus `CMD ["--mode=process"]` right after `ENTRYPOINT`. Build with:
`docker build -t taskpulse-worker:1.0 -f Dockerfile.worker ../../app/worker`

</details>

#### Watch What's Happening Under the Hood

Inspect the runtime contract and test overriding `CMD` on the fly:

```bash
docker image inspect taskpulse-worker:1.0 --format 'User={{.Config.User}} Entrypoint={{.Config.Entrypoint}} Cmd={{.Config.Cmd}}'
docker run --rm taskpulse-worker:1.0 --mode=process --sleep=1
docker run --rm taskpulse-worker:1.0 --mode=report
```

Same image, totally different behavior — without rebuilding a single byte.

---

## Part 3: Kick the Tires on a Live Container

> [!NOTE]
> **Vocabulary Box — Running & Inspecting Live Containers (`docker run` Flags)**
> - **`-d` (Detached Mode)** — Starts the container in the background and gives your terminal prompt back instead of locking onto its output.
> - **`-p <host>:<container>` (Port Publishing)** — Forwards traffic from a port on your machine (`18080`) into a port inside the container's private network (`8080`).
> - **`--name`** — Gives your container a readable name (`taskpulse-api-test`) instead of a random generated name.
> - **`docker exec`** — Runs an extra command (such as `id`) *inside* an already-running container's isolated namespaces.
> - **`docker logs`** — Prints everything the container's main process wrote to standard output (`stdout`) and standard error (`stderr`).
> - **`docker rm -f` / `docker ps -a`** — `rm -f` force-stops and deletes a container in one step; `ps -a` lists all containers (both running and stopped).

Before handing `taskpulse-api:1.0` to Kubernetes, let's run it directly with Docker and peek inside its isolated namespaces. When you pass `-p 18080:8080`, Docker punches a port-forwarding tunnel from port `18080` on your host into port `8080` inside the container's private network namespace. When you run `docker exec`, Docker drops a second process right inside the container's existing namespaces.

### Mission 3: Run, Poke, Inspect, and Clean Up `taskpulse-api-test`

1. Start `taskpulse-api:1.0` detached (`-d`) named `taskpulse-api-test`, mapping host port `18080` -> container port `8080`.
2. Curl `http://127.0.0.1:18080/` and `http://127.0.0.1:18080/healthz`.
3. Run `id` inside the live container via `docker exec` to confirm it's really UID `1000`.
4. Read its stdout logs via `docker logs`.
5. Stop and remove `taskpulse-api-test` cleanly so no stray container is left behind.

<details>
<summary>Stuck? Open a nudge</summary>

Use `docker run -d --name taskpulse-api-test -p 18080:8080 taskpulse-api:1.0`, then clean up at the end with `docker rm -f taskpulse-api-test`.

</details>

#### Watch What's Happening Under the Hood

```bash
curl -s http://127.0.0.1:18080/ | jq .
curl -s http://127.0.0.1:18080/healthz | jq .
docker exec taskpulse-api-test id
docker logs taskpulse-api-test
```

Check the output: `/` returns `"version": "1.0"`, `/healthz` returns `{"status": "ok"}`, and `id` prints `uid=1000(appuser)`. And notice the `"hostname"` field in `/` — that's the container's random ID from its isolated `uts` namespace! Once you've confirmed everything, remove the container and check `docker ps -a` to be sure it's gone.

---

## Part 4: Shipping Images Without a Registry (Export & Load Into `kind`)

> [!NOTE]
> **Vocabulary Box — Image Archives, `containerd` & Loading Into `kind`**
> - **Container Registry** — A remote server (like Docker Hub) that stores container images so other machines can download them over the network.
> - **Image Archive (`.tar`)** — A single portable tar file bundling an image's layers, tags, and metadata so you can hand it off offline without a registry.
> - **`docker save` vs. `docker export`** — `docker save` archives a complete **image** (preserving all layers, `ENV`, `USER`, and `ENTRYPOINT`); `docker export` only dumps a **container's** flat files and strips all image metadata.
> - **`containerd` (and `crictl`)** — The container runtime running inside each Kubernetes node that stores images and launches containers for `kubelet`. `crictl` is the CLI used inside a node to inspect `containerd`.
> - **`kind load docker-image`** — Copies a locally built image from your host's Docker engine directly into the `containerd` image store inside your `kind` cluster nodes.

On the real CKAD exam, you often won't push to Docker Hub. Instead, you'll be asked to **export an image to a `.tar` file** — and in our local lab, we also need to move our images into our `kind` Kubernetes cluster.

Wait: why can't `kind` already see the images you just built? Because your host Docker daemon and the `kind` Kubernetes worker nodes have **two completely separate image stores** (`containerd` inside each `kind` node container). Building locally puts images on your host, not inside the cluster!

> **Before You Run It — Predict!**
> Docker has *two* tar-creating commands: `docker save` and `docker export`. If you use the wrong one, `verify.sh` will complain that `manifest.json` / `oci-layout` is missing and `ENTRYPOINT`/`ENV`/`USER` are gone. Which one preserves a full **image** with layers and metadata, and which one just flattens a **container's** filesystem?

```bash
❌ Wrong for CKAD image archives (flattens a container filesystem, strips ENV/USER/ENTRYPOINT)
docker export <container> > archive.tar

✅ Right (serializes the full OCI/Docker image with layers, tags, and config)
docker save -o /tmp/taskpulse-api-1.0.tar taskpulse-api:1.0
```

### Mission 4: Export an OCI Archive & Load All 3 Images Into `kind`

1. Export `taskpulse-api:1.0` as an OCI/Docker image archive to **`/tmp/taskpulse-api-1.0.tar`**.
2. Load all three images into the `ckad-lab` `kind` cluster:
   - `taskpulse-api:1.0`
   - `taskpulse-api:2.0`
   - `taskpulse-worker:1.0`

<details>
<summary>Stuck? Open a nudge</summary>

- Check `docker save --help` for the `-o` flag.
- Check `kind load docker-image --help` — you can pass `--name ckad-lab` and list all three image tags in one go!

</details>

#### Watch What's Happening Under the Hood

Peek inside the tar archive, then step *inside* the `kind` worker node to see `containerd`'s image store directly:

```bash
ls -lh /tmp/taskpulse-api-1.0.tar
tar -tf /tmp/taskpulse-api-1.0.tar | head -n 15

# Ask containerd inside the kind worker node what images it now holds!
docker exec ckad-lab-worker crictl images | grep taskpulse
```

Seeing all three `taskpulse-*` images in `crictl images` proves they're sitting right where `kubelet` will look for them in Module 01.

---

## Verify & Lock It In

Run the automated verifier to check all 3 local images, numeric UID `1000`, `APP_VERSION` env vars, the `/tmp/taskpulse-api-1.0.tar` archive, and the `kind` worker node image store:

```bash
cd ~/ckad-lab/modules/00-containers-and-docker
./verify.sh
```

Once every check is green, compare your Dockerfiles with [solution/solution.md](solution/solution.md) to see if there's any trick you want to adopt.

### Teach It Back (Quick Active Recall)

Answer these in your own words before peeking:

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

**Up next →** In **Module 01**, we stop running `docker run` by hand and hand our three images over to Kubernetes — learning how **Pods** work and how to fly through YAML at CKAD exam speed.
