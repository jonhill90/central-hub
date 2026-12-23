# admin: the agent box's secrets-store wrapper only (D-0038 rule 6), the same paths as the earlier VM
# role's policy-admin.hcl.j2, removed with the VM code (D-0058; git history).
# It manages the store's contents, SSH CAs (D-0064), mounts, logins and policies, takes and restores
# snapshots and makes recovery keys. It reads the Raft peers, leader and term, which the restore
# drill compares before and after. Because it can write any policy and any login, it can grant itself
# anything: treat it as root. What limits it is where it runs: its IDs live only in the box's keys
# folder, it logs in only from the box's address, and its tokens last 15 minutes, an hour at most.
path "kv/*"                       { capabilities = ["create", "read", "update", "delete", "list"] }
path "ssh-user/*"                 { capabilities = ["create", "read", "update", "delete", "list"] }
path "ssh-host/*"                 { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/policies/acl/*"         { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/auth"                   { capabilities = ["read"] }
path "sys/auth/*"                 { capabilities = ["create", "read", "update", "delete", "sudo"] }
path "auth/*"                     { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/mounts"                 { capabilities = ["read"] }
path "sys/mounts/*"               { capabilities = ["create", "read", "update", "delete"] }
path "sys/storage/raft/snapshot"  { capabilities = ["read", "update"] }
# Forced restore: only the box's restore-rebuilt calls it, onto a rebuilt dev store under its guards (pick 238).
path "sys/storage/raft/snapshot-force" { capabilities = ["update"] }
path "sys/storage/raft/configuration"   { capabilities = ["read"] }
path "sys/storage/raft/autopilot/state" { capabilities = ["read"] }
path "sys/rotate/recovery/*"      { capabilities = ["create", "read", "update", "delete", "sudo"] }
path "sys/audit"                  { capabilities = ["read", "sudo"] }
