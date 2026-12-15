# Niyam: a DevOps framework for an automated SDLC

**CSE 816: Software Production Engineering, Final Project**
Garv Rajput (IMT2023505) and Kunal Mittal (IMT2023533)

Niyam answers questions about Indian financial regulation and cites the circular each answer comes from. The application is intentionally small. The project is the DevOps framework around it: every `git push` is tested, evaluated, scanned, published, deployed to Kubernetes with zero downtime, verified, and rolled back automatically if it gets worse.

The full write-up is in [`docs/report/final-report.pdf`](docs/report/final-report.pdf).

## What the application does

The corpus is 30 documents: 6 RBI Master Directions for commercial banks and 24 SEBI circulars, split into 2,003 passages.

1. The question is embedded with **BAAI/bge-small-en-v1.5**, which runs inside the API pod.
2. **Qdrant** returns the closest passages from the `circulars_v1` collection.
3. If the best match scores below **0.68**, the API refuses without calling the language model.
4. Otherwise **qwen2.5:3b**, served by **Ollama**, answers using only those passages and cites each claim as `[n]`. An answer with no valid citation is refused.

## Tech stack

| Requirement | Implementation |
|---|---|
| Version control | Git and GitHub, one branch per milestone, merged to `main` through pull requests. Tags `v0.1.0` and `v0.2.0` |
| CI/CD | Jenkins declarative pipeline with 8 stages, triggered by a GitHub webhook through an ngrok tunnel, with SCM polling as a fallback |
| Containers | Docker, a 4-stage API image and an nginx web image. Docker Compose for development and for the pipeline's evaluation gate |
| Configuration management | Ansible: 4 playbooks and 8 roles that render 32 Kubernetes manifests from Jinja2 templates |
| Orchestration and scaling | Kubernetes on minikube v1.32.2: Deployments, StatefulSets, a DaemonSet, Jobs, an Ingress and an HPA |
| Logging and monitoring | Elasticsearch, Logstash, Kibana and Filebeat 8.17.4 in the cluster, with a 10-panel dashboard |
| Secrets | HashiCorp Vault with the Agent Injector, plus `ansible-vault` for bootstrap values |
| Security scanning | Trivy blocks images with fixable critical CVEs |

## Architecture

```mermaid
flowchart TB
    dev[Developer] -->|git push| gh[GitHub]
    gh -->|webhook via ngrok| jenkins[Jenkins pipeline]
    jenkins -->|push SHA-tagged images| hub[Docker Hub]
    jenkins -->|ansible-playbook deploy.yml| ansible[Ansible]
    ansible --> k8s

    subgraph k8s[Kubernetes cluster: minikube]
        ingress[Ingress nginx<br/>niyam.local, kibana.niyam.local, logstash.niyam.local]
        subgraph ns_app[namespace: niyam]
            web[niyam-web<br/>Deployment x2]
            api[niyam-api<br/>Deployment, HPA 2 to 4]
            ingest[niyam-ingest<br/>Job per release]
            qdrant[(qdrant<br/>StatefulSet)]
        end
        subgraph ns_vault[namespace: vault]
            vault[Vault + Agent Injector]
        end
        subgraph ns_log[namespace: logging]
            filebeat[Filebeat DaemonSet] --> logstash[Logstash] --> es[(Elasticsearch)] --> kibana[Kibana]
        end
        ingress --> web
        ingress --> api
        ingress --> kibana
        api --> qdrant
        ingest --> qdrant
        vault -.->|injects Qdrant key file| api
    end

    hub -.->|image pull| k8s
    api -.->|ollama.niyam.svc.cluster.local| ollama[Ollama + qwen2.5:3b<br/>on the host]
```

Jenkins and Ollama run on the host. The application, Qdrant, the logging stack and Vault run in Kubernetes. The model stays outside the cluster because it is 1.9 GB, a Linux container cannot use the host GPU, and the model server is an inference dependency rather than part of the delivery platform.

## The delivery pipeline

| Stage | What it does |
|---|---|
| Init | Resolves the git short SHA and checks the Docker Hub namespace is set |
| Unit tests | `docker build --target test` runs pytest, ruff lint and format checks. A failing test fails the build |
| Build images | Builds `niyam-api` and `niyam-web`, tagged with the git short SHA, never `latest` |
| Eval gate | Starts a throwaway Compose stack, indexes a 3-document corpus and runs 30 golden questions against the thresholds |
| Scan | Trivy on both images, blocking fixable critical CVEs |
| Push to Docker Hub | Pushes both images with a temporary Docker config |
| Deploy (Ansible) | Runs `ansible/playbooks/deploy.yml`, the only path to the cluster |
| Verify | Smoke test, short live evaluation, then `mark_good.yml` records the release |

If anything fails after the deploy, the `post` block runs `rollback.yml`, which redeploys the last verified tag, and a build-status email is sent.

**Zero-downtime releases:** `maxSurge: 1` and `maxUnavailable: 0`, readiness gating, and a `preStop` drain. Readiness checks the embedder and Qdrant but not Ollama, so a model-server outage cannot empty the load balancer.

**Quality gate contract:** `eval/run_eval.py` exits `0` when thresholds are met, `1` when a quality threshold fails, and `2` when the service or harness could not produce a verdict. Each run emits an `eval.result` event to Logstash for the Kibana release-quality panel.

## Repository layout

```text
Jenkinsfile             the CI/CD pipeline
Makefile                the operator interface (run `make help`)
docker-compose.yml      local development stack: api, web, qdrant
docker-compose.ci.yml   throwaway stack for the evaluation gate
services/api/           FastAPI app, RAG pipeline, ingest CLI and tests (Python 3.12)
services/web/           nginx and the static HTML/JS interface
ansible/                playbooks (site, deploy, mark_good, rollback), 8 roles, encrypted variables
infra/                  Logstash pipeline, Elasticsearch index template, exported Kibana dashboard
eval/                   golden questions, thresholds and the evaluation runner
scripts/                smoke, evaluation, load, zero-downtime and Jenkins agent helpers
data/                   the real corpus manifest and PDFs, and the 3-document CI fixtures
docs/report/            the final project report
```

| Ansible role | Responsibility |
|---|---|
| `common` | Host prerequisites. Installs them on Ubuntu, verifies them on macOS |
| `minikube` | Cluster with pinned CPU, memory, disk and Kubernetes version, plus `ingress` and `metrics-server` |
| `vault` | Vault and the Agent Injector, KV v2, Kubernetes auth, policies, and the application secret |
| `elk` | Elasticsearch, Logstash, Kibana, Filebeat, the index template and the dashboard import |
| `ollama` | Checks the model server, pulls the model and publishes it inside the cluster |
| `qdrant` | The vector store StatefulSet, Service and volume |
| `app` | Namespace, config, API and web Deployments, Services, Ingress, HPA and the release record |
| `ingest` | The per-release indexing Job |

## Running it

### Prerequisites

The platform is sized for one 16 GB laptop: either Windows 11 with Ubuntu 24.04 on WSL2, or macOS, with Docker Desktop in both cases.

- Docker, minikube, kubectl, Helm, `make`, `jq` and `curl`
- Ansible 11.7 with the `kubernetes` Python library. On Ubuntu, `make bootstrap` installs these into `/opt/niyam-ansible`
- The Ansible collections: `ansible-galaxy collection install -r ansible/requirements.yml`
- Ollama on the host with `qwen2.5:3b`. The `ollama` role pulls the model if it is missing
- The Ansible Vault password in `~/.niyam-vault-pass`, obtained from a team member and never committed
- These lines in the hosts file: `127.0.0.1 niyam.local kibana.niyam.local logstash.niyam.local`

For the pipeline, Jenkins needs a node labelled `niyam`, credentials `dockerhub` and `ansible-vault-pass`, and the global property `NIYAM_DOCKERHUB_NS` set to the Docker Hub namespace.

### Local development

```bash
make dev           # build and start api, web and qdrant with Compose (uses host Ollama)
make dev-ingest    # index the 3 test circulars
make eval          # run the golden questions against the local stack
make down          # stop the stack
```

The web interface is at `http://localhost:3000`, the API at `http://localhost:8000` and Qdrant at `http://localhost:6333`.

### Platform and releases

```bash
make platform                # cluster, Vault, ELK, model server and vector store
make bootstrap TAG=<sha>     # the whole platform including one release
make deploy TAG=<sha>        # release one image tag
make eval-live               # evaluate the cluster on the real corpus
make rollback                # return to the last verified release
make vault-reseed            # restore development-mode Vault after a restart
make test                    # lint and unit tests, as CI runs them
```

| URL | What it serves |
|---|---|
| `http://niyam.local` | The web interface. The footer shows the release SHA and prompt version |
| `http://niyam.local/api/v1/ask` | Answers with citations, or a refusal |
| `http://niyam.local/api/v1/search` | Matching passages without generation |
| `http://niyam.local/version` and `/readyz` | Release information and readiness |
| `http://kibana.niyam.local` | Logs and the 10-panel dashboard |

## Secrets

Values Ansible needs before the cluster exists are encrypted with `ansible-vault` in `ansible/group_vars/all/vault.yml`. Credentials the running application needs live in Vault and reach pods as files written by the Agent Injector, so no Kubernetes Secret holds them. Vault runs in development mode, which loses its data on restart, so `deploy.yml` reseeds it on every release and `make vault-reseed` restores it after a reboot.

## Limitations and future work

- Vault runs in development mode. Raft storage with auto-unseal would remove the reseed step.
- Images are built for the architecture of the machine that builds them. Multi-architecture builds with buildx would make one tag portable.
- Elasticsearch security is off on this single-node cluster. Credentials could come from the same Vault injector.
- A single node cannot demonstrate node failure, scheduling or index replication.
- Canary releases and alerting on the collected metrics would build on the evaluation data already being recorded.
- Answers come from a small CPU model and are not legal advice. Always check the cited circular.
