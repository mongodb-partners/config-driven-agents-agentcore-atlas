# One image for every agent. AGENT_ID at runtime decides which
# config/agents/*.agent.md this container becomes.
#
# AgentCore Runtime contract: linux/arm64, HTTP on 0.0.0.0:8080 with
# POST /invocations and GET /ping. BedrockAgentCoreApp provides both.
#
# Build context is the repo root, so `config/` can be baked in.
FROM --platform=linux/arm64 python:3.12-slim

WORKDIR /app

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    CONFIG_DIR=/app/config

# The lock pins every transitive dep with hashes (pip enforces them). Regenerate
# with the command in its header after editing requirements.txt.
COPY agent/requirements.lock .
RUN pip install --no-cache-dir -r requirements.lock

# ── Atlas Agent Engine Memory SDK ────────────────────────────────────────────
# `agent-engine-sdk-memory` backs the optional `engine` long-term memory backend.
# It is installed from PyPI at the version the Agent Engine docs pin; the docs
# advise against the Agent Engine package registry, which serves an older SDK.
# No build-time credentials are involved. The runtime authenticates to the
# memory service with the service-account id/secret (agentcore.tf).
# Bump deliberately: the SDK is in public preview and may change incompatibly.
RUN pip install --no-cache-dir "agent-engine-sdk-memory==0.11.8"

COPY agent/*.py ./
COPY config ./config

RUN useradd -m -u 10001 agent && chown -R agent:agent /app
USER agent

EXPOSE 8080

# opentelemetry-instrument is what turns on AgentCore's built-in tracing.
CMD ["opentelemetry-instrument", "python", "main.py"]
