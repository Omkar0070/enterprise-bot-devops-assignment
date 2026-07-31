# Answers — Part 5

## Q1. Migrating ~40 Ingress objects from ingress-nginx (EOL) to Kubernetes Gateway API with no downtime

### Approach

**Phase 1 — Preparation & audit (low risk)**

- Inventory all 40 Ingress objects: hosts, paths, TLS certs, annotations
  (rewrite rules, rate limits, auth snippets, CORS headers). Each annotation is
  a potential behavioural difference — Gateway API has no annotation convention,
  so every nginx-specific annotation must map to an HTTPRoute filter, a policy
  attachment, or custom code.
- Pick a Gateway API implementation (e.g. Envoy Gateway, Cilium, or the nginx
  gateway fabric) and deploy it **alongside** ingress-nginx. Both controllers can
  coexist because they watch different resource types (Ingress vs. Gateway/HTTPRoute).
- Write HTTPRoute equivalents for every Ingress. Automate where possible
  (`ingress2gateway` tool exists but its output always needs manual review).
- Set up monitoring parity: ensure the new gateway emits the same metrics /
  access logs the team currently alerts on.

**Phase 2 — Parallel running & validation (medium risk)**

- Deploy the Gateway + HTTPRoutes in the cluster. At this stage they receive no
  live traffic — the old Ingress resources still own the external IPs / DNS.
- Use synthetic traffic or internal test domains to validate each route against
  the new gateway. Compare response codes, headers, latency percentiles.
- Run integration / smoke tests through the new path.

**Phase 3 — Traffic cutover (highest risk window)**

- Migrate traffic per-host (not all-at-once). Shift DNS or the external
  load-balancer target from the ingress-nginx Service to the new gateway
  Service, one hostname at a time. Weighted DNS (e.g. Route 53 weighted records)
  or an L4 proxy in front can enable gradual percentage-based shifts.
- Keep ingress-nginx running throughout. If a host breaks on the new path, flip
  DNS back — rollback is instant.
- After each host is stable for a defined soak period (e.g. 24 h), mark it done
  and move to the next.

**Phase 4 — Cleanup**

- Once all 40 hosts are migrated and soaked, remove the Ingress resources and
  decommission ingress-nginx.
- Remove the old controller's Deployment, Service, and RBAC.

### What I expect to break

- **Annotation-driven behaviours** are the #1 risk. Things like
  `nginx.ingress.kubernetes.io/auth-url` (external auth),
  `server-snippet` / `configuration-snippet` (raw nginx config injection), and
  `proxy-buffer-size` have no 1:1 Gateway API equivalent. These require custom
  policy resources or rewriting the logic as middleware / filters.
- **TLS edge cases**: Client certificate auth (`auth-tls-*` annotations),
  specific cipher suites, or HSTS preload headers may behave differently.
- **WebSocket / gRPC upgrades**: ingress-nginx handles these with annotations;
  Gateway API handles them natively but the behaviour under load may differ.
- **Observability gaps**: Teams relying on ingress-nginx's Prometheus metrics
  will temporarily lose continuity. New dashboards / alerts for the gateway
  implementation need to be ready before cutover.
- **IP allowlisting / rate limiting** configured via annotations will need to be
  re-implemented as gateway policies.
