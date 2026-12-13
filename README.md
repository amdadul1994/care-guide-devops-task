# Care Guide DevOps Task

A production-ready Node.js web service featuring health checks, Prometheus instrumentation, environment-based configuration, structured JSON logging to stdout, graceful `SIGTERM` shutdown, a hardened multi-stage Alpine Docker build, and a local `docker-compose.yml` setup.

## Features & Endpoints

- `GET /` — Returns service metadata:
  ```json
  {
    "message": "Hello from DevOps Task!",
    "status": "running",
    "version": "1.0.0"
  }
  ```
- `GET /health` — Liveness and readiness check. Returns `200 OK` (`{"status":"ok",...}`) while healthy and `503 Service Unavailable` (`{"status":"shutting_down",...}`) once `SIGTERM`/`SIGINT` triggers graceful shutdown.
- `GET /metrics` — Exposes Prometheus-format metrics via `prom-client`, including:
  - `http_requests_total` (counter labeled by `method`, `route`, `status_code`)
  - `http_request_errors_total` (counter for `4xx`/`5xx` responses labeled by `method`, `route`, `status_code`)
  - `http_request_duration_seconds` (latency histogram with buckets from `0.005s` to `5s`)
  - Default Node.js process & runtime metrics (`process_*`, `nodejs_*`)

## Configuration

All configuration is read from environment variables (see [`.env.example`](.env.example)):

| Variable | Default | Description |
| --- | --- | --- |
| `PORT` | `8080` | HTTP server listening port (`0`–`65535`) |
| `LOG_LEVEL` | `info` | Minimum structured log level (`debug`, `info`, `warn`, `error`) |
| `ENVIRONMENT` | `development` | Environment name (`APP_ENV` / `NODE_ENV` fallbacks supported) |
| `APP_VERSION` | `package.json` `version` (`1.0.0`) | Application version exposed in `/`, `/health`, and logs |
| `SERVICE_NAME` | `care-guide-devops-task` | Service identifier included in JSON log records |
| `SHUTDOWN_TIMEOUT_MS` | `10000` | Maximum time in milliseconds to drain connections on `SIGTERM`/`SIGINT` |

## Local Development & Tests

Requirements: Node.js `>= 20.0.0`

```bash
npm install
npm test
npm start
```

Unit tests use Node's built-in test runner (`node --test`) in [`test/app.test.js`](test/app.test.js) and cover configuration validation, structured JSON logging, all HTTP endpoints (`/`, `/health`, `/metrics`, 404/500 error handling), and `SIGTERM` graceful shutdown.

## Docker Image

The [`Dockerfile`](Dockerfile) implements:
- **Multi-stage build** (`builder` + minimal `runtime` stages)
- **Pinned base image** by version tag and SHA-256 digest (`node:20.20.2-alpine@sha256:fb4cd12c85ee03686f6af5362a0b0d56d50c58a04632e6c0fb8363f609372293`)
- **Non-root execution** (`USER node`, `uid=1000`, `gid=1000`)
- **Built-in `HEALTHCHECK`** probing `/health` with Node's native `fetch`
- **OCI image labels** (`org.opencontainers.image.*`)
- **[`.dockerignore`](.dockerignore)** excluding `.git`, local `node_modules`, tests, docs, and env files

### Final Image Size

Measured with `docker images care-guide-devops-task:1.0.0` and `docker image inspect` after building:
- **Compressed image content size:** `50.3 MB` (`50,308,607` bytes)
- **Uncompressed disk usage:** `205 MB`

Build and run directly with Docker:

```bash
docker build -t care-guide-devops-task:1.0.0 .
docker run --rm -p 8080:8080 -e ENVIRONMENT=local -e LOG_LEVEL=info care-guide-devops-task:1.0.0
```

## Docker Compose

[`docker-compose.yml`](docker-compose.yml) runs the service locally on port `8080` with:
- Health check (`GET http://127.0.0.1:8080/health`)
- Restart policy (`unless-stopped`)
- Resource limits (`0.50` CPU, `256M` memory) and reservations (`0.10` CPU, `64M` memory)
- Read-only root filesystem, dropped Linux capabilities, and `no-new-privileges`

```bash
docker compose up -d --build --wait
curl http://localhost:8080/
curl http://localhost:8080/health
curl http://localhost:8080/metrics
docker compose logs -f
docker compose down
```

## CI/CD Pipeline (GitHub Actions)

Two workflows are configured under `.github/workflows/`:

### 1. Pull Request CI ([`.github/workflows/pr-ci.yml`](.github/workflows/pr-ci.yml))
Runs on every Pull Request and enforces:
- **Code linting:** ESLint via [`eslint.config.js`](eslint.config.js) (`npm run lint`)
- **Unit tests & coverage reporting:** Node.js test runner with coverage (`--experimental-test-coverage`), publishing a summary to the GitHub Actions job summary and uploading `coverage/lcov.info` as an artifact
- **Dockerfile & shell script linting:** `hadolint/hadolint-action` against [`Dockerfile`](Dockerfile) and `shellcheck` across any `*.sh` or shell-shebang scripts
- **Container build & Trivy vulnerability scan:** Builds the image with Buildx + GitHub Actions layer caching (`type=gha`) and runs `aquasecurity/trivy-action`, failing the pipeline on any `CRITICAL` vulnerability

### 2. Main Branch CD ([`.github/workflows/main-cd.yml`](.github/workflows/main-cd.yml))
Runs on pushes to `main` (and `v*.*.*` tags):
- **Multi-architecture build:** Uses QEMU + Docker Buildx to build `linux/amd64` and `linux/arm64` images with GitHub Actions layer caching (`type=gha`)
- **Immutable tagging (no `latest`):** Tags images with both the Git commit SHA (`sha-<short>` and full SHA) and semantic version (`package.json` `version` on `main`, plus SemVer tag patterns on `v*.*.*` tags)
- **Registry push:** Pushes to private Amazon ECR (`319225353639.dkr.ecr.ap-southeast-2.amazonaws.com/careguide`) in region `ap-southeast-2`

#### AWS Authentication Setup (GitHub Repository Settings)
The CD workflow supports **GitHub OIDC (recommended)** and falls back to IAM access keys if OIDC is not configured:
- **Preferred (GitHub OIDC):** Set `AWS_ROLE_ARN` in GitHub Repository **Variables** or **Secrets** to an IAM role trusting `token.actions.githubusercontent.com` with Amazon ECR push permissions (`ecr:GetAuthorizationToken`, `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage`).
- **Access Keys fallback:** Set `AWS_ACCESS_KEY` and `AWS_SECRET_KEY` in GitHub Repository **Secrets** (`Settings → Secrets and variables → Actions → Secrets`).
