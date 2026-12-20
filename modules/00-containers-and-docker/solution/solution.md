# Module 00 — Reference Solution Walkthrough

## 1. `Dockerfile.api`

```dockerfile
FROM python:3.12-alpine

ARG APP_VERSION=1.0
ENV APP_VERSION=${APP_VERSION} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN addgroup -g 1000 appuser \
    && adduser -D -u 1000 -G appuser appuser \
    && mkdir -p /app /data \
    && chown -R 1000:1000 /app /data

WORKDIR /app
COPY --chown=1000:1000 server.py /app/server.py

USER 1000
EXPOSE 8080

ENTRYPOINT ["python3", "/app/server.py"]
```

### Why Each Line Matters
- **`FROM python:3.12-alpine`**: Minimal Alpine-based Python image (~50 MB instead of ~1 GB for full Debian Python).
- **`ARG APP_VERSION=1.0` + `ENV APP_VERSION=${APP_VERSION}`**: `ARG` lets us pass `--build-arg APP_VERSION=2.0` at build time; `ENV` bakes that value into the image config so `os.environ.get("APP_VERSION")` in `server.py` reads it at runtime.
- **`PYTHONUNBUFFERED=1`**: Ensures `stdout`/`stderr` flush immediately to `docker logs` and `kubectl logs`.
- **Single chained `RUN` layer**: Combining `addgroup`, `adduser`, `mkdir`, and `chown` into one `RUN` avoids extra unnecessary layers.
- **`COPY --chown=1000:1000`**: Sets file ownership in a single layer rather than duplicating the file in a subsequent `RUN chown`.
- **`USER 1000`**: Uses a **numeric** UID so Kubernetes `securityContext.runAsNonRoot: true` can statically verify non-root execution without inspecting `/etc/passwd`.
- **Exec-form `ENTRYPOINT`**: Runs `python3` directly as PID 1 so `SIGTERM` is delivered cleanly during Pod shutdown.

---

## 2. `Dockerfile.worker`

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

### Why `ENTRYPOINT` + `CMD` Together?
- `ENTRYPOINT` fixes the interpreter + script (`python3 /app/worker.py`).
- `CMD` supplies the default flag (`--mode=process`), which Kubernetes Pods, Jobs, and CronJobs can cleanly override via `args: ["--mode=seed"]` or `args: ["--mode=report"]` without repeating the Python command.

---

## 3. Build, Test, Export & Load Commands

```bash
# Build API v1.0 and v2.0
docker build -t taskpulse-api:1.0 -f solution/Dockerfile.api --build-arg APP_VERSION=1.0 ../../app/api
docker build -t taskpulse-api:2.0 -f solution/Dockerfile.api --build-arg APP_VERSION=2.0 ../../app/api

# Build Worker v1.0
docker build -t taskpulse-worker:1.0 -f solution/Dockerfile.worker ../../app/worker

# Quick live smoke test
docker run -d --name taskpulse-api-test -p 18080:8080 taskpulse-api:1.0
curl -s http://127.0.0.1:18080/
curl -s http://127.0.0.1:18080/healthz
docker exec taskpulse-api-test id
docker logs taskpulse-api-test
docker rm -f taskpulse-api-test

# Save image as OCI/Docker tar archive (CKAD exam pattern)
docker save -o /tmp/taskpulse-api-1.0.tar taskpulse-api:1.0

# Load images into kind cluster containerd store
kind load docker-image taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0 --name ckad-lab
```
