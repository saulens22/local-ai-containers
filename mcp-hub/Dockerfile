FROM python:3.12-slim

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    MCP_ROOT=/data

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        curl \
        ffmpeg \
        git \
        jq \
        nodejs \
        npm \
    && rm -rf /var/lib/apt/lists/*

RUN python -m pip install --no-cache-dir --upgrade pip setuptools wheel \
    && python -m pip install --no-cache-dir uv mcp-proxy

COPY mcp-hub /usr/local/bin/mcp-hub
COPY entrypoint.sh /usr/local/bin/mcp-hub-entrypoint

RUN chmod +x /usr/local/bin/mcp-hub /usr/local/bin/mcp-hub-entrypoint

WORKDIR /data

ENTRYPOINT ["/usr/local/bin/mcp-hub-entrypoint"]
