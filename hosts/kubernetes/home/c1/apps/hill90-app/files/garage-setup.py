"""Set Garage up through its admin API, idempotently, then check again every 5 minutes: one node in the layout, the API's access key
imported with permission to create buckets, and the three buckets the app uses, each open to that key. Garage starts empty, with no layout,
so until this has run it answers no S3 request."""
import json
import time
import urllib.error
import urllib.request

ADMIN = "http://127.0.0.1:3903"
TOKEN = open("/state/garage-admin").read().strip()
KEY_ID = open("/state/minio-access").read().strip()
KEY_SECRET = open("/state/minio-secret").read().strip()
BUCKETS = ("user-avatars", "agent-avatars", "chat-attachments")


def call(method, path, body=None):
    req = urllib.request.Request(ADMIN + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=15) as r:
        raw = r.read()
        return json.loads(raw) if raw else {}


def ensure():
    status = call("GET", "/v2/GetClusterStatus")
    if status["layoutVersion"] == 0:
        node = status["nodes"][0]["id"]
        call("POST", "/v2/UpdateClusterLayout", {"roles": [{"id": node, "zone": "lab", "capacity": 1073741824, "tags": []}]})
        call("POST", "/v2/ApplyClusterLayout", {"version": 1})
        print("layout applied: one node, 1 GiB", flush=True)
    try:
        call("GET", "/v2/GetKeyInfo?id=" + KEY_ID)
    except urllib.error.HTTPError:
        call("POST", "/v2/ImportKey", {"accessKeyId": KEY_ID, "secretAccessKey": KEY_SECRET, "name": "hill90-app"})
        print("key imported", flush=True)
    call("POST", "/v2/UpdateKey?id=" + KEY_ID, {"allow": {"createBucket": True}})
    for name in BUCKETS:
        try:
            bucket = call("GET", "/v2/GetBucketInfo?globalAlias=" + name)
        except urllib.error.HTTPError:
            bucket = call("POST", "/v2/CreateBucket", {"globalAlias": name})
            print("bucket created: " + name, flush=True)
        call("POST", "/v2/AllowBucketKey", {"bucketId": bucket["id"], "accessKeyId": KEY_ID,
                                             "permissions": {"read": True, "write": True, "owner": True}})


while True:
    try:
        ensure()
        wait = 300
    except Exception as e:  # Garage is still starting, or the layout is still settling: say so and retry
        print("garage setup waiting: %s: %s" % (type(e).__name__, str(e)[:120]), flush=True)
        wait = 5
    time.sleep(wait)
