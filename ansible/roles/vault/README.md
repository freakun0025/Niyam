# vault

Installs HashiCorp Vault and the Agent Injector from the official chart (a third-party
chart installed by Ansible, which AGENTS section 5 allows), then configures KV v2,
the Kubernetes auth method, the `niyam-api` policy and role, and seeds the Qdrant API
key from `ansible/group_vars/all/vault.yml`.

Vault runs in **dev mode**: no unseal and no storage, which suits a laptop but loses
everything on restart. `deploy.yml` therefore runs this role before every release, and
`make vault-reseed` repairs it by hand after a reboot (WHAT_WILL_BREAK B12, B34).

Pods receive the key as a file at `/vault/secrets/qdrant` through injector annotations;
no application secret is ever stored in a Kubernetes Secret (PRD AR-1).
