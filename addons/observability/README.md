# Observability add-ons

Traces for the KSYS platform go to **AWS X-Ray**. Metrics keep their existing path
(kube-prometheus-stack scrapes Kong); this folder adds the trace path and keeps dashboards and
alerts as code.

```
Kong (opentelemetry plugin, konnect/)  ─┐
Keycloak (built-in tracing)            ─┼─ OTLP ─► otel-collector ─► AWS X-Ray (us-east-1)
KSYS services (OpenTelemetry SDK)      ─┘          observability        │
                                                                         ├─► AWS console: CloudWatch -> Traces
                                                                         └─► Grafana (data source "X-Ray")
```

| Folder | What | Argo CD app (clusters/<env>/) | Chart |
| --- | --- | --- | --- |
| `opentelemetry-collector/` | Receives OTLP, adds pod details, removes credentials, batches, sends to X-Ray | `6-observability-otel-collector.yaml` | open-telemetry/opentelemetry-collector 0.185.0 (contrib image) |
| `fluent-bit/` | Every container's log, secrets and e-mail masked, to CloudWatch Logs `/ksys/<env>/application` | `6-observability-fluent-bit.yaml` | fluent/fluent-bit 0.59.1 |
| `monitoring/` | Kong partners and AWS resources dashboards, alert rules (Kong, partners, tracing and logging paths) | `6-observability-monitoring.yaml` | none (Kustomize) |

AWS access, no keys: EKS Pod Identity roles made in the infrastructure repository
(`modules/iam`, sections 13 to 15):

| Role | Linked to (namespace/service account) | Allows |
| --- | --- | --- |
| `<prefix>-otel-collector` | `observability/otel-collector` | Write traces to X-Ray |
| `<prefix>-grafana` | `monitoring/grafana` | Read X-Ray traces, CloudWatch metrics, and only the log groups listed in `grafana_log_group_names` |
| `<prefix>-fluent-bit` | `observability/fluent-bit` | Add log streams and events to `/ksys/<env>/application` only |

Related settings outside this folder:

| File | Setting |
| --- | --- |
| `addons/kube-prometheus-stack/values.yaml` | Grafana X-Ray plugin and data source; service account `grafana`; `ruleSelectorNilUsesHelmValues: false` |
| `addons/kong/values.yaml` | `tracing_instrumentations: all`, `tracing_sampling_rate` |
| `konnect/modules/gateway/main.tf` | `konnect_gateway_plugin_opentelemetry.global`; prometheus `per_consumer = true` |
| `bootstrap/argocd/project.yaml` | The OpenTelemetry and Fluent Bit chart repositories allowed in project `platform` |

Send traces to:

- OTLP/HTTP: `http://otel-collector.observability.svc.cluster.local:4318`
- OTLP/gRPC: `otel-collector.observability.svc.cluster.local:4317`

## Find a trace

Kong returns `X-Ksys-Trace-Id` (W3C format, 32 hex characters) on traced responses. In X-Ray the
same ID is written `1-<first 8>-<last 24>`:

```bash
T=<X-Ksys-Trace-Id value>
echo "1-${T:0:8}-${T:8}"
```

Paste it in AWS console -> CloudWatch -> Traces, or Grafana -> Explore -> X-Ray -> Trace ID.

## Rules

- Change anything by PR. Grafana dashboards and data sources edited in the UI are lost at the next sync.
- Pin every chart version (`targetRevision`). Upgrade dev first, prod a week later, after reading the chart's release notes.
- Never put API keys, tokens or secrets on a span. The Collector deletes `x-api-key`, `authorization` and
  `x-origin-verify` attributes as a safety net.
- Kong's tracing env (`addons/kong/values.yaml`) must be live on every Kong pod before the Konnect plugin is applied.
- Cost: X-Ray charges per trace stored and per trace read. Keep `tracing_sampling_rate` low (0.1 or less) in prod.

## Owner and review

Owner: platform team. Review chart versions once a quarter.
