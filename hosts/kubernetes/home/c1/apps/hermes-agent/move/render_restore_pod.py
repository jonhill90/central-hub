#!/usr/bin/env python3
"""Print the c1 nightly-backup restore pod for a chosen source claim.

The default source claim is the pilot/live claim ``hermes-agent``. After
PR-cut-2 points the Deployment at ``hermes-agent-live``, render with
``--source-claim hermes-agent-live`` so the restore drill reads the live claim
instead of the stale pilot claim. The source mount is always read-only.
Stdlib only.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

APP_DIR = Path(__file__).resolve().parents[1]
VALUES = APP_DIR / "values-hardened.yaml"
MOVE_DIR = Path(__file__).resolve().parent
RESTORE_SCRIPT = MOVE_DIR / "restore_main.py"
DEFAULT_SOURCE_CLAIM = "hermes-agent"
NAMESPACE = "hermes-agent"
_CLAIM = re.compile(r"[a-z0-9]([-a-z0-9]*[a-z0-9])?")


class RenderFail(Exception):
    def __init__(self, code: str) -> None:
        self.code = code


def _image() -> str:
    try:
        text = VALUES.read_text(encoding="utf-8")
    except OSError:
        raise RenderFail("image") from None
    repository = tag = None
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped.startswith("repository:"):
            repository = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("tag:"):
            tag = stripped.split(":", 1)[1].strip().strip("\"'")
    if not repository or not tag or " " in repository or " " in tag or "/" not in repository:
        raise RenderFail("image")
    return f"{repository}:{tag}"


def _block(text: str, indent: int) -> str:
    pad = " " * indent
    lines = ["|"]
    for line in text.splitlines():
        lines.append(pad + line if line else "")
    return "\n".join(lines)


def _configmap() -> str:
    try:
        body = RESTORE_SCRIPT.read_text(encoding="utf-8")
    except OSError:
        raise RenderFail("render") from None
    return "\n".join([
        "apiVersion: v1",
        "kind: ConfigMap",
        "metadata:",
        "  name: hermes-restore",
        f"  namespace: {NAMESPACE}",
        "data:",
        f"  restore_main.py: {_block(body, 4)}",
    ])


def _pvc() -> str:
    return "\n".join([
        "apiVersion: v1",
        "kind: PersistentVolumeClaim",
        "metadata:",
        "  name: hermes-agent-restore",
        f"  namespace: {NAMESPACE}",
        "spec:",
        "  accessModes:",
        "    - ReadWriteOnce",
        "  storageClassName: local-path",
        "  resources:",
        "    requests:",
        "      storage: 10Gi",
    ])


def _pod(source_claim: str, image: str) -> str:
    return "\n".join([
        "apiVersion: v1",
        "kind: Pod",
        "metadata:",
        "  name: hermes-restore-drill",
        f"  namespace: {NAMESPACE}",
        "  labels:",
        "    app.kubernetes.io/name: hermes-restore-drill",
        "    app.kubernetes.io/part-of: hermes-agent",
        "spec:",
        "  restartPolicy: Never",
        "  automountServiceAccountToken: false",
        "  enableServiceLinks: false",
        "  activeDeadlineSeconds: 3600",
        "  affinity:",
        "    podAffinity:",
        "      requiredDuringSchedulingIgnoredDuringExecution:",
        "        - labelSelector:",
        "            matchLabels:",
        "              app.kubernetes.io/name: hermes-agent",
        "              app.kubernetes.io/instance: hermes-agent",
        "          topologyKey: kubernetes.io/hostname",
        "  securityContext:",
        "    runAsNonRoot: true",
        "    runAsUser: 10000",
        "    runAsGroup: 10000",
        "    fsGroup: 10000",
        "    seccompProfile:",
        "      type: RuntimeDefault",
        "  initContainers:",
        "    - name: prepare-hermes-home",
        f"      image: {image}",
        "      imagePullPolicy: IfNotPresent",
        "      command:",
        "        - /bin/sh",
        "        - -ec",
        "      args:",
        "        - mkdir -p /mnt/data/hermes-home && chmod 0700 /mnt/data/hermes-home",
        "      securityContext:",
        "        allowPrivilegeEscalation: false",
        "        readOnlyRootFilesystem: true",
        "        capabilities:",
        "          drop:",
        "            - ALL",
        "      resources:",
        "        requests:",
        "          cpu: 25m",
        "          memory: 512Mi",
        "        limits:",
        "          cpu: \"1\"",
        "          memory: 1Gi",
        "      volumeMounts:",
        "        - name: data",
        "          mountPath: /mnt/data",
        "  containers:",
        "    - name: restore",
        f"      image: {image}",
        "      imagePullPolicy: IfNotPresent",
        "      command:",
        "        - sleep",
        "        - \"1800\"",
        "      envFrom:",
        "        - secretRef:",
        "            name: hermes-agent-env",
        "      securityContext:",
        "        allowPrivilegeEscalation: false",
        "        readOnlyRootFilesystem: true",
        "        capabilities:",
        "          drop:",
        "            - ALL",
        "      resources:",
        "        requests:",
        "          cpu: 25m",
        "          memory: 512Mi",
        "        limits:",
        "          cpu: \"1\"",
        "          memory: 1Gi",
        "      volumeMounts:",
        "        - name: source",
        "          mountPath: /opt/source",
        "          subPath: hermes-home",
        "          readOnly: true",
        "        - name: data",
        "          mountPath: /opt/data",
        "          subPath: hermes-home",
        "        - name: seed",
        "          mountPath: /opt/seed/config.yaml",
        "          subPath: config.yaml",
        "          readOnly: true",
        "        - name: move",
        "          mountPath: /opt/move",
        "          readOnly: true",
        "        - name: tmp",
        "          mountPath: /tmp",
        "  volumes:",
        "    - name: source",
        "      persistentVolumeClaim:",
        f"        claimName: {source_claim}",
        "    - name: data",
        "      persistentVolumeClaim:",
        "        claimName: hermes-agent-restore",
        "    - name: seed",
        "      configMap:",
        "        name: hermes-agent-config",
        "        defaultMode: 0444",
        "    - name: move",
        "      configMap:",
        "        name: hermes-restore",
        "        defaultMode: 0444",
        "    - name: tmp",
        "      emptyDir:",
        "        medium: Memory",
        "        sizeLimit: 64Mi",
    ])


def render(source_claim: str = DEFAULT_SOURCE_CLAIM) -> str:
    if _CLAIM.fullmatch(source_claim) is None or not 1 <= len(source_claim) <= 63:
        raise RenderFail("claim")
    docs = [_pvc(), _configmap(), _pod(source_claim, _image())]
    return "\n---\n".join(docs) + "\n"


def _parse(argv: list[str]) -> str:
    source_claim = DEFAULT_SOURCE_CLAIM
    seen = False
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--source-claim" and index + 1 < len(argv) and not seen:
            source_claim = argv[index + 1]
            seen = True
            index += 2
            continue
        raise RenderFail("args")
    return source_claim


def main(argv: list[str] | None = None) -> int:
    try:
        source_claim = _parse(sys.argv[1:] if argv is None else argv)
        sys.stdout.write(render(source_claim))
    except RenderFail as exc:
        sys.stderr.write(f"hermes-restore-render: fail {exc.code}\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
