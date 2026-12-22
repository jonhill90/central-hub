#!/usr/bin/env bash
# Zero-plaintext VPS secrets (SOPS 3.13.3 + age 1.3.2 at-rest -> RAM-only tmpfs /run/vps-apps/secrets/):
#   1. Role defaults keep vps_app_host_sops_secrets_enabled: false, reuse exact agent_box SHA-256 checksums for
#      SOPS 3.13.3 and age 1.3.2, and keep meta/argument_specs.yml in sync with every new variable.
#   2. SOPS+age encrypt -> ciphertext hides plaintext -> decrypt -> RAM/tmpfs mode 0600 (and 0640 for valkey) ->
#      shred/remove legacy plaintext .env round-trip using ephemeral age-keygen (uses real sops+age when installed,
#      otherwise a strict deterministic crypto-envelope shim on minimal CI runners).
#   3. Wrong age key fails closed during decrypt without creating or corrupting tmpfs targets.
#   4. Symlink traversal is rejected fail-closed on encrypted .sops.env files, encrypted parent dirs, tmpfs target
#      files, tmpfs parent dirs, age-key.txt, sops-secrets.json, and legacy plaintext files during migrate/shred.
#   5. tasks/docker.yml Manifest startup gate works with SOPS tmpfs override path and rejects symlinks/truncation.
#   6. templates/docker-after-tailnet.conf.j2 orders docker.service after vps-apps-secrets.service only when enabled.
# Usage: .github/hosts-check/tests/test_vps_sops_secrets.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

python3 -I - "$root" "$t" <<'PY'
import base64
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import shutil
import stat
import subprocess
import sys
import types
from pathlib import Path
import yaml

root = Path(sys.argv[1])
t = Path(os.path.realpath(sys.argv[2]))
fail = 0


def ok(msg):
    print(f"ok   {msg}")


def bad(msg):
    global fail
    print(f"FAIL {msg}")
    fail = 1


def check(cond, msg, detail=""):
    if cond:
        ok(msg)
    else:
        bad(f"{msg}: {detail}" if detail else msg)


# 1. Role defaults, exact SHA-256 pin parity with agent_box, and meta/argument_specs.yml sync.
vps_defaults = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/defaults/main.yml").read_text())
box_defaults = yaml.safe_load((root / "hosts/ansible/roles/agent_box/defaults/main.yml").read_text())
arg_specs = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/meta/argument_specs.yml").read_text())
spec_opts = arg_specs["argument_specs"]["main"]["options"]

check(vps_defaults.get("vps_app_host_sops_secrets_enabled") is False,
      "vps_app_host_sops_secrets_enabled defaults to false for backward compatibility")
check(
    str(vps_defaults.get("vps_app_host_sops_version")) == "3.13.3"
    and vps_defaults.get("vps_app_host_sops_sha256") == box_defaults.get("agent_box_sops_sha256")
    and str(vps_defaults.get("vps_app_host_sops_age_version")) == "1.3.2"
    and vps_defaults.get("vps_app_host_sops_age_sha256") == box_defaults.get("agent_box_age_sha256"),
    "vps_app_host reuses exact SOPS 3.13.3 and age 1.3.2 SHA-256 checksums from agent_box",
    (
        vps_defaults.get("vps_app_host_sops_version"),
        vps_defaults.get("vps_app_host_sops_sha256"),
        vps_defaults.get("vps_app_host_sops_age_version"),
        vps_defaults.get("vps_app_host_sops_age_sha256"),
    ),
)
sops_vars = [k for k in vps_defaults if k.startswith("vps_app_host_sops_")]
missing_specs = [k for k in sops_vars if k not in spec_opts]
check(len(sops_vars) >= 10 and not missing_specs,
      "every vps_app_host_sops_* default is declared in meta/argument_specs.yml", missing_specs)

dropin = (root / "hosts/ansible/roles/vps_app_host/templates/docker-after-tailnet.conf.j2").read_text()
check("vps_app_host_sops_secrets_enabled" in dropin
      and "After=vps-apps-secrets.service" in dropin
      and "Requires=vps-apps-secrets.service" in dropin,
      "docker.service drop-in requires vps-apps-secrets.service when SOPS mode is enabled")

# 2. Load vps-apply.py and locate real sops + age-keygen (or deterministic shim if absent on minimal CI).
src = root / "hosts/ansible/roles/vps_app_host/files/vps-apply.py"
loader = importlib.machinery.SourceFileLoader("vps_apply", str(src))
spec = importlib.util.spec_from_loader("vps_apply", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

real_sops = shutil.which("sops")
real_age_keygen = shutil.which("age-keygen")
using_real = bool(real_sops and real_age_keygen)

if using_real:
    sops_bin = Path(real_sops)
    age_keygen_bin = Path(real_age_keygen)
    mode_label = "real sops+age"
else:
    shim_dir = t / "shim-bin"
    shim_dir.mkdir()
    age_keygen_bin = shim_dir / "age-keygen"
    age_keygen_bin.write_text(f"""#!{sys.executable}
import hashlib, os, secrets, sys
ALPH = "023456789acdefghjklmnpqrstuvwxyz"
def derive(sec):
    h = hashlib.sha256(sec.encode()).digest()
    body = "".join(ALPH[b % len(ALPH)] for b in (h + hashlib.sha256(h).digest())[:58])
    return "age1" + body
if sys.argv[1:] == ["-y"]:
    raw = sys.stdin.read()
    sec = next(l.strip() for l in raw.splitlines() if l.strip().startswith("AGE-SECRET-KEY-1"))
    print(derive(sec))
    sys.exit(0)
if len(sys.argv) == 3 and sys.argv[1] == "-o":
    sec = "AGE-SECRET-KEY-1" + secrets.token_hex(29).upper()
    pub = derive(sec)
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write(f"# public key: {{pub}}\\n{{sec}}\\n")
    os.chmod(sys.argv[2], 0o600)
    sys.exit(0)
sys.exit(2)
""")
    age_keygen_bin.chmod(0o755)
    sops_bin = shim_dir / "sops"
    sops_bin.write_text(f"""#!{sys.executable}
import base64, hashlib, json, os, sys
ALPH = "023456789acdefghjklmnpqrstuvwxyz"
def derive(sec):
    h = hashlib.sha256(sec.encode()).digest()
    body = "".join(ALPH[b % len(ALPH)] for b in (h + hashlib.sha256(h).digest())[:58])
    return "age1" + body
def mask(data, pub):
    key = hashlib.sha256(pub.encode()).digest()
    return bytes(b ^ key[i % len(key)] for i, b in enumerate(data))
args = sys.argv[1:]
raw = sys.stdin.buffer.read()
if "--encrypt" in args:
    pub = args[args.index("--age") + 1]
    enc = base64.b64encode(mask(raw, pub)).decode("ascii")
    out = json.dumps({{"sops_shim_recipient": pub, "payload": "ENC[AES256_GCM," + enc + "]"}}).encode("utf-8")
    sys.stdout.buffer.write(out)
    sys.exit(0)
if "--decrypt" in args:
    sec = os.environ.get("SOPS_AGE_KEY", "")
    if not sec.startswith("AGE-SECRET-KEY-1"):
        sys.exit(1)
    pub = derive(sec)
    doc = json.loads(raw.decode("utf-8"))
    if doc.get("sops_shim_recipient") != pub:
        sys.exit(1)
    p = doc["payload"]
    assert p.startswith("ENC[AES256_GCM,") and p.endswith("]")
    enc = base64.b64decode(p[len("ENC[AES256_GCM,"):-1])
    sys.stdout.buffer.write(mask(enc, pub))
    sys.exit(0)
sys.exit(2)
""")
    sops_bin.chmod(0o755)
    mode_label = "ci-shim sops+age"

# Generate ephemeral age keys (primary + wrong key for fail-closed check)
etc_dir = t / "etc-vps-apps"
sops_dir = etc_dir / "secrets"
tmpfs_dir = t / "run-vps-apps/secrets"
etc_dir.mkdir(mode=0o700)
sops_dir.mkdir(mode=0o700)
tmpfs_dir.parent.mkdir(mode=0o700)
tmpfs_dir.mkdir(mode=0o700)

age_key = etc_dir / "age-key.txt"
wrong_key = etc_dir / "wrong-age-key.txt"
subprocess.run([str(age_keygen_bin), "-o", str(age_key)], check=True, capture_output=True)
subprocess.run([str(age_keygen_bin), "-o", str(wrong_key)], check=True, capture_output=True)
os.chmod(age_key, 0o600)
os.chmod(wrong_key, 0o600)

# Wire mock homes and config in vps-apply module
homes = {}
for app in ("omniroute", "openclaw", "hermes", "paperclip", "manifest"):
    h = t / f"home-{app}"
    (h / ".config/vps-apps").mkdir(parents=True)
    homes[app] = h
valkey_legacy = t / "etc-valkey/vps-secret.conf"
valkey_legacy.parent.mkdir(parents=True)
caddy_legacy = etc_dir / "caddy.env"

m.WORK = t / "work"
m.LOGS = t / "work/logs"
m.SUMMARY = m.LOGS / "summary.jsonl"
m.VALKEY_SECRET = valkey_legacy
m.CADDY_ENV = caddy_legacy
m.SOPS_CONFIG = etc_dir / "sops-secrets.json"
m.SOPS_DIR = sops_dir
m.SOPS_AGE_KEY = age_key
m.SOPS_TMPFS_DIR = tmpfs_dir
m.SOPS_BIN = sops_bin
m.AGE_KEYGEN_BIN = age_keygen_bin
m.pwd = types.SimpleNamespace(getpwnam=lambda name: types.SimpleNamespace(pw_uid=os.getuid(), pw_dir=str(homes[name])))
m.grp = types.SimpleNamespace(getgrnam=lambda name: types.SimpleNamespace(gr_gid=os.getgid()))

m.SOPS_CONFIG.write_text(json.dumps({
    "enabled": True,
    "sops_bin": str(sops_bin),
    "age_keygen_bin": str(age_keygen_bin),
    "sops_dir": str(sops_dir),
    "age_key_file": str(age_key),
    "tmpfs_dir": str(tmpfs_dir),
    "tmpfs_size": "16M",
}), encoding="utf-8")
os.chmod(m.SOPS_CONFIG, 0o600)

# Seed synthetic (non-real) legacy plaintext secrets for migration test
sample_secrets = {
    "valkey": (valkey_legacy, "requirepass dummy-valkey-pass-123456\n"),
    "omniroute": (homes["omniroute"] / ".config/vps-apps/secrets.env",
                  "API_KEY_SECRET=dummy-omni-api\nINITIAL_PASSWORD=dummy-init-pw\nREDIS_URL=redis://:dummy-valkey-pass-123456@valkey:6379\n"),
    "openclaw": (homes["openclaw"] / ".config/vps-apps/secrets.env",
                 "OMNIROUTE_API_KEY=dummy-oc-key\nOPENCLAW_GATEWAY_TOKEN=dummy-oc-gw\n"),
    "hermes": (homes["hermes"] / ".config/vps-apps/secrets.env",
               "API_SERVER_KEY=dummy-hermes-api\nHERMES_DASHBOARD_BASIC_AUTH_PASSWORD=dummy-dash-pw\n"),
    "hermes-qdrant": (homes["hermes"] / ".config/vps-apps/qdrant.env",
                      f"QDRANT__SERVICE__API_KEY={'c' * 64}\n"),
    "paperclip": (homes["paperclip"] / ".config/vps-apps/secrets.env",
                  "POSTGRES_PASSWORD=dummy-pc-pg\nBETTER_AUTH_SECRET=dummy-pc-auth\n"),
    "manifest": (homes["manifest"] / ".config/vps-apps/secrets.env",
                 f"POSTGRES_PASSWORD={'a' * 64}\nMANIFEST_ENCRYPTION_KEY={'b' * 64}\nBETTER_AUTH_SECRET=dummy-mf-auth\n"),
    "caddy": (caddy_legacy, "CF_DNS_API_TOKEN=dummy-cf-token\nVPS_DOMAIN=stub.example\n"),
}
for target, (p, text) in sample_secrets.items():
    p.write_text(text, encoding="utf-8")
    os.chmod(p, 0o600)

# Run full migrate: encrypt -> verify round-trip -> populate tmpfs -> shred/remove legacy plaintext
migrated, decrypted = m.sops_migrate_all(mount_tmpfs=False, chown_files=False)
check(set(migrated) == set(sample_secrets),
      f"{mode_label}: migrate encrypted and shredded all 8 VPS secret targets", (migrated, decrypted))

all_hidden = True
all_shredded = True
all_tmpfs_match = True
all_modes_ok = True
for target, (legacy_path, expected_text) in sample_secrets.items():
    enc_name, rt_name, _in_t, _enc_t, _ro, _rg, want_mode = m.SOPS_TARGETS[target]
    enc_path = sops_dir / enc_name
    rt_path = tmpfs_dir / rt_name
    if legacy_path.exists():
        all_shredded = False
    enc_raw = enc_path.read_text(encoding="utf-8")
    # Every dummy secret value must NOT appear in encrypted at-rest file
    for token in ("dummy-valkey-pass-123456", "dummy-omni-api", "dummy-oc-gw", "dummy-hermes-api",
                  "dummy-pc-auth", "a" * 64, "dummy-cf-token", "c" * 64):
        if token in enc_raw:
            all_hidden = False
    if rt_path.read_text(encoding="utf-8") != expected_text:
        all_tmpfs_match = False
    if stat.S_IMODE(os.lstat(enc_path).st_mode) != 0o600:
        all_modes_ok = False
    if stat.S_IMODE(os.lstat(rt_path).st_mode) != want_mode:
        all_modes_ok = False

check(all_shredded, f"{mode_label}: legacy plaintext .env/conf files were shredded and unlinked from disk")
check(all_hidden, f"{mode_label}: encrypted at-rest SOPS files contain zero plaintext secret values")
check(all_tmpfs_match, f"{mode_label}: decrypted RAM/tmpfs files match original plaintext byte-for-byte")
check(all_modes_ok, f"{mode_label}: at-rest encrypted files are 0600 and tmpfs files are 0600 (0640 for valkey)")

# Wipe tmpfs, then decrypt fresh from SOPS encrypted files only (simulating reboot)
wiped = m.sops_wipe_tmpfs()
check(set(wiped) == set(sample_secrets) and not list(tmpfs_dir.iterdir()),
      f"{mode_label}: wipe-tmpfs cleared every decrypted runtime secret from RAM")
redecrypted = m.sops_decrypt_all(mount_tmpfs=False, chown_files=False)
check(set(redecrypted) == set(sample_secrets)
      and (tmpfs_dir / "omniroute.env").read_text(encoding="utf-8") == sample_secrets["omniroute"][1]
      and (tmpfs_dir / "valkey.conf").read_text(encoding="utf-8") == sample_secrets["valkey"][1],
      f"{mode_label}: boot-time decrypt restored all 8 targets from encrypted SOPS files into tmpfs")

# 3. Wrong age key fails closed
wrong_out = tmpfs_dir / "wrong-key-test.env"
wrong_failed = False
try:
    m.sops_decrypt_file_to_tmpfs(
        sops_dir / "omniroute.sops.env", wrong_out,
        age_key_path=wrong_key, sops_bin=sops_bin,
        input_type="dotenv", output_type="dotenv", owner=None, group=None, mode=0o600,
    )
except RuntimeError:
    wrong_failed = True
check(wrong_failed and not wrong_out.exists(),
      f"{mode_label}: decrypt with wrong age key fails closed without writing tmpfs file")

# 4. Symlink traversal rejections across every secret/key/tmpfs/shred path
decoy = t / "decoy-file"
decoy.write_text("DO_NOT_TOUCH=1\n", encoding="utf-8")
decoy_dir = t / "decoy-dir"
decoy_dir.mkdir()


def rejects(fn):
    try:
        fn()
        return False
    except OSError:
        return True


# 4a. Symlinked encrypted .sops.env file
sym_enc = sops_dir / "symlinked.sops.env"
sym_enc.symlink_to(sops_dir / "omniroute.sops.env")
r_sym_enc = rejects(lambda: m.sops_decrypt_file_to_tmpfs(
    sym_enc, tmpfs_dir / "out1.env", age_key_path=age_key, sops_bin=sops_bin, owner=None, group=None))

# 4b. Symlinked encrypted parent directory
sym_sops_parent = t / "linked-sops-dir"
sym_sops_parent.symlink_to(sops_dir, target_is_directory=True)
r_sym_enc_dir = rejects(lambda: m.sops_decrypt_file_to_tmpfs(
    sym_sops_parent / "omniroute.sops.env", tmpfs_dir / "out2.env",
    age_key_path=age_key, sops_bin=sops_bin, owner=None, group=None))

# 4c. Symlinked tmpfs target file
sym_tmpfs_target = tmpfs_dir / "sym-target.env"
sym_tmpfs_target.symlink_to(decoy)
r_sym_tmpfs_file = rejects(lambda: m.sops_decrypt_file_to_tmpfs(
    sops_dir / "omniroute.sops.env", sym_tmpfs_target,
    age_key_path=age_key, sops_bin=sops_bin, owner=None, group=None)) and decoy.read_text() == "DO_NOT_TOUCH=1\n"

# 4d. Symlinked tmpfs parent directory
sym_tmpfs_parent = t / "linked-tmpfs-dir"
sym_tmpfs_parent.symlink_to(decoy_dir, target_is_directory=True)
r_sym_tmpfs_dir = rejects(lambda: m.sops_decrypt_file_to_tmpfs(
    sops_dir / "omniroute.sops.env", sym_tmpfs_parent / "omniroute.env",
    age_key_path=age_key, sops_bin=sops_bin, owner=None, group=None)) and not (decoy_dir / "omniroute.env").exists()

# 4e. Symlinked age-key.txt
sym_age_key = etc_dir / "linked-age-key.txt"
sym_age_key.symlink_to(age_key)
r_sym_key = rejects(lambda: m.sops_decrypt_file_to_tmpfs(
    sops_dir / "omniroute.sops.env", tmpfs_dir / "out3.env",
    age_key_path=sym_age_key, sops_bin=sops_bin, owner=None, group=None))

# 4f. Symlinked plaintext target in shred_and_remove_file
sym_shred = t / "linked-legacy.env"
sym_shred.symlink_to(decoy)
r_sym_shred = rejects(lambda: m.shred_and_remove_file(sym_shred)) and decoy.read_text() == "DO_NOT_TOUCH=1\n"

# 4g. Symlinked sops-secrets.json config
sym_cfg = etc_dir / "linked-config.json"
sym_cfg.symlink_to(m.SOPS_CONFIG)
orig_cfg = m.SOPS_CONFIG
m.SOPS_CONFIG = sym_cfg
r_sym_cfg = rejects(lambda: m.sops_settings())
m.SOPS_CONFIG = orig_cfg

check(r_sym_enc and r_sym_enc_dir and r_sym_tmpfs_file and r_sym_tmpfs_dir and r_sym_key and r_sym_shred and r_sym_cfg,
      "symlink traversal rejected fail-closed on encrypted .sops.env, tmpfs targets, age key, config, and shred",
      (r_sym_enc, r_sym_enc_dir, r_sym_tmpfs_file, r_sym_tmpfs_dir, r_sym_key, r_sym_shred, r_sym_cfg))

# 5. Ansible tasks/docker.yml Manifest gate supports SOPS tmpfs override path and rejects symlinks/truncation.
docker_tasks = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/tasks/docker.yml").read_text())
gate_task = next(x for x in docker_tasks if x.get("name") == "Validate Manifest secrets or positive pre-bootstrap state")
gate_code = gate_task["ansible.builtin.command"]["argv"][3]

gbin = t / "gate-bin"
gbin.mkdir()
(gbin / "docker").write_text(f"""#!{sys.executable}
import sys
sys.stderr.write("Error: No such object: " + sys.argv[-1] + "\\n")
sys.exit(1)
""")
(gbin / "docker").chmod(0o755)
gate_env = {**os.environ, "PATH": f"{gbin}:{os.environ.get('PATH', '')}"}
mf_home = homes["manifest"]
(mf_home / "db").mkdir(exist_ok=True)

r_mf_ready = subprocess.run(
    [sys.executable, "-I", "-c", gate_code, str(mf_home), str(tmpfs_dir / "manifest.env")],
    capture_output=True, text=True, env=gate_env,
)
check(r_mf_ready.returncode == 0 and r_mf_ready.stdout.strip() == "ready",
      "Ansible Manifest gate returns ready when reading valid 64-hex keys from SOPS tmpfs manifest.env",
      (r_mf_ready.returncode, r_mf_ready.stdout, r_mf_ready.stderr))

sym_mf = tmpfs_dir / "sym-manifest.env"
sym_mf.symlink_to(tmpfs_dir / "manifest.env")
r_mf_sym = subprocess.run(
    [sys.executable, "-I", "-c", gate_code, str(mf_home), str(sym_mf)],
    capture_output=True, text=True, env=gate_env,
)
check(r_mf_sym.returncode != 0,
      "Ansible Manifest gate rejects symlinked SOPS tmpfs manifest.env", r_mf_sym.returncode)

trunc_mf = tmpfs_dir / "trunc-manifest.env"
trunc_mf.write_text("POSTGRES_PASSWORD=short\n", encoding="utf-8")
r_mf_trunc = subprocess.run(
    [sys.executable, "-I", "-c", gate_code, str(mf_home), str(trunc_mf)],
    capture_output=True, text=True, env=gate_env,
)
check(r_mf_trunc.returncode != 0,
      "Ansible Manifest gate rejects truncated SOPS tmpfs manifest.env", r_mf_trunc.returncode)

# 6. Separate host.lock vs secrets.lock: nested host -> secrets decrypt/migrate never deadlocks,
#    while concurrent host runs and concurrent secrets runs remain strictly serialized.
orig_geteuid = os.geteuid
orig_decrypt = m.sops_decrypt_all
orig_migrate = m.sops_migrate_all
m.os.geteuid = lambda: 0
m.sops_decrypt_all = lambda: orig_decrypt(mount_tmpfs=False, chown_files=False)
m.sops_migrate_all = lambda: orig_migrate(mount_tmpfs=False, chown_files=False)
host_lock = m.acquire_lock("host.lock")
try:
    nested_ok = True
    try:
        m.main(["secrets", "decrypt"])
        m.main(["secrets", "migrate"])
    except BaseException:
        nested_ok = False
    host_contended = False
    try:
        m.acquire_lock("host.lock")
    except SystemExit:
        host_contended = True
finally:
    host_lock.close()
    m.os.geteuid = orig_geteuid
    m.sops_decrypt_all = orig_decrypt
    m.sops_migrate_all = orig_migrate

sec_lock = m.acquire_lock("secrets.lock")
try:
    sec_contended = False
    try:
        m.acquire_lock("secrets.lock")
    except SystemExit:
        sec_contended = True
finally:
    sec_lock.close()

check(nested_ok and host_contended and sec_contended,
      "separate host.lock and secrets.lock prevent nested host->secrets deadlock while serializing concurrent runs",
      (nested_ok, host_contended, sec_contended))

# 7. Hard-link refusal and inode-mismatch refusal in shred_and_remove_file and sops_migrate_all.
hl_orig = t / "hardlink-secret.env"
hl_twin = t / "hardlink-twin.env"
hl_orig.write_text("KEEP_HARDLINK=1\n", encoding="utf-8")
os.link(hl_orig, hl_twin)
hl_shred_rejected = rejects(lambda: m.shred_and_remove_file(hl_orig))
hl_intact = hl_orig.exists() and hl_twin.exists() and hl_twin.read_text(encoding="utf-8") == "KEEP_HARDLINK=1\n"

# Also verify sops_migrate_all refuses a hard-linked legacy plaintext secret file
hl_legacy = homes["omniroute"] / ".config/vps-apps/secrets.env"
hl_legacy_twin = t / "omniroute-hardlink-twin.env"
hl_legacy.write_text("API_KEY_SECRET=hardlink-keep\n", encoding="utf-8")
os.link(hl_legacy, hl_legacy_twin)
hl_migrate_rejected = rejects(lambda: m.sops_migrate_all(mount_tmpfs=False, chown_files=False))
hl_migrate_intact = hl_legacy.exists() and hl_legacy_twin.read_text(encoding="utf-8") == "API_KEY_SECRET=hardlink-keep\n"
hl_legacy.unlink()
hl_legacy_twin.unlink()

# Inode-mismatch refusal: file replaced with a different inode between read and shred
ino_path = t / "inode-swap.env"
ino_path.write_text("ORIGINAL=1\n", encoding="utf-8")
_raw_bytes, orig_ident = m.read_regular_file_checked(ino_path, require_single_link=True)
ino_replacement = t / "inode-replacement.env"
ino_replacement.write_text("REPLACED=2\n", encoding="utf-8")
os.replace(ino_replacement, ino_path)
ino_rejected = rejects(lambda: m.shred_and_remove_file(ino_path, expected_identity=orig_ident))
ino_intact = ino_path.exists() and ino_path.read_text(encoding="utf-8") == "REPLACED=2\n"

check(hl_shred_rejected and hl_intact and hl_migrate_rejected and hl_migrate_intact and ino_rejected and ino_intact,
      "shred and migration refuse hard-linked files (st_nlink != 1) and inode-identity mismatches without data loss",
      (hl_shred_rejected, hl_intact, hl_migrate_rejected, hl_migrate_intact, ino_rejected, ino_intact))

# 8. Clean disable / rollback path when vps_app_host_sops_secrets_enabled is false,
#    plus full reversible round-trip (migrate -> export-legacy -> wipe-tmpfs -> legacy Manifest gate ready).
main_tasks = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/tasks/main.yml").read_text())
disable_inc = [x for x in main_tasks if x.get("ansible.builtin.include_tasks") == "sops_secrets_disable.yml"]
disable_tasks = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/tasks/sops_secrets_disable.yml").read_text())
task_names = [x.get("name", "") for x in disable_tasks]
idx_export = next((i for i, x in enumerate(disable_tasks)
                   if "secrets export-legacy" in str(x.get("ansible.builtin.command", ""))), -1)
idx_stop = next((i for i, x in enumerate(disable_tasks)
                 if (x.get("ansible.builtin.systemd_service") or {}).get("name") == "vps-apps-secrets.service"
                 and (x.get("ansible.builtin.systemd_service") or {}).get("enabled") is False
                 and (x.get("ansible.builtin.systemd_service") or {}).get("state") == "stopped"), -1)
idx_rm = next((i for i, x in enumerate(disable_tasks)
               if (x.get("ansible.builtin.file") or {}).get("path") == "/etc/vps-apps/sops-secrets.json"
               and (x.get("ansible.builtin.file") or {}).get("state") == "absent"), -1)
removed_paths = [(x.get("ansible.builtin.file") or {}).get("path")
                 for x in disable_tasks if (x.get("ansible.builtin.file") or {}).get("state") == "absent"]
check(len(disable_inc) == 1 and "not (vps_app_host_sops_secrets_enabled | bool)" in str(disable_inc[0].get("when"))
      and 0 <= idx_export < idx_stop < idx_rm
      and removed_paths == ["/etc/vps-apps/sops-secrets.json"],
      "disabling SOPS mode exports legacy secrets BEFORE stopping/disabling vps-apps-secrets.service and removing only sops-secrets.json",
      (disable_inc, idx_export, idx_stop, idx_rm, removed_paths, task_names))

# Execute reversible rollback round-trip (under active host.lock to also prove zero deadlock on disable apply):
# symlinked encrypted file check is not active here; remove symlinked decoy from section 4 first.
sym_enc.unlink()
sym_tmpfs_target.unlink()
sym_mf.unlink()
trunc_mf.unlink()

# Missing ciphertext for an active tmpfs target must abort fail-closed BEFORE wipe so durable keys are never lost.
mf_enc = sops_dir / "manifest.sops.env"
mf_enc_bak = t / "manifest.sops.env.bak"
os.replace(mf_enc, mf_enc_bak)
missing_cipher_failed = False
try:
    m.sops_export_legacy(chown_files=False)
except RuntimeError as exc:
    missing_cipher_failed = "missing ciphertext for active tmpfs target manifest" in str(exc)
mf_tmpfs_untouched = (tmpfs_dir / "manifest.env").read_text(encoding="utf-8") == sample_secrets["manifest"][1]
no_partial_legacy = all(not lp.exists() for lp, _ in sample_secrets.values())
os.replace(mf_enc_bak, mf_enc)
check(missing_cipher_failed and mf_tmpfs_untouched and no_partial_legacy,
      f"{mode_label}: export-legacy aborts fail-closed when manifest ciphertext is missing while tmpfs/manifest.env exists, leaving tmpfs untouched and writing zero partial legacy files",
      (missing_cipher_failed, mf_tmpfs_untouched, no_partial_legacy))

orig_geteuid2 = os.geteuid
orig_export = m.sops_export_legacy
m.os.geteuid = lambda: 0
m.sops_export_legacy = lambda: orig_export(chown_files=False)
rb_host_lock = m.acquire_lock("host.lock")
try:
    m.main(["secrets", "export-legacy"])
finally:
    rb_host_lock.close()
    m.os.geteuid = orig_geteuid2
    m.sops_export_legacy = orig_export

m.sops_wipe_tmpfs()

rb_all_restored = True
rb_modes_ok = True
rb_enc_preserved = age_key.exists()
for target, (legacy_path, expected_text) in sample_secrets.items():
    enc_name = m.SOPS_TARGETS[target][0]
    want_mode = 0o640 if target == "valkey" else 0o600
    if not (sops_dir / enc_name).exists():
        rb_enc_preserved = False
    if not legacy_path.exists() or legacy_path.read_text(encoding="utf-8") != expected_text:
        rb_all_restored = False
    elif stat.S_IMODE(os.lstat(legacy_path).st_mode) != want_mode:
        rb_modes_ok = False

r_mf_legacy = subprocess.run(
    [sys.executable, "-I", "-c", gate_code, str(mf_home)],
    capture_output=True, text=True, env=gate_env,
)
# Symlinked legacy destination refuses export-legacy without touching decoy
legacy_oc = homes["openclaw"] / ".config/vps-apps/secrets.env"
legacy_oc.unlink()
legacy_oc.symlink_to(decoy)
export_sym_rejected = rejects(lambda: orig_export(chown_files=False)) and decoy.read_text() == "DO_NOT_TOUCH=1\n"
legacy_oc.unlink()

# When sops-secrets.json is absent, export-legacy is a clean no-op
m.SOPS_CONFIG.unlink()
export_noop = orig_export(chown_files=False) == []

check(rb_all_restored and rb_modes_ok and rb_enc_preserved
      and r_mf_legacy.returncode == 0 and r_mf_legacy.stdout.strip() == "ready"
      and export_sym_rejected and export_noop and not list(tmpfs_dir.iterdir()),
      f"{mode_label}: reversible rollback (migrate -> export-legacy -> wipe-tmpfs) restores all 8 legacy files (0600/0640), passes legacy Manifest gate, preserves encrypted backups, and rejects symlinks",
      (rb_all_restored, rb_modes_ok, rb_enc_preserved, r_mf_legacy.returncode, r_mf_legacy.stdout, export_sym_rejected, export_noop))

# 9. Unconditional SHA-256-verified age 1.3.2 install (tasks/age.yml) for hermes-move-ship even when SOPS is off.
import tarfile as _tarfile

age_inc_idx = next((i for i, x in enumerate(main_tasks) if x.get("ansible.builtin.include_tasks") == "age.yml"), -1)
sops_inc_idx = next((i for i, x in enumerate(main_tasks) if x.get("ansible.builtin.include_tasks") == "sops_secrets.yml"), -1)
check(age_inc_idx >= 0 and age_inc_idx < sops_inc_idx and "when" not in main_tasks[age_inc_idx],
      "tasks/main.yml includes tasks/age.yml unconditionally before tasks/sops_secrets.yml",
      (age_inc_idx, sops_inc_idx, main_tasks[age_inc_idx] if age_inc_idx >= 0 else None))

age_tasks = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/tasks/age.yml").read_text())
sops_tasks = yaml.safe_load((root / "hosts/ansible/roles/vps_app_host/tasks/sops_secrets.yml").read_text())
dl_task = next(x for x in age_tasks if "ansible.builtin.get_url" in x)
unpack_task = next(x for x in age_tasks if "ansible.builtin.command" in x)
link_task = next(x for x in age_tasks if (x.get("ansible.builtin.file") or {}).get("state") == "link")
link_dests = [item["dest"] for item in link_task.get("loop", [])]
sops_raw = (root / "hosts/ansible/roles/vps_app_host/tasks/sops_secrets.yml").read_text()

check("sha256:{{ vps_app_host_sops_age_sha256 }}" == dl_task["ansible.builtin.get_url"].get("checksum")
      and "age-v{{ vps_app_host_sops_age_version }}-linux-amd64.tar.gz" in dl_task["ansible.builtin.get_url"].get("url", "")
      and "/usr/local/bin/age" in link_dests
      and "/usr/local/bin/age-keygen" in link_dests
      and "{{ vps_app_host_sops_bin_dir }}/age" in link_dests
      and "{{ vps_app_host_sops_bin_dir }}/age-keygen" in link_dests
      and "age-v{{ vps_app_host_sops_age_version }}" not in sops_raw
      and "/usr/local/bin/age" not in (root / "hosts/ansible/roles/vps_app_host/tasks/sops_secrets_disable.yml").read_text(),
      "tasks/age.yml downloads SHA-256-verified age, links /usr/local/bin/age and libexec, sops_secrets.yml avoids duplicate age unpack, and disable leaves age intact",
      (dl_task["ansible.builtin.get_url"], link_dests))

# Execute the exact tasks/age.yml unpack script against synthetic good, partial/corrupted, symlinked, and incomplete tarballs.
unpack_code = unpack_task["ansible.builtin.command"]["argv"][3]
unpack_code_test = (
    unpack_code
    .replace("os.fchown(f.fileno(), 0, 0)", "pass")
    .replace("st.st_uid != 0 or st.st_gid != 0 or ", "")
)
age_out = t / "age-unpack-out"
age_out.mkdir()
good_tgz = t / "age-good.tar.gz"
with _tarfile.open(good_tgz, "w:gz") as tf:
    for member_name, body in (("age/age", b"#!/bin/sh\necho age\n"), ("age/age-keygen", b"#!/bin/sh\necho keygen\n"), ("age/LICENSE", b"BSD\n")):
        info = _tarfile.TarInfo(member_name)
        info.size = len(body)
        tf.addfile(info, subprocess.io.BytesIO(body) if hasattr(subprocess, "io") else __import__("io").BytesIO(body))

r_good = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                        capture_output=True, text=True)
r_idem = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                        capture_output=True, text=True)
age_bin_out = age_out / "age-1.3.2"
keygen_bin_out = age_out / "age-keygen-1.3.2"
# Partial install / same-length corruption repair for BOTH age-1.3.2 and age-keygen-1.3.2.
age_bin_out.unlink()
r_repair_missing = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                                  capture_output=True, text=True)
age_bin_out.write_bytes(b"#!/bin/sh\necho BAD\n")  # exact same length as b"#!/bin/sh\necho age\n"
r_repair_corrupt = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                                  capture_output=True, text=True)
keygen_bin_out.unlink()
r_repair_kg_missing = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                                     capture_output=True, text=True)
keygen_bin_out.write_bytes(b"#!/bin/sh\necho BADKEY\n")  # exact same length as b"#!/bin/sh\necho keygen\n"
r_repair_kg_corrupt = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(good_tgz), str(age_out), "1.3.2"],
                                     capture_output=True, text=True)
# Verify hermes-move-ship.py's find_age() finds the symlinked /usr/local/bin/age form on PATH.
usr_local_bin = t / "usr-local-bin"
usr_local_bin.mkdir()
(age_out / "age").symlink_to("age-1.3.2")
(usr_local_bin / "age").symlink_to(age_out / "age")
ship_loader = importlib.machinery.SourceFileLoader(
    "hermes_move_ship", str(root / "hosts/ansible/roles/vps_app_host/files/hermes-move-ship.py")
)
ship_mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hermes_move_ship", ship_loader))
ship_loader.exec_module(ship_mod)
old_path = os.environ.get("PATH", "")
os.environ["PATH"] = str(usr_local_bin)
try:
    found_age = ship_mod.find_age()
finally:
    os.environ["PATH"] = old_path

check(r_good.returncode == 0 and "changed:" in r_good.stdout
      and r_idem.returncode == 0 and "changed:" not in r_idem.stdout
      and r_repair_missing.returncode == 0 and "age-1.3.2" in r_repair_missing.stdout
      and r_repair_corrupt.returncode == 0 and "age-1.3.2" in r_repair_corrupt.stdout
      and r_repair_kg_missing.returncode == 0 and "age-keygen-1.3.2" in r_repair_kg_missing.stdout
      and r_repair_kg_corrupt.returncode == 0 and "age-keygen-1.3.2" in r_repair_kg_corrupt.stdout
      and age_bin_out.is_file() and stat.S_IMODE(age_bin_out.stat().st_mode) == 0o755
      and age_bin_out.read_bytes() == b"#!/bin/sh\necho age\n"
      and keygen_bin_out.is_file() and stat.S_IMODE(keygen_bin_out.stat().st_mode) == 0o755
      and keygen_bin_out.read_bytes() == b"#!/bin/sh\necho keygen\n"
      and not (age_out / "LICENSE").exists()
      and found_age == str(usr_local_bin / "age"),
      "tasks/age.yml unpacks only age and age-keygen (0755), is idempotent, repairs missing/same-length-corrupted age and age-keygen binaries, and hermes-move-ship find_age() resolves symlinked PATH binary",
      (r_good.returncode, r_good.stdout, r_idem.stdout, r_repair_missing.stdout, r_repair_corrupt.stdout, r_repair_kg_missing.stdout, r_repair_kg_corrupt.stdout, found_age))

sym_tgz = t / "age-sym.tar.gz"
with _tarfile.open(sym_tgz, "w:gz") as tf:
    sinfo = _tarfile.TarInfo("age/age")
    sinfo.type = _tarfile.SYMTYPE
    sinfo.linkname = "/bin/sh"
    tf.addfile(sinfo)
    kinfo = _tarfile.TarInfo("age/age-keygen")
    kinfo.size = 4
    tf.addfile(kinfo, __import__("io").BytesIO(b"data"))
age_bad_out = t / "age-bad-out"
age_bad_out.mkdir()
r_sym_age = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(sym_tgz), str(age_bad_out), "1.3.2"],
                           capture_output=True, text=True)

miss_tgz = t / "age-miss.tar.gz"
with _tarfile.open(miss_tgz, "w:gz") as tf:
    kinfo = _tarfile.TarInfo("age/age")
    kinfo.size = 4
    tf.addfile(kinfo, __import__("io").BytesIO(b"data"))
r_miss_age = subprocess.run([sys.executable, "-I", "-c", unpack_code_test, str(miss_tgz), str(age_bad_out), "1.3.2"],
                            capture_output=True, text=True)

check(r_sym_age.returncode != 0 and "non-regular" in r_sym_age.stderr
      and r_miss_age.returncode != 0 and "missing expected members" in r_miss_age.stderr,
      "tasks/age.yml unpack refuses symlinked or incomplete age tarballs fail-closed",
      (r_sym_age.returncode, r_sym_age.stderr, r_miss_age.returncode, r_miss_age.stderr))

sys.exit(fail)
PY
