# common

Prepares the host. On Debian (Ubuntu on WSL) it installs base packages, creates a shared
Ansible environment in `/opt/niyam-ansible`, and adds the `jenkins` user to the `docker`
group when Jenkins is installed; that path needs sudo. On macOS it only verifies that the
prerequisites from `docs/HANDOFF.md` section 2 are on `PATH` and that the Ansible
interpreter can import the Kubernetes libraries, because those tools are installed with
Homebrew by hand and Jenkins runs as the logged-in user.
