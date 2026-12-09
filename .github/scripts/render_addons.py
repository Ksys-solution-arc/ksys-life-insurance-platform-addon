#!/usr/bin/env python3
"""Render every Helm add-on exactly as Argo CD will, then check the Kong data plane settings.

Reads the chart, version, namespace and values files from clusters/<env>/*.yaml, so the check
always matches what Argo CD deploys. Writes rendered/<env>-<app>.yaml for kubeconform.

Usage: python3 .github/scripts/render_addons.py   (needs helm and PyYAML; KUBE_VERSION optional)
"""
import glob
import os
import subprocess
import sys

import yaml

KUBE_VERSION = os.environ.get("KUBE_VERSION", "1.37.0")
HELM = os.environ.get("HELM", "helm")
ENVS = ("dev", "prod")


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def render(env, app_file):
    apps = [d for d in yaml.safe_load_all(open(app_file)) if d and d.get("kind") == "Application"]
    if len(apps) != 1:
        return None  # e.g. an AppProject, or an app whose chart lives in another repository
    app = apps[0]
    sources = app["spec"].get("sources") or []
    if not sources or "chart" not in sources[0]:
        return None  # plain manifests (path source): checked directly by kubeconform
    src = sources[0]
    name = app["metadata"]["name"]
    namespace = app["spec"]["destination"]["namespace"]
    values = [v.replace("$values/", "", 1) for v in src["helm"]["valueFiles"]]
    for v in values:
        if not os.path.isfile(v):
            fail(f"{app_file}: values file {v} does not exist")

    cmd = [HELM, "template", src["helm"].get("releaseName", name), src["chart"],
           "--repo", src["repoURL"], "--version", str(src["targetRevision"]),
           "--namespace", namespace, "--kube-version", KUBE_VERSION,
           "--api-versions", "monitoring.coreos.com/v1"]
    for v in values:
        cmd += ["-f", v]
    print(f"::group::{env}/{name}: {src['chart']} {src['targetRevision']}", flush=True)
    result = subprocess.run(cmd, capture_output=True, text=True)
    print(result.stderr, end="")
    print("::endgroup::", flush=True)
    if result.returncode != 0:
        fail(f"helm template failed for {env}/{name} ({src['chart']} {src['targetRevision']})")
    out = f"rendered/{env}-{name}.yaml"
    with open(out, "w") as fh:
        fh.write(result.stdout)
    return out


def env_map(container):
    return {e["name"]: e.get("value") for e in container.get("env", [])}


def check_kong(env, path):
    docs = [d for d in yaml.safe_load_all(open(path)) if d]
    problems = []

    deployments = [d for d in docs if d["kind"] == "Deployment"]
    if not deployments:
        fail(f"{env}: no Kong Deployment rendered")
    containers = deployments[0]["spec"]["template"]["spec"]["containers"]
    proxy = next((c for c in containers if c["name"] == "proxy"), containers[0])
    env_vars = env_map(proxy)
    expected = {"KONG_ROLE": "data_plane", "KONG_DATABASE": "off", "KONG_KONNECT_MODE": "on"}
    for key, want in expected.items():
        if env_vars.get(key) != want:
            problems.append(f"{key} must be {want!r} (found {env_vars.get(key)!r})")
    if env_vars.get("KONG_ADMIN_LISTEN") not in (None, "off"):
        problems.append(f"Admin API must stay disabled (KONG_ADMIN_LISTEN={env_vars['KONG_ADMIN_LISTEN']!r})")

    services = {d["metadata"]["name"]: d for d in docs if d["kind"] == "Service"}
    svc = services.get("kong-proxy")
    if svc is None:
        problems.append(f"Service kong-proxy missing (TargetGroupBinding points to it); found {sorted(services)}")
    elif svc["spec"].get("type", "ClusterIP") != "ClusterIP":
        problems.append(f"Service kong-proxy must be ClusterIP (found {svc['spec'].get('type')})")

    if problems:
        fail(f"{env}: Kong data plane settings: " + "; ".join(problems))
    print(f"{env}: Kong data plane settings OK (data_plane, DB-less, Konnect mode, no Admin API, kong-proxy ClusterIP)")


def main():
    os.makedirs("rendered", exist_ok=True)
    for env in ENVS:
        app_files = sorted(glob.glob(f"clusters/{env}/*.yaml"))
        if not app_files:
            fail(f"no Argo CD Applications found in clusters/{env}")
        rendered = [r for r in (render(env, f) for f in app_files) if r]
        print(f"{env}: rendered {len(rendered)} Helm add-ons")
        if not rendered:
            fail(f"{env}: no Helm add-ons rendered")
        kong = f"rendered/{env}-kong.yaml"
        if kong not in rendered:
            fail(f"{env}: Kong was not rendered (expected {kong})")
        check_kong(env, kong)


if __name__ == "__main__":
    main()
