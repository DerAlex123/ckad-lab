#!/usr/bin/env python3
"""
TaskPulse API — A lightweight, zero-dependency HTTP service built for CKAD labs.

Endpoints:
  GET  /              Service metadata, version, environment, hostname, and greeting message
  GET  /healthz       Liveness probe endpoint (returns 500 if /admin/fail-health was triggered)
  GET  /readyz        Readiness probe endpoint (returns 503 during STARTUP_DELAY_SEC or /admin/unready)
  GET  /tasks         Lists stored tasks from DATA_DIR/tasks.json
  POST /tasks         Appends a task (JSON {"title": "..."}) to DATA_DIR/tasks.json
  GET  /secret-check  Confirms whether API_TOKEN env or SECRET_FILE is loaded (never leaks raw secret)
  POST /admin/fail-health  Simulates a deadlocked/unhealthy process for livenessProbe labs
  POST /admin/unready      Simulates a pod needing traffic drain for readinessProbe labs
  POST /admin/ready        Restores readiness
"""

import json
import os
import socket
import sys
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

START_TIME = time.monotonic()
PORT = int(os.environ.get("PORT", "8080"))
APP_VERSION = os.environ.get("APP_VERSION", "1.0")
APP_ENV = os.environ.get("APP_ENV", "development")
MESSAGE_FILE = os.environ.get("MESSAGE_FILE", "/etc/taskpulse/message.txt")
DATA_DIR = os.environ.get("DATA_DIR", "/data")
LOG_FILE = os.environ.get("LOG_FILE", "")
SECRET_FILE = os.environ.get("SECRET_FILE", "/etc/taskpulse-secret/api-token")
STARTUP_DELAY_SEC = float(os.environ.get("STARTUP_DELAY_SEC", "0"))

STATE = {
    "healthy": True,
    "ready": True,
}


def log_line(msg: str) -> None:
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    line = f"[{ts}] [taskpulse-api v{APP_VERSION}] {msg}"
    print(line, flush=True)
    if LOG_FILE:
        try:
            os.makedirs(os.path.dirname(LOG_FILE), exist_ok=True)
            with open(LOG_FILE, "a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError as exc:
            print(f"[{ts}] WARN failed writing LOG_FILE={LOG_FILE}: {exc}", file=sys.stderr, flush=True)


def read_greeting() -> str:
    if MESSAGE_FILE and os.path.isfile(MESSAGE_FILE):
        try:
            with open(MESSAGE_FILE, "r", encoding="utf-8") as f:
                return f.read().strip()
        except OSError:
            pass
    return os.environ.get("GREETING_MESSAGE", "Welcome to TaskPulse")


def tasks_path() -> str:
    return os.path.join(DATA_DIR, "tasks.json")


def load_tasks() -> list:
    path = tasks_path()
    if not os.path.isfile(path):
        return []
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
            return data if isinstance(data, list) else []
    except (OSError, json.JSONDecodeError):
        return []


def save_tasks(tasks: list) -> None:
    os.makedirs(DATA_DIR, exist_ok=True)
    with open(tasks_path(), "w", encoding="utf-8") as f:
        json.dump(tasks, f, indent=2)


def get_secret_status() -> dict:
    env_token = os.environ.get("API_TOKEN", "")
    file_token = ""
    if SECRET_FILE and os.path.isfile(SECRET_FILE):
        try:
            with open(SECRET_FILE, "r", encoding="utf-8") as f:
                file_token = f.read().strip()
        except OSError:
            pass
    source = "none"
    token = ""
    if env_token:
        source = "env"
        token = env_token
    elif file_token:
        source = "file"
        token = file_token
    return {
        "configured": bool(token),
        "source": source,
        "length": len(token),
    }


class TaskPulseHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args) -> None:
        log_line(f"{self.client_address[0]} {self.command} {self.path} - {fmt % args}")

    def _send_json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        if path in ("/", "/api", "/api/"):
            self._send_json(200, {
                "app": "taskpulse-api",
                "version": APP_VERSION,
                "environment": APP_ENV,
                "hostname": socket.gethostname(),
                "message": read_greeting(),
                "uptime_sec": round(time.monotonic() - START_TIME, 2),
            })
        elif path in ("/healthz", "/api/healthz"):
            if STATE["healthy"]:
                self._send_json(200, {"status": "ok"})
            else:
                self._send_json(500, {"status": "unhealthy"})
        elif path in ("/readyz", "/api/readyz"):
            elapsed = time.monotonic() - START_TIME
            if elapsed < STARTUP_DELAY_SEC:
                self._send_json(503, {"status": "starting", "remaining_sec": round(STARTUP_DELAY_SEC - elapsed, 1)})
            elif not STATE["ready"] or not STATE["healthy"]:
                self._send_json(503, {"status": "not_ready"})
            else:
                self._send_json(200, {"status": "ready"})
        elif path in ("/tasks", "/api/tasks"):
            tasks = load_tasks()
            self._send_json(200, {"count": len(tasks), "tasks": tasks})
        elif path in ("/secret-check", "/api/secret-check"):
            self._send_json(200, get_secret_status())
        else:
            self._send_json(404, {"error": "not_found", "path": path})

    def do_POST(self) -> None:
        path = self.path.split("?", 1)[0]
        if path in ("/tasks", "/api/tasks"):
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            try:
                body = json.loads(raw.decode("utf-8"))
            except json.JSONDecodeError:
                self._send_json(400, {"error": "invalid_json"})
                return
            title = str(body.get("title", "")).strip()
            if not title:
                self._send_json(400, {"error": "missing_title"})
                return
            tasks = load_tasks()
            item = {
                "id": len(tasks) + 1,
                "title": title,
                "created_at": datetime.now(timezone.utc).isoformat(),
            }
            tasks.append(item)
            try:
                save_tasks(tasks)
            except OSError as exc:
                self._send_json(500, {"error": f"storage_error: {exc}"})
                return
            self._send_json(201, item)
        elif path == "/admin/fail-health":
            STATE["healthy"] = False
            log_line("ADMIN triggered unhealthy state")
            self._send_json(200, {"healthy": False})
        elif path == "/admin/unready":
            STATE["ready"] = False
            log_line("ADMIN triggered unready state")
            self._send_json(200, {"ready": False})
        elif path == "/admin/ready":
            STATE["ready"] = True
            log_line("ADMIN restored ready state")
            self._send_json(200, {"ready": True})
        else:
            self._send_json(404, {"error": "not_found", "path": path})


def main() -> None:
    log_line(f"Starting TaskPulse API v{APP_VERSION} (env={APP_ENV}) on 0.0.0.0:{PORT}")
    server = ThreadingHTTPServer(("0.0.0.0", PORT), TaskPulseHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log_line("Shutting down gracefully")
        server.server_close()


if __name__ == "__main__":
    main()
