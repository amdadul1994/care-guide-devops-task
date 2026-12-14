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
Runs on pushes to `main` (deploys to `staging`), `v*.*.*` tags (deploys to `production`), and manual `workflow_dispatch`:
- **Multi-architecture build:** Uses QEMU + Docker Buildx to build `linux/amd64` and `linux/arm64` images with GitHub Actions layer caching (`type=gha`)
- **Immutable tagging (no `latest`):** Tags images with both the Git commit SHA (`sha-<short>` and full SHA) and semantic version (`package.json` `version` on `main`, plus SemVer tag patterns on `v*.*.*` tags)
- **Registry push:** Pushes to private Amazon ECR (`319225353639.dkr.ecr.ap-southeast-2.amazonaws.com/careguide`) in region `ap-southeast-2`
- **EC2 Deployment, Smoke Test & Auto-Rollback:** Runs [`.github/scripts/deploy-ec2-ssm.sh`](.github/scripts/deploy-ec2-ssm.sh) via AWS SSM (`AWS-RunShellScript`) to pull the new image, restart `careguide-app`, verify `GET /health` returns HTTP `200` (`"status":"ok"`), and automatically roll back to the previous image tag if the health check fails.

#### Required GitHub Secrets & Variables
| Name | Kind | Required | Purpose |
| --- | --- | --- | --- |
| `AWS_ROLE_ARN` | Secret or Variable | Preferred (OIDC) | IAM role ARN trusted by GitHub OIDC (`id-token: write`) with ECR push and SSM/EC2 deploy permissions |
| `AWS_ACCESS_KEY` | Secret | Fallback if no OIDC | IAM user access key ID (never hardcode in workflows or `.tf` files) |
| `AWS_SECRET_KEY` | Secret | Fallback if no OIDC | IAM user secret access key |
| `EC2_INSTANCE_ID` | Variable | Optional | Explicit EC2 instance ID override; if omitted, the workflow discovers the running instance tagged `Project=careguide,Environment=<env>` |
| `AUTO_DEPLOY` | Variable | Optional | Set to `'false'` to skip the `deploy` job after pushing to ECR |

#### CI/CD Run Screenshots (Build, ECR Push & SSM Deploy to EC2)
Verified GitHub Actions run showing both **Multi-Arch Build & Push to Amazon ECR** and **Deploy to EC2 via SSM (staging)** passing:

1. **Workflow Run & Job Setup:**
   ![GitHub Actions CI/CD Overview](screenshot/github-cicd-1.png)
2. **AWS Authentication, ECR Login, QEMU & Buildx Setup:**
   ![GitHub Actions ECR Login and Buildx](screenshot/github-cicd-2.png)
3. **Metadata Tagging (`1.0.0` + Git SHA) & Multi-Arch (`linux/amd64`, `linux/arm64`) Push:**
   ![GitHub Actions Multi-Arch Build and Push](screenshot/github-cicd-3.png)
4. **Post-Push Cache & Cleanup:**
   ![GitHub Actions Post-Push Cleanup](screenshot/github-cicd-4.png)

## Infrastructure as Code (Terraform)

All Terraform files are located under [`.terraform/`](.terraform/):
- [`.terraform/versions.tf`](.terraform/versions.tf) — Terraform `>= 1.10.0`, AWS provider `~> 5.80`, and encrypted S3 remote backend with native S3 lockfile locking (`use_lockfile = true`)
- [`.terraform/main.tf`](.terraform/main.tf) — Default VPC lookup, Security Group allowing ports `22`, `80`, `443`, and `8080`, least-privilege EC2 IAM instance profile (ECR pull + CloudWatch Logs write + `AmazonSSMManagedInstanceCore`), CloudWatch Log Group with configurable retention, and IMDSv2-enforced EC2 instance with key pair `care-guide-ssh-key`
- [`.terraform/variables.tf`](.terraform/variables.tf) & [`.terraform/outputs.tf`](.terraform/outputs.tf) — Environment-parameterized inputs and outputs (`instance_id`, `public_ip`, `health_check_url`, etc.)
- [`.terraform/templates/user_data.sh.tpl`](.terraform/templates/user_data.sh.tpl) — EC2 bootstrap script installing Docker, configuring `awslogs` CloudWatch logging, and running the application container
- [`.terraform/environments/staging.tfvars`](.terraform/environments/staging.tfvars) & [`.terraform/environments/production.tfvars`](.terraform/environments/production.tfvars) — Staging and production variable files
- [`.terraform/bootstrap-backend.sh`](.terraform/bootstrap-backend.sh) — Helper script to create the versioned, encrypted S3 state bucket (`terraform-bucket-<account_id>-<region>` by default, or `TF_STATE_BUCKET`) and write `backend/staging.hcl` / `backend/production.hcl`

### Provisioning Staging or Production
```bash
# 1. Export AWS credentials locally (never commit credential files)
export AWS_ACCESS_KEY_ID=$(awk -F': ' '/Access key ID/{gsub(/\r| /, "", $2); print $2}' terraform_user_accessKeys.txt)
export AWS_SECRET_ACCESS_KEY=$(awk -F': ' '/Secret access key/{gsub(/\r| /, "", $2); print $2}' terraform_user_accessKeys.txt)
export AWS_DEFAULT_REGION=ap-southeast-2

# 2. Bootstrap the S3 remote state bucket (one-time)
#    Defaults to terraform-bucket-<account_id>-<region>; override with TF_STATE_BUCKET if desired
bash .terraform/bootstrap-backend.sh

# 3. Initialize, plan, and apply for staging
terraform -chdir=.terraform init -reconfigure -backend-config=backend/staging.hcl
terraform -chdir=.terraform plan -var-file=environments/staging.tfvars
terraform -chdir=.terraform apply -var-file=environments/staging.tfvars

# (Optional) Provision production with isolated S3 state
terraform -chdir=.terraform init -reconfigure -backend-config=backend/production.hcl
terraform -chdir=.terraform plan -var-file=environments/production.tfvars
terraform -chdir=.terraform apply -var-file=environments/production.tfvars

# (Optional) Tear down an environment when finished testing
terraform -chdir=.terraform destroy -var-file=environments/staging.tfvars
```

### Staging Plan Verification
Verified `terraform init` (S3 backend `staging/terraform.tfstate` with lockfile state locking) and `terraform plan` against the live `staging` infrastructure (`i-0abcb5955e8cef276`, `sg-0e9351389cc16f73f`, `/aws/ec2/careguide-staging`):

![Terraform Plan Staging](screenshot/terraform-plan-staging.png)

## Kubernetes Deployment (Minikube + Kustomize)

All Kubernetes manifests are organized under [`k8s/`](k8s/) using Kustomize:
- [`k8s/namespace.yaml`](k8s/namespace.yaml) — `careguide` namespace enforcing Pod Security Standards (`restricted`)
- [`k8s/configmap.yaml`](k8s/configmap.yaml) — Non-sensitive runtime environment variables (`NODE_ENV`, `PORT`, `LOG_LEVEL`, `ENVIRONMENT`, `SERVICE_NAME`, `SHUTDOWN_TIMEOUT_MS`)
- [`k8s/secret.example.env`](k8s/secret.example.env) — Template for sensitive values (real secrets are **never** committed in plain text; `k8s/.secret.env` is gitignored)
- [`k8s/deployment.yaml`](k8s/deployment.yaml) — `2` replicas, `RollingUpdate` (`maxSurge: 1`, `maxUnavailable: 0`), `/health` liveness and readiness probes, CPU/memory requests (`100m`/`64Mi`) and limits (`500m`/`256Mi`), `preStop` drain hook, non-root `securityContext` (`uid=1000`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`), and `readOnlyRootFilesystem: true`
- [`k8s/service.yaml`](k8s/service.yaml) — `ClusterIP` Service exposing port `80` → `8080`
- [`k8s/ingress.yaml`](k8s/ingress.yaml) — NGINX Ingress routing `careguide.local` → `service/careguide`
- [`k8s/hpa.yaml`](k8s/hpa.yaml) — `HorizontalPodAutoscaler` (`autoscaling/v2`) scaling `2`–`6` replicas at `70%` average CPU utilization
- [`k8s/pdb.yaml`](k8s/pdb.yaml) — `PodDisruptionBudget` (`minAvailable: 1`)
- [`k8s/kustomization.yaml`](k8s/kustomization.yaml) — Kustomize entrypoint

### Secrets Handling Approach
No plain-text Kubernetes `Secret` YAML is stored in Git. Before applying the manifests, create `careguide-secrets` directly in the cluster (either via `--from-literal` or from a gitignored `k8s/.secret.env` copied from [`k8s/secret.example.env`](k8s/secret.example.env)):

```bash
kubectl apply -f k8s/namespace.yaml
kubectl create secret generic careguide-secrets -n careguide \
  --from-literal=APP_API_SECRET=local-dev-secret \
  --from-literal=METRICS_SCRAPE_TOKEN=local-metrics-token \
  --dry-run=client -o yaml | kubectl apply -f -
```

### Deploy to Minikube
```bash
# 1. Start Minikube and enable required addons
minikube start --driver=docker --cpus=4 --memory=8192 --disk-size=30g
minikube addons enable metrics-server
minikube addons enable ingress

# 2. Build and load application images into Minikube
docker build --build-arg APP_VERSION=1.0.0 -t care-guide-devops-task:1.0.0 .
docker build --build-arg APP_VERSION=1.1.0 -t care-guide-devops-task:1.1.0 .
minikube image load care-guide-devops-task:1.0.0
minikube image load care-guide-devops-task:1.1.0

# 3. Create Secret (see above) and apply Kustomize manifests
kubectl apply -k k8s/
kubectl rollout status deployment/careguide -n careguide

# 4. Access via Ingress or port-forward
curl -H "Host: careguide.local" "http://$(minikube ip)/health"
# Port-forward alternative:
# kubectl port-forward -n careguide svc/careguide 8080:80
# curl http://127.0.0.1:8080/health
```

### Zero-Downtime Rolling Update & Rollback Verification
Observed commands and output on Minikube (`v1.35.1`) while continuously probing `GET /health` every `0.25s` through the NGINX Ingress:

```bash
MINIKUBE_IP=$(minikube ip)
curl -sS -H "Host: careguide.local" "http://${MINIKUBE_IP}/health"

# Continuous /health probe in background during rolling update (80 requests)
kubectl set image deployment/careguide careguide=care-guide-devops-task:1.1.0 -n careguide
kubectl rollout status deployment/careguide -n careguide --timeout=120s
curl -sS -H "Host: careguide.local" "http://${MINIKUBE_IP}/health"
kubectl rollout history deployment/careguide -n careguide

# Roll back to previous revision
kubectl rollout undo deployment/careguide -n careguide
kubectl rollout status deployment/careguide -n careguide --timeout=120s
curl -sS -H "Host: careguide.local" "http://${MINIKUBE_IP}/health"
kubectl get pods,svc,ingress,hpa -n careguide
```

Observed output:
```text
=== 1. Initial /health (v1.0.0) ===
{"status":"ok","uptimeSeconds":99,"environment":"local-k8s","version":"1.0.0"}
=== 2. Zero-downtime rolling update to 1.1.0 ===
deployment.apps/careguide image updated
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
deployment "careguide" successfully rolled out
Probed 80 requests; non-200 count: 0
=== 3. Verify updated /health (v1.1.0) & rollout history ===
{"status":"ok","uptimeSeconds":17,"environment":"local-k8s","version":"1.1.0"}
deployment.apps/careguide 
REVISION  CHANGE-CAUSE
3         <none>
4         <none>

=== 4. Rollback via kubectl rollout undo ===
deployment.apps/careguide rolled back
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "careguide" rollout to finish: 1 old replicas are pending termination...
deployment "careguide" successfully rolled out
=== 5. Verify rolled-back /health (v1.0.0), pods & HPA ===
{"status":"ok","uptimeSeconds":18,"environment":"local-k8s","version":"1.0.0"}
NAME                             READY   STATUS    RESTARTS   AGE
pod/careguide-7cc8664969-8qg7f   1/1     Running   0          12s
pod/careguide-7cc8664969-c8pf2   1/1     Running   0          20s

NAME                TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)   AGE
service/careguide   ClusterIP   10.96.249.73   <none>        80/TCP    3m57s

NAME                                  CLASS   HOSTS             ADDRESS        PORTS   AGE
ingress.networking.k8s.io/careguide   nginx   careguide.local   192.168.49.2   80      3m57s
```

HPA reading live CPU metrics via `metrics-server` (`kubectl top pods -n careguide` / `kubectl get hpa -n careguide`):
```text
NAME                         CPU(cores)   MEMORY(bytes)
careguide-7cc8664969-q66bj   14m          12Mi
careguide-7cc8664969-qr2sc   10m          12Mi

NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
careguide   Deployment/careguide   cpu: 10%/70%   2         6         2          2m37s
```

### Cleanup on Minikube
```bash
kubectl delete -k k8s/
# Optional: stop Minikube when finished
# minikube stop
```

## Observability Stack (Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor)

The monitoring and logging stack is defined in [`docker-compose.monitoring.yml`](docker-compose.monitoring.yml) alongside [`docker-compose.yml`](docker-compose.yml):

| Component | Image (Pinned) | Purpose | Host Exposure |
| --- | --- | --- | --- |
| `prometheus` | `prom/prometheus:v2.55.1` | Scrapes `app:8080/metrics`, `node-exporter:9100`, `cadvisor:8080`, and self; evaluates alert rules (`15d` / `2GB` retention) | Internal only (`observability` network) |
| `loki` | `grafana/loki:3.1.0` | Stores and indexes container logs with TSDB v13 (`168h` / 7-day retention via compactor) | Internal only (`observability` network) |
| `alloy` | `grafana/alloy:v1.5.1` | Discovers Docker containers, parses app JSON logs, and pushes logs to Loki | Internal only (`observability` network) |
| `node-exporter` | `prom/node-exporter:v1.8.2` | Exports host CPU, memory, disk, and network metrics | Internal only (`observability` network) |
| `cadvisor` | `ghcr.io/google/cadvisor:v0.61.1` | Exports per-container CPU, memory, memory-vs-limit, and network metrics | Internal only (`observability` network) |
| `grafana` | `grafana/grafana:11.4.0` | Pre-provisioned Prometheus/Loki data sources and 3 JSON dashboards | Port `${GRAFANA_PORT:-3000}:3000` |

### Starting the Stack
Grafana admin credentials are required via `.env` (never hardcoded in Compose):

```bash
cp .env.example .env
# Edit .env and set a strong GRAFANA_ADMIN_PASSWORD

docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d --build
```

Access Grafana at `http://localhost:3000` using the `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from `.env`.

### Log Parsing & Low-Cardinality Label Design
In [`monitoring/alloy/config.alloy`](monitoring/alloy/config.alloy), `loki.source.docker` tails container stdout/stderr and `loki.process` unpacks Docker JSON (`stage.docker {}`) and parses application JSON fields (`stage.json`):
- **Promoted to Loki index labels (`stage.labels`):** `level`, `service`, `environment`, `route`, `method`, plus Docker metadata `container`, `compose_service`, and `stream`. Each has a small, bounded set of values, preventing Loki stream explosion.
- **Stored as Loki structured metadata (`stage.structured_metadata`):** `path` (arbitrary `req.originalUrl` values, query strings, or random 404 paths), `statusCode`, and `durationMs`. Storing `path` as structured metadata rather than an index label allows fast filtering in Grafana (`{container="care-guide-devops-task", level="warn"} | path="/missing"`) without unbounded label cardinality, while preserving the full JSON log line for `| json` queries.

### Host Access Mounts & Privileges Justification
- **`node-exporter`** mounts `/:/host:ro,rslave` with `--path.rootfs=/host` (strictly read-only) so it can inspect host filesystems, CPU, and memory statistics without running `privileged: true`.
- **`cadvisor`** requires `privileged: true`, `/dev/kmsg`, and read-only mounts (`/:/rootfs:ro`, `/var/run:/var/run:ro`, `/sys:/sys:ro`, `/sys/fs/cgroup:/sys/fs/cgroup:ro`, `/var/lib/docker/:/var/lib/docker:ro`, `/dev/disk/:/dev/disk:ro`) to read Linux cgroup v2 per-container CPU/memory accounting, resolve Docker container names/labels on Docker 29 `overlayfs`, and collect disk/kernel I/O metrics.
- **`alloy`** mounts `/var/run/docker.sock:/var/run/docker.sock:ro` (read-only) so `discovery.docker` and `loki.source.docker` can discover containers and tail container log streams.

### Alerting Rules & Reasoning ([`monitoring/prometheus/alerts.yml`](monitoring/prometheus/alerts.yml))
| Alert | Condition | `for` | Reasoning |
| --- | --- | --- | --- |
| `AppInstanceDown` | `up{job="careguide-app"} == 0` | `30s` | At a `10s` scrape interval, `30s` equals 3 consecutive failed scrapes—long enough to ignore a brief restart/GC pause while alerting within half a minute on real outages. |
| `AppHighErrorRate` | Error ratio (`http_request_errors_total` / `http_requests_total`) `> 5%` with traffic `> 0.1 req/s` | `2m` | The `0.1 req/s` traffic floor prevents noisy alerts from a single 404 during idle periods; `2m` filters transient client bursts while catching sustained regressions quickly. |
| `AppHighLatencyP95` | `p95` of `http_request_duration_seconds_bucket` `> 0.5s` | `3m` | `500ms` gives early warning well before hitting the `5s` upper histogram bucket or `5s` healthcheck timeout; `3m` smooths brief CPU spikes. |
| `HostDiskUsageHigh` | Root filesystem usage `> 80%` | `5m` | `80%` provides safe lead time to prune Docker images/logs or expand storage before hitting `95%+` exhaustion; `5m` avoids alerting on transient build/cache temp files. |
| `ContainerMemoryNearLimit` | `container_memory_working_set_bytes / container_spec_memory_limit_bytes > 85%` | `2m` | `85%` leaves headroom before Linux OOM-kills the container (`256M` limit on `app`); `2m` confirms sustained memory growth rather than a short spike. |

### Provisioned Dashboards
All three dashboards are provisioned automatically from [`monitoring/grafana/dashboards/`](monitoring/grafana/dashboards/):
1. **Application Observability** ([`application.json`](monitoring/grafana/dashboards/application.json)) — Request rate, error rate %, `p50`/`p95`/`p99` latency, target `up` status, and side-by-side **Loki** error/warning and full application log panels.
2. **Host Metrics (Node Exporter)** ([`host.json`](monitoring/grafana/dashboards/host.json)) — Host CPU % and mode breakdown, memory used/available/total, root disk usage %, disk read/write throughput, and network RX/TX.
3. **Containers (cAdvisor)** ([`containers.json`](monitoring/grafana/dashboards/containers.json)) — Per-container CPU %, memory working set, memory % vs configured limit, and container network I/O.

#### Dashboard Screenshots
- **Application Observability:** ![Application Dashboard](screenshot/grafana-application.png)
- **Host Metrics:** ![Host Dashboard](screenshot/grafana-host.png)
- **Containers (cAdvisor):** ![Containers Dashboard](screenshot/grafana-containers.png)

### Incident Walkthrough: *"An error spike appears on the Application dashboard. How do you find the cause using these tools?"*
1. **Scope the spike on the Application dashboard:** Check the **HTTP Request & Error Rate by Route / Status** panel to see the exact timestamp the spike began, which `route` (`/` vs `/health` vs `/metrics` vs `unmatched`), and which `status_code` (`4xx` client errors vs `5xx` internal errors) is driving the increase, while checking **HTTP Latency Quantiles (p50/p95/p99)** to see if latency spiked simultaneously.
2. **Correlate immediately in the embedded Loki Logs panel:** Look directly below on the **Application Error & Warning Logs (Loki)** panel (`{container="care-guide-devops-task", level=~"warn|error"} | json`) aligned to the same time window. Expand any error log entry to inspect `path`, `statusCode`, `durationMs`, `errorMessage`, and `remoteAddress` (for example, distinguishing a flood of `404` requests to unknown paths from `500` `Unhandled application error` stack/message entries).
3. **Drill down in Grafana Explore (LogQL):** If you need deeper filtering, click **Explore → Loki** and filter by structured metadata or JSON fields without needing high-cardinality labels, e.g. `{container="care-guide-devops-task", level="error"} | json | statusCode="500"` or `{container="care-guide-devops-task", level="warn"} | path=~"/api/.*"`.
4. **Rule out resource exhaustion on Host & Containers dashboards:** Switch to **CareGuide - Containers (cAdvisor)** and **CareGuide - Host Metrics (Node Exporter)** at the same time range to verify whether the error/latency spike coincided with `care-guide-devops-task` approaching its `256Mi` memory limit (OOM/GC pressure), CPU throttling, or host disk/network saturation, and check **Alerting → Alert rules** in Grafana/Prometheus to see which thresholds (`AppHighErrorRate`, `AppHighLatencyP95`, `ContainerMemoryNearLimit`) fired.

## Linux Automation Scripting ([`system_health.sh`](system_health.sh))

[`system_health.sh`](system_health.sh) collects CPU usage (`/proc/stat`), memory usage (`/proc/meminfo`), disk usage across mounted filesystems (`df`), load average (`/proc/loadavg`), and the top 5 processes by RSS memory (`ps`), logs timestamped entries to `health_log.txt` with built-in size-based log rotation, and returns monitoring exit codes (`0` = healthy, `1` = warning, `2` = critical).

### Usage & Flags
```bash
./system_health.sh --help

# Run with custom thresholds (defaults: --cpu 90 --mem 85 --disk 80)
./system_health.sh --disk 80 --cpu 90 --mem 85

# Output structured JSON (also appends JSON line to health_log.txt)
./system_health.sh --json --log-file /var/log/careguide/health_log.txt
```

- **Configurable thresholds:** `--cpu`, `--mem`, `--disk` (warning) and `--crit-cpu`, `--crit-mem`, `--crit-disk` (critical; defaults `95`/`95`/`90`).
- **Log rotation:** `--max-log-bytes` (default `1048576` / 1 MiB) and `--log-keep` (default `5` rotated files: `health_log.txt.1`..`.5`).

### Scheduling Every 5 Minutes

#### Option A: systemd Service + Timer (Recommended)
Unit files are provided under [`deploy/systemd/system-health.service`](deploy/systemd/system-health.service) and [`deploy/systemd/system-health.timer`](deploy/systemd/system-health.timer) (`SuccessExitStatus=0 1 2` prevents systemd from marking warning/critical exit codes as unit failures):

```bash
sudo install -m 0755 system_health.sh /usr/local/bin/system_health.sh
sudo mkdir -p /var/log/careguide
sudo cp deploy/systemd/system-health.service deploy/systemd/system-health.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
sudo systemctl list-timers system-health.timer
```

#### Option B: Cron Entry
A ready-to-use cron file is provided at [`deploy/cron/system-health.cron`](deploy/cron/system-health.cron):

```cron
*/5 * * * * root /usr/local/bin/system_health.sh --disk 80 --cpu 90 --mem 85 --log-file /var/log/careguide/health_log.txt >/dev/null 2>&1
```
Install with:
```bash
sudo install -m 0755 system_health.sh /usr/local/bin/system_health.sh
sudo mkdir -p /var/log/careguide
sudo install -m 0644 deploy/cron/system-health.cron /etc/cron.d/system-health
```
