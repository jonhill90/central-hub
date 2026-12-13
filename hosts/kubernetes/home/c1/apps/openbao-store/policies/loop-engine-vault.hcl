# loop-engine-vault: loop-engine's workbench vault (its secretVault.backend openbao), through the Kubernetes login's role
# loop-engine (docs/runbooks/run-loop-engine-on-c1.md, "The vault in OpenBao", step 1, word for word; test_openbao_container.sh
# holds the two equal). Its own prefix only: no other kv path, no login, no policy. Self-init does not make it and no role
# names it yet: the owner writes it and the role through the admin AppRole, a secrets step (CLAUDE.md rule 1).
path "kv/data/c1/workbench/*" { capabilities = ["create", "update", "read", "delete"] }
path "kv/metadata/c1/workbench/*" { capabilities = ["list", "read", "delete"] }
