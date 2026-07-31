# Findings — Part 4 debug lab

Before investigating, I started recording with `script -q part4-session.log`.

---

## Defect 1 — Migration Job `restartPolicy: Always`

**Symptom** (what you observed — paste the real command output):

```
$ helm upgrade --install debug-lab ./broken-chart -n debug-lab
Error: INSTALLATION FAILED: Job.batch "migrate" is invalid:
spec.template.spec.restartPolicy: Invalid value: "Always":
must be one of: ["OnFailure", "Never"]
```

The entire Helm release fails to install. No workloads are deployed at all.

**Cause:**

`templates/migrate-job.yaml` line 16 sets `restartPolicy: Always`. Kubernetes Jobs
only accept `Never` or `OnFailure`. The API server rejects the manifest at
admission time, which causes `helm install` to abort before creating any resources.
This single defect masks every other bug in the chart because nothing gets deployed.

**Fix:**

Changed `restartPolicy: Always` → `restartPolicy: Never` in
`templates/migrate-job.yaml`. Used `Never` instead of `OnFailure` because
`values.yaml` already sets `backoffLimit: 2`, which handles retries at the Job
level — letting the container restart inside a failed pod would double-count attempts.

**How I found it:**

Ran `./scenario.sh up`. The helm error was printed immediately. The scenario script
even hints at this: _"helm reported an error. That is not your machine misbehaving —
it is part of the exercise."_

---

## Defect 2 — Metrics CPU requests/limits exceed LimitRange maximum

**Symptom:**

After fixing Defect 1, the chart installs, but the metrics Deployment has 0 Ready pods:

```
$ kubectl -n debug-lab get deploy metrics
NAME      READY   UP-TO-DATE   AVAILABLE   AGE
metrics   0/1     0            0           30s

$ kubectl -n debug-lab describe deploy metrics
...
Conditions:
  Type             Status  Reason
  ----             ------  ------
  ReplicaFailure   True    FailedCreate

$ kubectl -n debug-lab get events --field-selector reason=FailedCreate
...  Error creating: pods "metrics-..." is forbidden:
     maximum cpu usage per Container is 1, but limit is 4
```

**Cause:**

`values.yaml` sets `metrics.resources.requests.cpu: "2"` and
`metrics.resources.limits.cpu: "4"`. The cluster-state `LimitRange`
(`debug-lab-guardrails`) enforces `max.cpu: "1"` per container. The kubelet's
admission controller rejects every pod the ReplicaSet tries to create.

**Fix:**

Reduced metrics CPU in `values.yaml` to `requests.cpu: "50m"`,
`limits.cpu: "200m"` — the same values every other workload uses, and well within
the 1-CPU ceiling.

**How I found it:**

After fixing Defect 1 and re-running `./scenario.sh up`, I ran
`kubectl -n debug-lab get deploy` and noticed metrics was at 0/1. Ran
`kubectl -n debug-lab describe replicaset` for the metrics RS and saw the
`FailedCreate` event citing the LimitRange. Cross-referenced with
`cluster-state/limits.yaml` which confirms `max.cpu: "1"`.

---

## Defect 3 — Gateway BACKEND_URL points to wrong namespace

**Symptom:**

```
$ kubectl -n debug-lab exec -it deploy/gateway -- wget -q -O- http://localhost:8081/status
{"self":"ok","backend":"fail","backend_error":"dial tcp: lookup backend.default.svc: no such host"}
```

The verify check reports:
```
  FAIL  gateway /status does not report backend=ok
```

**Cause:**

`values.yaml` sets `gateway.env.BACKEND_URL: "http://backend.default.svc:8080"`.
The backend Service lives in namespace `debug-lab`, not `default`. Kubernetes DNS
resolves `backend.default.svc` against the `default` namespace where no such
service exists.

**Fix:**

Changed `BACKEND_URL` to `"http://backend:8080"` in `values.yaml`. Using the short
service name (without namespace qualifier) works because gateway and backend are in
the same namespace. This is also more portable than hardcoding the namespace.

**How I found it:**

The `./scenario.sh verify` output showed `gateway /status does not report backend=ok`.
I inspected the gateway env vars with `kubectl -n debug-lab get deploy gateway -o yaml`
and immediately spotted `backend.default.svc`. Confirmed by checking the backend
Service exists only in `debug-lab`.

---

## Defect 4 — RBAC RoleBinding binds to `default` SA instead of `reporter`

**Symptom:**

```
$ kubectl auth can-i list pods -n debug-lab \
    --as="system:serviceaccount:debug-lab:reporter"
no

$ kubectl -n debug-lab get rolebinding reporter-read -o yaml
subjects:
- kind: ServiceAccount
  name: default           # <-- wrong
  namespace: debug-lab
```

Verify output:
```
  FAIL  ServiceAccount debug-lab/reporter cannot list pods
  FAIL  reporter /report does not return a pod count
```

**Cause:**

`templates/rbac.yaml` binds the `reporter-read` Role to the `default`
ServiceAccount. The reporter Deployment uses `serviceAccountName: reporter`.
The reporter pod therefore runs as `reporter` but the RBAC permission was
granted to `default` — it never gets `list pods` access.

**Fix:**

Changed `name: default` → `name: reporter` in the RoleBinding subjects section
of `templates/rbac.yaml`.

**How I found it:**

`./scenario.sh verify` reported two failures: the `can-i` check and the `/report`
endpoint. I ran `kubectl -n debug-lab get rolebinding reporter-read -o yaml` and
compared the `subjects[0].name` against the Deployment's `serviceAccountName`.
The mismatch was immediately visible.

---

## Defect 5 — `common.port` is 8080 but the image listens on 8081

**Symptom:**

All Deployments fail readiness probes and pods never become Ready:

```
$ kubectl -n debug-lab describe pod backend-xxxx
...
Warning  Unhealthy  3s (x6 over 28s)  kubelet
  Readiness probe failed: Get "http://10.244.0.x:8080/healthz":
  dial tcp 10.244.0.x:8080: connect: connection refused

$ docker inspect ebinterview/eb-debug-app:1.0.1 --format '{{json .Config.ExposedPorts}}'
{"8081/tcp":{}}
```

**Cause:**

`values.yaml` sets `common.port: 8080`, which is used for every containerPort,
readiness probe port, and Service targetPort. However, the image
(`ebinterview/eb-debug-app:1.0.1`) listens on port **8081**. The readiness probes
connect to 8080 where nothing is listening, so every pod stays Not Ready forever.

**Fix:**

Changed `common.port` from `8080` to `8081` in `values.yaml`. The Service-level
`port` values (e.g. backend's `port: 8080`) are hardcoded in the templates and
remain unchanged — they're the client-facing ports, not the container ports.

**How I found it:**

After fixing Defects 1-4, pods were starting but never becoming Ready. I ran
`kubectl -n debug-lab describe pod` and saw readiness probe failures on port 8080
with "connection refused". I then inspected the image:
`docker inspect ebinterview/eb-debug-app:1.0.1 --format '{{json .Config}}'`
which showed `ExposedPorts: {"8081/tcp":{}}`. Confirmed by running the image
locally: `docker run --rm -p 8081:8081 -e APP_MODE=api ebinterview/eb-debug-app:1.0.1`
— it served on 8081.

---

## Defect 6 — Worker crashes: read-only filesystem prevents cache directory creation

**Symptom:**

```
$ kubectl -n debug-lab logs deploy/worker
2026/07/31 17:28:52 FATAL: worker could not initialise its cache:
  mkdir /var/cache/app: permission denied —
  the process needs a writable directory at /var/cache/app
  (mount a volume there, or set CACHE_DIR)
```

The worker pod enters CrashLoopBackOff.

**Cause:**

The worker's `securityContext` sets `readOnlyRootFilesystem: true` (correctly,
for security). However, the worker process needs a writable directory at
`/var/cache/app` to initialise its cache. Without a writable mount at that path,
`mkdir` fails with `EPERM` and the process exits fatally.

**Fix:**

Added an `emptyDir` volume and mounted it at `/var/cache/app` in
`templates/worker.yaml`. This gives the worker a writable scratch space without
weakening the read-only root filesystem security posture — the emptyDir is
ephemeral, scoped to the pod lifecycle, and backed by the node's disk.

```yaml
volumes:
  - name: cache
    emptyDir: {}
# ...
volumeMounts:
  - name: cache
    mountPath: /var/cache/app
```

**How I found it:**

After fixing all other defects, the worker was the only pod still in
CrashLoopBackOff. `kubectl -n debug-lab logs deploy/worker` printed the FATAL
error with a clear message including the remediation hint. The error message
itself tells you to mount a volume or set `CACHE_DIR`.

---

If you ran out of time on any defect, say so here and describe what you would
have tried next — that section is read carefully and counts in your favour.

All 6 defects identified, diagnosed, and fixed. `./scenario.sh verify` passes
all checks.
