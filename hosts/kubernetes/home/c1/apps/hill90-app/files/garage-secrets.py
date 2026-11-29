"""Make the S3 server's secrets once on the state volume (they survive restarts): the cluster secret, the admin token, and the access key
pair the API uses. Runs before Garage and the API start. Garage's key ids are GK plus 24 hex digits, secrets 64 hex digits."""
import os
import secrets

S = "/state"
os.umask(0o077)
for name, make in (("garage-rpc", lambda: secrets.token_hex(32)), ("garage-admin", lambda: secrets.token_hex(32)),
                   ("minio-access", lambda: "GK" + secrets.token_hex(12)), ("minio-secret", lambda: secrets.token_hex(32))):
    path = os.path.join(S, name)
    if not (os.path.exists(path) and os.path.getsize(path) > 0):
        with open(path, "w") as f:
            f.write(make())
print("garage secrets ready")
