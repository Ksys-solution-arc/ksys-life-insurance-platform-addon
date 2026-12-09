# ksys-life-insurance-platform-addon

Everything that runs **inside** the KSYS Life EKS clusters but is not the KSYS application itself,
plus the **Kong Konnect** gateway in **hybrid mode**.

| Repository | Owns |
| --- | --- |
| `ksys-life-insurance-infrastructure` | AWS: VPC, EKS, RDS, ElastiCache (Valkey), ALB, CloudFront, WAF, IAM roles |
| **`ksys-life-insurance-platform-addon`** (this) | Konnect control plane (Terraform) + cluster add-ons and Kong data plane (Argo CD) |
| `ksys-Life-insurance-app-code` | The KSYS services and their Kubernetes manifests |

## Kong Konnect hybrid mode

```text
                       Kong Konnect (Kong-hosted, US region)
                       control plane  ksys-dev / ksys-prod
                       routes, services, plugins  <── konnect/ Terraform (GitHub Actions)
                                   │  config down, telemetry up
                                   │  mTLS with the data plane client certificate
                                   ▼
Users ─► CloudFront ─► WAF ─► ALB ─────────► Kong data plane pods (namespace kong)
         sets x-ksys-client-ip    (Terraform)  pod IPs   no database, no Admin API
                                    ▲                     │            │
               AWS Load Balancer ───┘       rate limits ──┘            └──► KSYS services (namespace ksys)
               Controller registers         ElastiCache Valkey              customer-service:8081 …
               Kong pod IPs                 (TLS + AUTH)
```

* **Control plane** lives in Konnect. Routes, services and plugins are Terraform in `konnect/`, never
  clicked in the Konnect UI (changes made in the UI are overwritten on the next apply).
* **Data plane** is the Kong Gateway 3.16 Helm chart in `addons/kong`, deployed by Argo CD. It only
  proxies traffic and pulls its configuration from Konnect.
* **Certificate**: Terraform creates the data plane client certificate, pins it on the control plane
  and stores it in AWS Secrets Manager (`ksys-<env>/kong/cluster-cert`). External Secrets copies it
  into the cluster. Renewal: it is valid 365 days and Terraform replaces it 30 days before expiry.
* **ALB to Kong**: Terraform owns the ALB and its target group `ksys-<env>-kong` (type ip). The
  AWS Load Balancer Controller only keeps the Kong pod IPs registered in it, through the
  TargetGroupBinding in `addons/kong/alb`. The ALB health check is Kong's own `/status/ready`
  (port 8100), so a pod gets traffic only after it has loaded its configuration from Konnect, and
  rolling updates wait for new pods to be healthy in the ALB (readiness gate on namespace `kong`).
* **Istio ambient mesh**: after Kong, every hop between pods in the `kong`, `ksys` and
  `monitoring` namespaces is encrypted with mTLS by Istio ambient mode. There are no sidecars: one
  shared proxy per node (ztunnel) does the encryption, and istiod issues and renews each
  workload's certificate automatically. See *Istio ambient mesh* below.
* **Rate limiting**: per client IP (`x-ksys-client-ip`, set by CloudFront), counters shared by all
  Kong pods in ElastiCache. The Redis password stays in the cluster: Konnect only stores
  `{vault://env/ksys-redis-password}`, which each pod reads from its own environment.

### Gateway routes (konnect/modules/gateway)

| Path | Kubernetes Service (namespace `ksys`) |
| --- | --- |
| `/api/customers` | `customer-service:8081` |
| `/api/policies` | `policy-service:8082` |
| `/api/premiums` | `premium-service:8083` |
| `/api/payments` | `payment-service:8084` |
| `/api/claims` | `claims-service:8085` |
| `/api/notifications` | `notification-service:8086` |
| `/api/<x>/health` | the same service's `/health` |
| `/` | `frontend:80` |

The app repository must create Services with exactly these names and ports.

## Repository layout

```text
konnect/                       Konnect control plane (Terraform)
  modules/gateway/             control plane, certificate, routes, plugins, Secrets Manager entries
  environments/dev|prod/       one stack per environment (state: ksys-life/<env>/konnect.tfstate)
bootstrap/
  aws-ci-roles/                one-time: GitHub OIDC roles for this repository's CI
  argocd/                      one-time: Argo CD install, project, root app, repo credentials example
clusters/dev|prod/             Argo CD Applications (the list of add-ons per cluster, in sync waves)
addons/<name>/                 values.yaml (shared) + values-dev.yaml / values-prod.yaml
  kong/secrets/dev|prod/       ExternalSecrets for the Kong certificate, endpoints and Redis password
  kong/alb/dev|prod/           TargetGroupBinding: Kong pods into the Terraform ALB target group
  istio-base/ istiod/ istio-cni/ ztunnel/   Istio ambient mesh (Helm values)
  istio-mesh/dev|prod/         ksys namespace in the mesh, mTLS rules, Istio metrics
.github/workflows/
  konnect.yml                  Terraform: checks + plan on PR, apply dev then prod on main
  validate.yml                 yamllint, helm template, kubeconform on every add-on change
  ../scripts/render_addons.py  renders each add-on as Argo CD will and checks the Kong settings
```

### Add-ons and sync order

| Wave | Add-on | Chart version |
| --- | --- | --- |
| 0 | argo-cd (manages itself) | 10.20.6 |
| 0 | storage (gp3 default StorageClass) | manifest |
| 0 | metrics-server | 3.14.0 |
| 0 | external-secrets | 2.15.0 |
| 1 | secret-store (ClusterSecretStore `aws-secrets-manager`) | manifest |
| 1 | istio-base (Istio CRDs) | 1.32.1 |
| 2 | istiod, istio-cni, ztunnel (Istio ambient mesh) | 1.32.1 |
| 1 | cluster-autoscaler | 9.61.0 |
| 1 | aws-load-balancer-controller (registers Kong pods in the ALB) | 3.7.1 |
| 1 | external-dns | 1.24.0 |
| 2 | kube-prometheus-stack | 94.6.0 |
| 2 | kong-secrets | manifest |
| 3 | istio-mesh (ksys namespace, mTLS rules, Istio metrics) | manifest |
| 3 | kong (data plane) | 3.4.1 |
| 4 | kong-alb (TargetGroupBinding) | manifest |
| 5 | ksys-app: the KSYS services from `ksys-life-insurance-app-gitops` (own project `ksys-apps`, namespace `ksys` only) | Helm chart in that repo |

AWS permissions for the add-ons come from the EKS Pod Identity roles in the infrastructure repo;
no access keys are used anywhere.

## Setup (once per environment, in this order)

1. **Infrastructure** is applied (EKS, ElastiCache, Pod Identity roles, ALB target group
   `ksys-<env>-kong`), including the CloudFront change that adds `x-ksys-client-ip`.
2. **Konnect account**: in Konnect, *Organization > System Accounts*, create `ksys-github-ci`, give it
   the *Control Plane Admin* role (or Organization Admin), create a token. Add it as the repository
   secret `KONNECT_SPAT`.
3. **CI roles** (AWS admin credentials, from WSL). `terraform.tfvars` lists `environments = ["dev"]`
   for now; add `"prod"` and apply again when prod is built:
   ```bash
   cd bootstrap/aws-ci-roles
   terraform init && terraform apply
   terraform output
   ```
4. **GitHub settings** of this repository:

   | Type | Name | Value |
   | --- | --- | --- |
   | Secret | `KONNECT_SPAT` | Konnect system account token |
   | Variable | `KONNECT_PLAN_ROLE_ARN_DEV` / `_PROD` | `plan_role_arns` output |
   | Variable | `KONNECT_APPLY_ROLE_ARN_DEV` / `_PROD` | `apply_role_arns` output |
   | Variable | `TF_STATE_BUCKET_DEV` / `_PROD` | `state_buckets` output |
   | Environment | `dev` | no reviewers |
   | Environment | `prod` | required reviewers (approval before prod apply), created when prod is built |
   | Variable | `PROD_ENABLED` | leave unset while only dev exists; `true` once the prod cluster is built (turns on the prod plan and apply) |

5. **Konnect apply**: merge to `main` (or run the `konnect` workflow). This creates the control plane
   and writes `ksys-<env>/kong/cluster-cert` and `ksys-<env>/kong/konnect` to Secrets Manager.
6. **Argo CD** (needs `kubectl` access, i.e. an office IP allowed on the EKS API):
   ```bash
   aws eks update-kubeconfig --region us-east-1 --name ksys-dev-eks
   # create the deploy key + credentials file as described in bootstrap/argocd/repo-credentials.example.yaml
   ./bootstrap/argocd/install.sh dev ~/secure/repo-credentials-dev.yaml
   ```
   From here Argo CD installs every add-on and the Kong data plane from `clusters/dev`.
   Argo CD also needs read access to `ksys-life-insurance-app-gitops` (wave 5): add a second
   read-only deploy key on that repository and apply a second copy of the credentials file with
   `name: repo-ksys-life-insurance-app-gitops` and that repository's URL.
7. **Check**: in Konnect, *Gateway Manager > ksys-dev > Data Plane Nodes* shows the Kong pods as
   connected, and in AWS, *EC2 > Target groups > ksys-dev-kong > Targets* shows the Kong pod IPs as
   healthy.

## Istio ambient mesh

```text
┌─ Node ─────────────────────────────────────────────┐
│  [kong pod]   [claims pod]   [policy pod]           │  no sidecars in the pods
│       └────────────┼─────────────┘                   │
│                [ztunnel]  ◄── one per node            │  encrypts / decrypts (mTLS)
└────────────────────────────────────────────────────┘
        istiod (istio-system): certificates + configuration for every ztunnel
```

| Namespace | In the mesh | mTLS mode | Why |
| --- | --- | --- | --- |
| `ksys` | yes (label on the Namespace, `addons/istio-mesh`) | PERMISSIVE now, STRICT later | KSYS services |
| `kong` | yes | PERMISSIVE (always) | The ALB is outside the mesh and sends plain HTTP; Kong's calls to `ksys` still use mTLS |
| `monitoring` | yes | default | Prometheus must be in the mesh to scrape `ksys` once it is STRICT |

A service joins the mesh just by running in one of these namespaces: no sidecar, no code change,
no restart. Certificates are issued and renewed by istiod (every 24 hours by default).

**Turning on STRICT mTLS** (dev first, then prod): when the KSYS services run and the Istio
metrics in Grafana show their traffic as mTLS, change `mode: PERMISSIVE` to `mode: STRICT` for the
`ksys` namespace in `addons/istio-mesh/<env>/peer-authentication.yaml`. From then on the services
accept only encrypted traffic from workloads in the mesh.

**Upgrading Istio**: change `targetRevision` of istio-base, istiod, istio-cni and ztunnel in
`clusters/<env>/` together (dev first). ztunnel and istio-cni roll node by node. Istio 1.32
supports Kubernetes 1.33 - 1.37; check the support table before each EKS upgrade.

**EKS note**: if security groups for pods (`SecurityGroupPolicy`) are ever enabled, the VPC CNI
needs `POD_SECURITY_GROUP_ENFORCING_MODE=standard`, or pod health probes fail in the mesh.

## Day-to-day changes

| Change | Where | What happens |
| --- | --- | --- |
| Route, plugin, rate limit | `konnect/` | PR shows a plan; merge applies dev, then prod after approval |
| Add-on setting or version | `addons/<name>/`, `clusters/<env>/` | PR is validated; merge and Argo CD syncs within ~3 minutes |
| Kong data plane version | `addons/kong/values.yaml` `image.tag` | rolling update of the Kong pods |

Before changing the Kong image: data planes must not be newer than the Konnect control plane
supports (Konnect supports current and recent Kong Gateway versions).

## Security notes

* The Konnect Terraform state holds the data plane private key. It sits in the encrypted, private
  state bucket; besides AWS admins, only this repository's CI roles can read it.
* `ksys-platform-apply-<env>` can change only this repository's state file and `ksys-<env>/kong/*`
  secrets. It cannot touch EKS, RDS or anything else.
* Traffic between pods in `kong`, `ksys` and `monitoring` is encrypted by Istio ambient (mTLS).
* Kong runs without Admin API, Kong Manager or database. Only the ALB can reach the Kong proxy and
  status ports (security group rules in the infrastructure repo); nothing is opened on the nodes.
* Never commit `repo-credentials.yaml` or deploy keys (`.gitignore` blocks the usual names).
