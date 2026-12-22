#!/usr/bin/env python3
"""Print the Hermes move import pod for c1 or GKE.

The image is copied from values-hardened.yaml. A drill claim always gets a 10Gi
volume; any other claim gets one only with --create-claim, so an existing
production volume is never created again. The pilot claim hermes-agent is
refused (the pilot already holds a state.db, review item A6). Stdlib only.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

APP_DIR = Path(__file__).resolve().parents[1]
VALUES = APP_DIR / "values-hardened.yaml"
MOVE_DIR = Path(__file__).resolve().parent
DRILL_CLAIM = "hermes-agent-drill"
PILOT_CLAIM = "hermes-agent"
NAMESPACE = "hermes-agent"
POD_NAME = "hermes-move-import"
RESOURCES = [
    "      resources:",
    "        requests:",
    "          cpu: 25m",
    "          memory: 512Mi",
    "        limits:",
    "          cpu: \"1\"",
    "          memory: 1Gi",
]
HARDENED_CONTAINER = [
    "      securityContext:",
    "        allowPrivilegeEscalation: false",
    "        readOnlyRootFilesystem: true",
    "        capabilities:",
    "          drop:",
    "            - ALL",
]
_CLAIM = re.compile(r"[a-z0-9]([-a-z0-9]*[a-z0-9])?")
_IPV4 = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")


class MoveFail(Exception):
    def __init__(self, code: str) -> None:
        self.code = code


def _image() -> str:
    try:
        text = VALUES.read_text(encoding="utf-8")
    except OSError:
        raise MoveFail("image") from None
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
        raise MoveFail("image")
    return f"{repository}:{tag}"


def _block(text: str, indent: int) -> str:
    pad = " " * indent
    lines = ["|"]
    for line in text.splitlines():
        lines.append(pad + line if line else "")
    return "\n".join(lines)


def _configmap() -> str:
    chunks = ["apiVersion: v1", "kind: ConfigMap", "metadata:", f"  name: {POD_NAME}", f"  namespace: {NAMESPACE}", "data:"]
    for name in ("import_main.py", "rewrite.py"):
        path = MOVE_DIR / name
        if not path.is_file():
            continue
        try:
            body = path.read_text(encoding="utf-8")
        except OSError:
            raise MoveFail("render") from None
        chunks.append(f"  {name}: {_block(body, 4)}")
    return "\n".join(chunks)


def _claim_doc(claim: str, storage: str) -> str:
    return "\n".join([
        "apiVersion: v1",
        "kind: PersistentVolumeClaim",
        "metadata:",
        f"  name: {claim}",
        f"  namespace: {NAMESPACE}",
        "spec:",
        "  accessModes:",
        "    - ReadWriteOnce",
        f"  storageClassName: {storage}",
        "  resources:",
        "    requests:",
        "      storage: 10Gi",
    ])


def _pod(target: str, claim: str, image: str) -> str:
    lines = [
        "apiVersion: v1",
        "kind: Pod",
        "metadata:",
        f"  name: {POD_NAME}",
        f"  namespace: {NAMESPACE}",
        "  labels:",
        f"    app.kubernetes.io/name: {POD_NAME}",
        "spec:",
        "  restartPolicy: Never",
        "  automountServiceAccountToken: false",
        "  activeDeadlineSeconds: 3600",
    ]
    if target == "gke":
        lines.append("  runtimeClassName: gvisor")
    lines.extend([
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
        *HARDENED_CONTAINER,
        *RESOURCES,
        "      volumeMounts:",
        "        - name: home",
        "          mountPath: /mnt/data",
    ])
    env_ref_name = "hermes-agent-env" if target == "c1" else "hermes-agent-secrets"
    lines.extend([
        "  containers:",
        "    - name: move",
        f"      image: {image}",
        "      imagePullPolicy: IfNotPresent",
        "      command:",
        "        - sleep",
        "        - \"1800\"",
        "      envFrom:",
        "        - secretRef:",
        f"            name: {env_ref_name}",
        *HARDENED_CONTAINER,
        *RESOURCES,
        "      volumeMounts:",
        "        - name: home",
        "          mountPath: /opt/data",
        "          subPath: hermes-home",
        "        - name: scratch",
        "          mountPath: /tmp",
        "        - name: move",
        "          mountPath: /opt/move",
        "          readOnly: true",
        "  volumes:",
        "    - name: home",
        "      persistentVolumeClaim:",
        f"        claimName: {claim}",
        "    - name: scratch",
        "      emptyDir:",
        "        medium: Memory",
        "        sizeLimit: 64Mi",
        "    - name: move",
        "      configMap:",
        f"        name: {POD_NAME}",
        "        defaultMode: 0444",
    ])
    return "\n".join(lines)


def render(target: str, claim: str, create_claim: bool = False) -> str:
    if target not in {"c1", "gke"}:
        raise MoveFail("target")
    if claim == PILOT_CLAIM:
        raise MoveFail("claim")
    if _CLAIM.fullmatch(claim) is None or not 1 <= len(claim) <= 63:
        raise MoveFail("claim")
    storage = "local-path" if target == "c1" else "standard-rwo"
    docs = []
    if claim == DRILL_CLAIM or create_claim:
        docs.append(_claim_doc(claim, storage))
    docs.append(_configmap())
    docs.append(_pod(target, claim, _image()))
    text = "\n---\n".join(docs) + "\n"
    if "http://" in text or _IPV4.search(text):
        raise MoveFail("render")
    return text


def _parse(argv: list[str]) -> tuple[str, str, bool]:
    target = claim = None
    create_claim = False
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--target" and index + 1 < len(argv) and target is None:
            target = argv[index + 1]
            index += 2
            continue
        if item == "--claim" and index + 1 < len(argv) and claim is None:
            claim = argv[index + 1]
            index += 2
            continue
        if item == "--create-claim" and not create_claim:
            create_claim = True
            index += 1
            continue
        raise MoveFail("args")
    if target is None or claim is None:
        raise MoveFail("args")
    return target, claim, create_claim


def main(argv: list[str] | None = None) -> int:
    try:
        target, claim, create_claim = _parse(sys.argv[1:] if argv is None else argv)
        sys.stdout.write(render(target, claim, create_claim))
    except MoveFail as exc:
        sys.stderr.write(f"hermes-move-render: fail {exc.code}\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
