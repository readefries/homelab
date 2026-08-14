# FreeBSD-native Forgejo Actions runner

Bare-metal counterpart to the k8s `codeberg-runner` (`../../codeberg-runner/helm/`,
deployed via the k3s-side `host-config/ansible`): that one runs the `forgejo-runner`
container image with docker-in-docker on the cluster, registered under whatever
labels a normal Linux/docker Actions workflow expects. This jail runs the FreeBSD
`forgejo-runner` **port** (`act_runner`) directly, one per host (`midgard`,
`asgard`), registered under a distinct `bsd` label — for workflows that need a real
FreeBSD build environment, not a Linux container. First use case: building the
patched NSD in `../authdns/README.md`'s "Custom NSD build (temporary)" section,
which needs FreeBSD's own toolchain and `./configure` flags, not something a docker
container running Linux can produce.

Both jails register to the same Codeberg account as the k8s runner, reusing its
vaulted `codeberg_runner_token` (copied — not re-derived — into this tree's
`group_vars/all/vault.yaml`; both `ansible.cfg`s share the same
`vault_password_file`, so the ciphertext is portable as-is).

## Targeting this runner from a workflow

```yaml
jobs:
  build:
    runs-on: bsd
```

That's it — no `container:` block. `runs-on: bsd` matches the `bsd:host` label both
jails register with.

## The one real constraint: no JS actions

`:host` in `bsd:host` (set at registration time, in the `codeberg-runner-bsd` role —
not in `files/act_runner.conf`) means "host" execution: job steps run directly in
the jail via `sh`/`bash`, with **no per-job container at all**. That has one
consequence every workflow targeting `runs-on: bsd` must respect:

**Do not use `uses: actions/*`-style JS actions** — `actions/checkout`,
`actions/setup-*`, `actions/cache`, etc. Those actions declare `using: node20` (or
similar) in their `action.yml` and need a Node.js runtime to execute; GitHub/
Forgejo's hosted runners (and the k8s docker-based runner here) get that for free
from the job container image or an auto-downloaded tool-cache binary, and there is
no official FreeBSD build of Node in that tool cache for `act_runner` to fetch
instead. A workflow step that uses a JS action here will fail trying to launch a
runtime that doesn't exist.

Use plain `run:` shell steps instead — everything this runner needs to do (clone a
repo, install packages, build something) is a shell command anyway:

```yaml
steps:
  - run: git clone --depth 1 https://github.com/some/repo.git src
  - run: doas pkg install -y autoconf automake libtool flex bison
  - run: cd src && autoreconf -fi && ./configure && make
```

## Installing packages mid-job

The port's rc.d script always drops the daemon (and therefore every job step) to an
unprivileged `act_runner` user — there's no rcvar to run it as root, unlike every
other service in this repo. Rather than override that or run the whole daemon as
root (this jail repeatedly executes CI-triggered job content, a different trust
level than e.g. AdGuard Home's "jail is the boundary" justification for running as
root), `files/doas.conf` grants exactly one passwordless rule: `act_runner` may run
`pkg` as root, nothing else. A job step that needs a package prefixes the command
with `doas`, as in the example above.

## Registering / re-registering

Registration (`act_runner register`) is a one-time, stateful call to Codeberg — it
mints a runner identity and secret and writes it to `/var/db/act_runner/.runner`
inside the jail. The `codeberg-runner-bsd` Ansible role only calls it when that file
is missing. To force re-registration (e.g. after deleting the runner from the
Codeberg UI), remove that file from the jail
(`bastille cmd codeberg_runner_bsd rm /var/db/act_runner/.runner`) and re-run
the role.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory ../host-config/ansible/site.yaml --tags codeberg-runner-bsd
```
