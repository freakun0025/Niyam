# Run these targets from the repository root, on macOS or inside Ubuntu (WSL).
SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

# Ansible ignores a config in a world-writable directory such as /mnt/c unless it is named here.
export ANSIBLE_CONFIG := $(CURDIR)/ansible/ansible.cfg

# The project targets 3.12, and a bare python3 can resolve to an interpreter whose
# ensurepip is broken, which fails venv creation inside Jenkins.
PYTHON ?= $(shell command -v python3.12 2>/dev/null || command -v python3)
VENV ?= $(HOME)/.local/share/niyam-api-dev
VENV_STAMP := $(VENV)/.installed
API_REQUIREMENTS := services/api/requirements.txt services/api/requirements-dev.txt
PLAYBOOK := ansible-playbook -i ansible/inventory/hosts.ini
NGROK_ARCHIVE := https://bin.equinox.io/c/bNyj1mQVY4c/ngrok-v3-stable-linux-amd64.tgz
VAULT_PASS_FILE ?= $(HOME)/.niyam-vault-pass
VAULT_FLAGS ?= $(if $(wildcard $(VAULT_PASS_FILE)),--vault-password-file "$(VAULT_PASS_FILE)",--ask-vault-pass)
# Only the Debian tasks use become, so macOS must not be asked for a sudo password.
BECOME_FLAGS ?= $(if $(filter Darwin,$(shell uname -s)),,--ask-become-pass)

.PHONY: help dev dev-ingest down test test-local lint eval eval-live bootstrap platform cluster-up deploy rollback vault-reseed check-tag agent-install relay-install

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

dev: ## Build and run the local Compose stack
	docker compose up --build

dev-ingest: ## Index the test circulars into the local stack
	docker compose run --rm --no-deps api python -m app.ingest.cli --manifest /data/fixtures/manifest.yaml

down: ## Stop the local Compose stack
	docker compose down

test: ## Run lint and unit tests inside Docker, as CI does
	docker build -f services/api/Dockerfile --target test -t niyam-api-test:local .

$(VENV_STAMP): $(API_REQUIREMENTS)
	"$(PYTHON)" -m venv "$(VENV)"
	"$(VENV)/bin/pip" install --quiet --disable-pip-version-check $(addprefix -r ,$(API_REQUIREMENTS))
	touch "$@"

test-local: $(VENV_STAMP) ## Run unit tests in a local virtual environment
	cd services/api && PYTHONDONTWRITEBYTECODE=1 "$(VENV)/bin/python" -m pytest -q -p no:cacheprovider

lint: $(VENV_STAMP) ## Check Python lint and formatting
	cd services/api && "$(VENV)/bin/ruff" check --no-cache --config pyproject.toml . ../../eval && "$(VENV)/bin/ruff" format --no-cache --config pyproject.toml --check . ../../eval

eval: $(VENV_STAMP) ## Evaluate the local stack on the test circulars
	"$(VENV)/bin/python" eval/run_eval.py --base-url http://localhost:8000 --stage ci --subset fixture

eval-live: $(VENV_STAMP) ## Evaluate the cluster on the real corpus
	"$(VENV)/bin/python" eval/run_eval.py --base-url http://127.0.0.1 --host-header niyam.local --stage live --subset corpus

check-tag:
	@[[ "$(TAG)" =~ ^[0-9a-f]{7,40}$$ ]] || { echo "TAG must be a git SHA, for example: make $(firstword $(MAKECMDGOALS)) TAG=$$(git rev-parse --short=7 HEAD)" >&2; exit 2; }

bootstrap: check-tag ## Set up the whole platform: make bootstrap TAG=<sha>
	$(PLAYBOOK) ansible/playbooks/site.yml -e image_tag=$(TAG) $(BECOME_FLAGS) $(VAULT_FLAGS)

# Everything the pipeline depends on, without releasing an image. Use this when the
# Jenkins job is the thing that deploys: it needs no TAG, because the app and ingest
# roles are left to deploy.yml.
platform: ## Prepare the cluster and services, leaving the app to Jenkins
	$(PLAYBOOK) ansible/playbooks/site.yml --tags common,cluster,ollama,qdrant $(BECOME_FLAGS) $(VAULT_FLAGS)

cluster-up: ## Start the cluster and refresh the Jenkins kubeconfig
	$(PLAYBOOK) ansible/playbooks/site.yml --tags cluster $(BECOME_FLAGS) $(VAULT_FLAGS)

deploy: check-tag ## Release one image tag: make deploy TAG=<sha>
	$(PLAYBOOK) ansible/playbooks/deploy.yml -e image_tag=$(TAG) $(VAULT_FLAGS)

# Dev-mode Vault starts empty after a restart, which leaves pods at Init:0/1 until
# the key is back (WHAT_WILL_BREAK B12, B34). No TAG: the app roles are skipped.
vault-reseed: ## Re-seed dev-mode Vault after a laptop or cluster restart
	$(PLAYBOOK) ansible/playbooks/deploy.yml --tags vault $(VAULT_FLAGS)

# Redeploys last_good_tag from ConfigMap niyam-release. No TAG: the playbook reads it.
rollback: ## Return to the last release that passed verification
	$(PLAYBOOK) ansible/playbooks/rollback.yml $(VAULT_FLAGS)

agent-install: ## Install and start the Ubuntu Jenkins agent service
	@test -s "$(HOME)/.niyam-jenkins-agent-secret" || { echo "Save the agent secret to ~/.niyam-jenkins-agent-secret first" >&2; exit 2; }
	install -D -m 0755 scripts/jenkins-agent.sh "$(HOME)/.local/bin/niyam-jenkins-agent"
	install -D -m 0644 scripts/niyam-jenkins-agent.service "$(HOME)/.config/systemd/user/niyam-jenkins-agent.service"
	systemctl --user daemon-reload
	systemctl --user enable niyam-jenkins-agent.service
	systemctl --user restart niyam-jenkins-agent.service
	loginctl enable-linger "$$(id -un)"

relay-install: ## Install and start the ngrok GitHub webhook tunnel
	@command -v ngrok >/dev/null || { mkdir -p "$(HOME)/.local/bin"; curl -fsSL "$(NGROK_ARCHIVE)" | tar -xz -C "$(HOME)/.local/bin" ngrok; }
	@mkdir -p "$(HOME)/.config/ngrok"
	@test -s "$(HOME)/.config/ngrok/ngrok.yml" || { w="$$(wslpath "$$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r')")/ngrok/ngrok.yml"; test -s "$$w" && ln -sf "$$w" "$(HOME)/.config/ngrok/ngrok.yml"; } || { echo "Run: ngrok config add-authtoken <token>" >&2; exit 2; }
	install -D -m 0644 scripts/ngrok-webhook-policy.yml "$(HOME)/.config/niyam/ngrok-webhook-policy.yml"
	install -D -m 0755 scripts/webhook-relay.sh "$(HOME)/.local/bin/niyam-webhook-relay"
	install -D -m 0644 scripts/niyam-webhook-relay.service "$(HOME)/.config/systemd/user/niyam-webhook-relay.service"
	systemctl --user daemon-reload
	systemctl --user enable niyam-webhook-relay.service
	systemctl --user restart niyam-webhook-relay.service
