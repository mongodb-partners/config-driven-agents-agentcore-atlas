# Prerequisites

Everything here must be done **before** the session starts. Working through it
live costs 30+ minutes and blocks the hands-on portion. Budget 20 minutes the day
before, and run the verification block at the end to confirm.

---

## 1. Accounts

| | What you need | Why |
|---|---|---|
| **AWS** | An account where you can create IAM roles | Every agent runs as an AgentCore Runtime with its own role |
| **MongoDB Atlas** | An organisation where you can create a project | Terraform creates a dedicated project and an M10 cluster |

Neither can be a locked-down corporate account with a restrictive SCP. If you are
not sure, run the verification block below — it will tell you.

---

## 2. AWS setup

### 2.1 Region

Use a region with **Bedrock AgentCore** available. `us-east-1` is the default and
the safest choice. If you pick another, confirm AgentCore and both models below
are available there first.

### 2.2 Enable Bedrock model access

Bedrock console → **Model access** → enable:

- **Anthropic Claude Haiku 4.5** — every agent's model. Always required.
- **Amazon Titan Text Embeddings V2** — only if you pick `embedding_mode = "titan"`
  in [2.3](#23-choose-an-embedding-mode). Enable it anyway; it costs nothing and
  leaves you a fallback.

Approval is usually instant but is **not** guaranteed to be. Do this first.

### 2.3 Choose an embedding mode

`./deploy.sh` asks this on the first run and records the answer as
`embedding_mode` in `terraform.tfvars`. Deciding now saves a restart, because the
required secret is checked before anything is created.

| Mode | You need | Good when |
|---|---|---|
| `atlas-voyage` *(default)* | a Voyage or Atlas model API key | you want the Voyage quality and already have a key |
| `auto` | nothing | you want the least moving parts, and Preview features are fine |
| `titan` | Bedrock model access (2.2) | you have no Atlas or Voyage key at all |

#### If you pick `atlas-voyage`

Set `voyage_api_key` in `terraform.tfvars`. Two things to get right:

**1. There are two kinds of Voyage key, and they are not interchangeable.**
The stack detects which you have from its prefix and calls the matching
endpoint, so you do not need to configure this — but you do need to know that
mixing them up produces a `403`, not a helpful message:

| Key prefix | Issued by | Endpoint used |
|---|---|---|
| `al-…` | MongoDB Atlas → model API keys | `https://ai.mongodb.com/v1/embeddings` |
| `pa-…` | Voyage AI directly | `https://api.voyageai.com/v1/embeddings` |

**2. Check the rate limit.** Each agent turn makes 4–6 embedding calls, so a
low-tier key (a few requests per minute) returns `429` part-way through a
conversation and the answer stalls. A key rated in the hundreds of requests per
minute is comfortable. Titan has no such limit at workshop volume, and `auto`
makes no API call from your side at all.

#### If you pick `auto`

Nothing to obtain — MongoDB Atlas generates the embeddings inside the cluster and
bills them to your Atlas account. Four things to know before you choose it:

- **It is a Preview feature.** Fine for a workshop, not for production.
- **Dedicated cluster only.** `atlas_cluster_tier` must be `M10` or larger (it is
  by default) with storage auto-scaling on — `atlas.tf` enables it, because a full
  disk pauses embedding generation and marks the index `Stale`.
- **Model choice is narrower**: `voyage-4` (default), `voyage-4-large`,
  `voyage-4-lite`, or `voyage-code-3`. Terraform rejects anything else up front.
- **Embedding runs on MongoDB's inference infrastructure in a US region**,
  wherever your cluster lives, and your text is sent there. Data transfer costs
  apply.

Seeding takes a few minutes longer in this mode: Atlas embeds the corpus
asynchronously after the index is built, and `seed.py` waits for a real query to
come back before it lets the UI start.

### 2.4 Credentials and permissions

Configure a profile that works from your terminal:

```bash
aws configure           # or aws sso login --profile <yours>
aws sts get-caller-identity
```

The identity needs the permissions in [`iam-permissions.json`](iam-permissions.json).
Attach it as an inline or managed policy. `AdministratorAccess` also works if
that is what your account gives you.

### 2.5 If your account is in a governed AWS Organization

Some organizations enforce a Bedrock **guardrail policy** across member accounts. When they
do, AWS applies a guardrail owned by another account to every `Converse` call, and the
caller fails with:

```
is not authorized to perform: bedrock:ApplyGuardrail on resource:
arn:aws:bedrock:<region>:<OTHER-ACCOUNT>:guardrail/<id>
```

The Terraform grants `bedrock:ApplyGuardrail` for this reason, so it should just work.
Accounts with no org guardrail are unaffected by the extra permission.

What it does **not** work around is a guardrail that *blocks* your content — that surfaces as
a refusal in the agent's answer, not an IAM error. If that happens, the guardrail belongs to
your org's security team, not to this stack.

### 2.6 Optional: Atlas Agent Engine memory (only for the `engine` backend)

Skip this unless you set `memory.backend: engine` on an agent. By default every
agent uses the built-in Atlas long-term memory and needs nothing here.

The `engine` backend uses the **Atlas Agent Engine** memory service
([docs](https://www.mongodb.com/docs/agentengine/add-features/memory-only/)).
If you ran this workshop before the rebrand: **Magenta-era OAuth clients do not
carry over** — create a fresh service account as below.

Prerequisites on the Atlas side:

- An **M10+** cluster. The memory service creates its own Atlas Search and
  Vector Search indexes, which free and shared tiers cannot hold.
- A database user with **`readWriteAnyDatabase`** for the memory service, in
  the `MONGODB_URI` secret below. Memory creates its own databases, so the
  agents' `readWrite`-on-one-database user cannot be reused.
- The Atlas Agent Engine's Atlas-access addresses on the project's IP access
  list. MongoDB publishes them in the
  [memory-only setup guide](https://www.mongodb.com/docs/agentengine/add-features/memory-only/);
  copy them from there, since they can change. Without them memory never gets
  past `blocked_on: orchestration_engine`, even when `0.0.0.0/0` is listed.

Provision with the `agentengine` CLI (0.1.120 or later). The repo ships the
memory configuration as `agent/project-config.yaml`, so there is no scaffolding
step. Commands as of CLI 0.1.129:

```bash
# 1. Sign in, then point a named context at the Atlas org and project that hold
#    the cluster. The project is the Atlas project; memory-only needs no workspace.
agentengine auth login
agentengine context create riv-memory --org-id <atlas-org-id> --project-id <atlas-project-id>

# 2. Project secrets, read from stdin so they never appear in argv or history
printf '%s' "$MEMORY_MONGODB_URI" | agentengine secret set MONGODB_URI    --context riv-memory --project-scope --stdin
printf '%s' "$VOYAGE_API_KEY"     | agentengine secret set VOYAGE_API_KEY --context riv-memory --project-scope --stdin
# LLM_API_KEY: a Bedrock API key for background extraction (Claude Haiku 4.5).
# Run with the deploy's AWS credentials; it mints the key and uploads it.
./scripts/bedrock-extraction-key.sh --context riv-memory

# 3. Upload the memory config and provision the memory server
agentengine memory configure ./agent/project-config.yaml --context riv-memory --yes
agentengine memory apply --wait --context riv-memory
agentengine memory status --context riv-memory      # wait for "state: ready"

# 4. Service account for the runtimes. The client secret is shown only once.
agentengine service-account create riv-memory-client --context riv-memory \
  --role PROJECT_OWNER --enable-atlas-pairing
```

On a new project the first `memory apply` can time out while the runtime keeps
provisioning in the background; re-run `memory status` every minute instead of
`apply`. `--enable-atlas-pairing` is required for a PROJECT_OWNER service
account; without it the create fails with "Atlas service account pairing is
disabled for this project".

The `agentengine auth login` callback listens on `127.0.0.1` of the machine
running the CLI. From a remote dev box, pin the port and forward it from the
machine your browser runs on, then open the printed URL there:

```bash
agentengine auth login --no-browser --callback-port 8765   # on the dev box
ssh -N -L 8765:127.0.0.1:8765 <user>@<dev-box>             # on your laptop
```

Then put the service-account credentials and project id in `terraform.tfvars`:

```hcl
agent_engine_client_id      = "<your-client-id>"
agent_engine_client_secret  = "<your-client-secret>"
agentic_memory_project_id   = "<your-project-id>"
# agentic_memory_base_url = "…"   # only for a self-hosted / non-prod backend
```

The client id and secret are used at **run time** only: the agent exchanges them
at `https://agentengine.mongodb.com/api/v1/oauth/token` for an access token and
hands it to the Memory SDK, which is installed from PyPI. Treat both as secrets
and keep them out of version control.

The Bedrock key expires after 30 days (`KEY_DAYS` overrides it), and extraction
stops when it does. Rotate it by running the script again, then
`agentengine secret sync --context riv-memory --project-scope`.

An `engine` agent raises on its first turn if these are unset, so configure them
before deploying one.

### 2.7 Service quotas

Defaults are fine for a fresh account. Check only if yours is heavily used:

- 1 × `t4g.small` EC2 instance
- 5 × AgentCore runtimes (orchestrator + 3 specialists + MCP server)
- 2 × ECR repositories

---

## 3. MongoDB Atlas setup

You have two options. Read 3.0 first — it decides whether you need 3.1–3.3 at all.

### 3.0 New cluster, or one you already have?

| | Terraform creates it *(default)* | You bring one (`mongodb_uri`) |
|---|---|---|
| Setup | API key + org ID (3.1, 3.2) | a connection string |
| Deploy time | 15–20 min | 8–12 min |
| Cost | ~USD 0.11/hour while it runs | whatever your cluster already costs |
| `destroy` | removes the project and all data | leaves your cluster untouched |
| Good for | first run, clean slate per attendee | re-running the workshop, or an existing dev cluster |

**Bringing your own** — set one line in `terraform.tfvars` and skip 3.1–3.3:

```hcl
mongodb_uri = "mongodb+srv://user:password@cluster.abcde.mongodb.net/"
```

Terraform then creates no Atlas resources at all, so four things become yours to
get right — `./deploy.sh` prints this list back at you before deploying:

- **Network access.** The Atlas project must allow the AgentCore runtimes and the
  EC2 instance in. Those have no fixed egress IPs, so `0.0.0.0/0` is what the
  managed path uses. Atlas → Network Access → Add IP Address.
- **A database user** with `readWrite` on your `mongodb_db` only, in
  `mongodb_uri`. Every agent reaches Atlas through the MCP server as this user.
- **A seed user** with `atlasAdmin` on `admin`, in `mongodb_seed_uri`. The seed
  creates Atlas Search indexes, which `readWrite` alone cannot do; only the EC2
  box reads this one. Omit it and the seed reuses `mongodb_uri` — which then
  needs `atlasAdmin`, handing cluster-admin to every agent.
- **Tier.** The stack builds 7 vector indexes, so M0 (limit 3) will not work.
  `embedding_mode = "auto"` additionally needs M10+ with storage auto-scaling on.
- **The data.** The seed upserts into the `mongodb_db` database (`riv_workshop`
  by default) and touches nothing else. `destroy` leaves all of it in place —
  drop that database by hand if you want it gone.

> Switching `mongodb_uri` on/off between runs of an already-deployed stack means
> Terraform destroys the managed cluster, or builds a new one. Decide before the
> first `apply`, not after.

### 3.1 API key

*Skip 3.1–3.3 if you set `mongodb_uri`.*

Atlas → **Organization** → **Access Manager** → **API Keys** → **Create API Key**

- Role: **Organization Project Creator**
- Save the **public** and **private** key — the private key is shown once

### 3.2 Organisation ID

Atlas → **Organization Settings** — copy the ID (24 hex characters).

### 3.3 Billing

The stack creates an **M10** cluster, roughly **USD 0.11/hour**. Your org needs a
payment method on file. The free M0 tier will not work: it allows three Atlas
Search indexes and this stack needs seven. (With `mongodb_uri` set, none of this
applies — you are already paying for whatever you brought.)

**Run `./deploy.sh destroy` when you are finished.**

---

## 4. Local tools

| Tool | Minimum | Check |
|---|---|---|
| Terraform | 1.9 | `terraform version` |
| Docker | with `buildx` | `docker buildx version` |
| AWS CLI | v2 | `aws --version` |
| git | any | `git --version` |
| Python | 3.11 | `python3 --version` |

Python is not needed to deploy — the agent code runs in containers and the UI
runs on the EC2 box. It is only needed if you want to run the UI on your own
machine against the deployed stack (`./run-local.sh`), or run the `agent/test_*.py`
self-checks.

### Docker must be running and able to build ARM64

AgentCore Runtime requires `linux/arm64` images. On Apple Silicon this is native.
On an x86 machine it runs under emulation — enable it once:

```bash
docker run --privileged --rm tonistiigi/binfmt --install arm64
```

Confirm:

```bash
docker buildx build --platform linux/arm64 -o type=cacheonly - <<'EOF'
FROM alpine
RUN uname -m
EOF
```

It must print `aarch64`. On x86 the two image builds take 5–10 minutes; on Apple
Silicon, about 2.

### macOS: the Docker keychain error

If a build fails with:

```
error storing credentials ... The specified item already exists in the keychain. (-25299)
```

`scripts/build-and-push.sh` already retries with an isolated credential store, so
this should self-heal. If it still fails — a locked keychain, or a managed Mac
that blocks writes — clear the stale entry by hand and re-run `./deploy.sh`:

```bash
docker logout <account>.dkr.ecr.<region>.amazonaws.com
security delete-generic-password -l 'Docker Credentials' 2>/dev/null || true
```

Or open **Keychain Access**, search `docker`, and delete the ECR entries.

### Optional: SSM Session Manager plugin

Lets you reach the EC2 box to read seed and UI logs without a key pair.
[Install instructions](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)

---

## 5. Verify

Run this. Every line must pass.

```bash
set -e
terraform version | head -1
docker buildx version
docker info > /dev/null && echo "docker: running"
aws --version
python3 --version
aws sts get-caller-identity --query Arn --output text

REGION=us-east-1
aws bedrock list-foundation-models --region $REGION \
  --query "modelSummaries[?contains(modelId,'claude-haiku-4-5')].modelId" --output text
aws bedrock list-foundation-models --region $REGION \
  --query "modelSummaries[?contains(modelId,'titan-embed-text-v2')].modelId" --output text
aws bedrock-agentcore-control list-agent-runtimes --region $REGION \
  --max-results 1 > /dev/null && echo "agentcore: reachable"
```

The two `list-foundation-models` calls must each print a model id. Empty output
means model access is not enabled — go back to step 2.2.

---

## 6. What deployment will cost

Assume a 4-hour workshop, then destroyed:

| | Approx. |
|---|---|
| Atlas M10 | USD 0.44 |
| EC2 `t4g.small` | USD 0.07 |
| AgentCore runtimes | consumption-based, cents at workshop volume |
| Bedrock (Haiku + Titan) | under USD 1 for a few dozen conversations |
| ECR, S3, Secrets Manager, CloudWatch | pennies |
| **Total** | **well under USD 5** |

Every agent ships with an extended-thinking budget, because that is what produces
the reasoning stream the UI shows. Thinking tokens are billed as output — the
most expensive kind — so a workshop's Bedrock line is larger than the token count
of the visible answers suggests. `thinking: false` in an agent's frontmatter turns
it off. The UI's own cost meter uses Anthropic's published list prices rather than
Bedrock's, so use it to compare turns, not to predict the invoice.

Leaving it running costs roughly **USD 3/day**, almost all of it the Atlas
cluster. `./deploy.sh destroy` removes everything, including the Atlas project —
unless you set `mongodb_uri`, in which case your cluster and its data survive and
the AWS side of the bill is pennies.
