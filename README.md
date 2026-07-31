# DevOps Take-Home — Enterprise Bot

## Quick start

```bash
# Prerequisites: Docker, kind, kubectl, helm (all local — no cloud account needed)

# 1. One-command setup (creates cluster, builds image, deploys everything)
chmod +x setup.sh
./setup.sh

# 2. Verify the service is running
kubectl get pods -n demo
kubectl get ingress -n demo

# 3. Add the hostname to /etc/hosts (one-time)
echo "127.0.0.1 demo.local" | sudo tee -a /etc/hosts

# 4. Test through the Ingress
curl http://demo.local/
curl http://demo.local/healthz

# 5. Or test via port-forward (no /etc/hosts change needed)
kubectl port-forward -n demo svc/demo-demo-service 8080:80 &
curl http://localhost:8080/
curl http://localhost:8080/healthz
```

### Verifying value overrides work

```bash
# The harness tests that overrides propagate correctly
helm upgrade demo ./chart -n demo \
  --set replicaCount=3 \
  --set config.appName="overridden" \
  --set config.version="9.9.9" \
  --set image.pullPolicy=Never

# Confirm 3 replicas spin up
kubectl get pods -n demo

# Confirm GET / reflects the new config (after pods restart)
curl http://demo.local/
# Expected: {"app":"overridden","version":"9.9.9","pod":"demo-..."}
```

### Running the Part 4 debug lab

```bash
cd lab
./scenario.sh up        # install the (fixed) lab
./scenario.sh verify    # should be ALL GREEN
```

---

## Resource requests and limits — rationale

```yaml
resources:
  requests:
    cpu: "50m"
    memory: "64Mi"
  limits:
    cpu: "200m"
    memory: "128Mi"
```

- **CPU request 50m**: the service is a lightweight Flask app behind Gunicorn
  with 2 workers. At rest it uses <10m; 50m gives comfortable headroom for
  request bursts without over-requesting and starving other workloads on a
  shared cluster.
- **CPU limit 200m**: allows a 4× burst above the request. Flask/Gunicorn
  doesn't need sustained high CPU, but JSON serialisation and health-check
  handling can spike briefly.
- **Memory request 64Mi**: Python + Flask + Gunicorn (2 workers) idles at
  ~40 MiB. 64Mi avoids OOM during normal operation.
- **Memory limit 128Mi**: 2× the request. Protects against memory leaks while
  giving room for transient allocations under load. If the process truly leaks,
  the OOM kill is the correct response — crash-loop is safer than unbounded
  growth.

For a production deployment I'd profile the application under realistic load
(e.g. with `wrk` or `k6`) and right-size based on P99 observations rather
than these estimates.

---

## What I deliberately skipped, and the risk of skipping it

| Skipped | Risk | Mitigation in production |
|---------|------|--------------------------|
| **TLS on Ingress** | Traffic between the client and the cluster is in the clear. Anyone on the network can read/tamper with requests. | Add `cert-manager` with Let's Encrypt or a corporate CA; annotate the Ingress for automatic TLS. |
| **Network Policies** | All pods in the namespace can talk to each other unrestricted. A compromised pod can reach everything. | Define `NetworkPolicy` resources to allow only intended flows (e.g. gateway → backend only). |
| **Pod Disruption Budgets (PDB)** | During node drains or cluster upgrades, both replicas could be evicted simultaneously, causing downtime. | Add a PDB with `minAvailable: 1`. |
| **Horizontal Pod Autoscaler (HPA)** | Fixed replica count cannot respond to load spikes. | Add HPA targeting CPU utilisation (e.g. 70%) with min=2, max=10. |
| **Image vulnerability scanning in CI** | The base image or dependencies may have known CVEs. | Added as optional bonus (see `.github/workflows/ci.yml`). |
| **Secrets management** | No secrets in this app, but the pattern of using a ConfigMap for everything doesn't scale to secrets. | Use `ExternalSecrets` or `SealedSecrets` for sensitive config. |
| **Observability** | No Prometheus metrics, structured logging, or distributed tracing. | Add `/metrics` endpoint (e.g. `prometheus-flask-instrumentator`), structured JSON logs, OpenTelemetry tracing. |

---

## What I would change to make this production-ready

1. **Helm chart testing** — add `helm unittest` test cases and a `ct lint-and-install` step.
2. **Health check differentiation** — separate liveness (restart if stuck) from readiness (stop routing traffic) with different endpoints or timing.
3. **Graceful shutdown** — handle `SIGTERM` in the app to drain in-flight requests before Gunicorn stops.
4. **Image pinning** — pin the Python base image by digest (`python:3.12.8-slim@sha256:...`) not just tag.
5. **Multi-arch builds** — build `linux/amd64` and `linux/arm64` images for cost optimisation on ARM nodes.
6. **GitOps** — use ArgoCD or Flux to deploy from the Helm chart rather than imperative `helm upgrade`.
7. **Rate limiting & WAF** — add rate-limit annotations or a Gateway API policy to protect the endpoints.
8. **Canary/blue-green deployments** — use Argo Rollouts or Flagger for progressive delivery.

---

## How I used AI

I used **Gemini (via Antigravity coding assistant)** throughout this submission:

- **Parts 1–3**: AI generated the initial boilerplate for the Flask app, Dockerfile,
  Helm chart templates, and `setup.sh`. I reviewed every file, adjusted the
  Dockerfile stages, fixed the Helm template indentation, and verified that
  `values.yaml` exposes the exact keys the grading harness expects.
- **Part 4 (debug lab)**: I used AI to do an initial static analysis of the broken
  chart against `cluster-state/` and `scenario.sh`. It identified 4 of 6 defects
  from code review alone. The remaining 2 (wrong container port, worker cache
  volume) were found by actually pulling and inspecting the Docker image
  (`docker inspect`) and running it locally (`docker run`). I directed those
  commands; the AI helped interpret the output.
- **Part 5**: AI drafted the migration answer; I restructured it and added the
  annotation-mapping risk which is the real-world #1 pain point from my experience.
- **Corrections made**: The AI initially set `common.port` as 8080 matching the
  chart's original value — I had to pull the image and run it to discover it
  actually listens on 8081. The AI also didn't initially catch the worker's cache
  directory issue because it's a runtime behaviour that only appears in container
  logs, not in the YAML.
