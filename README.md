# Local AI stack

Wrapper stack around `pewdiepie-archdaemon/odysseus` with persisted local services and a single control script: `./stack.sh`.

This repository is designed to be shared without committing local state. Runtime data, the upstream `odysseus` checkout, and your real `.env` stay untracked; use `.env.example` as the starting point for new clones.

## Quick start

```bash
cp .env.example .env
./stack.sh init
```

What happens on first run:

1. `stack.sh` clones the upstream Odysseus project into `./odysseus` if it is missing.
2. The wrapper stack creates the local data directories under `./data`.
3. Core services start, models/checkpoints download, and Odysseus is seeded with working local defaults.

### What gets committed

- wrapper project files in this repository
- Docker Compose definitions and GPU overlays
- helper scripts and docs
- example configuration in `.env.example`

### What stays local

- `.env`
- `./data`
- `./odysseus`

## Main commands

```bash
./stack.sh up
./stack.sh down
./stack.sh init
./stack.sh update
./stack.sh models
./stack.sh status
./stack.sh mcp list
./stack.sh logs odysseus
```

If you change ports, models, bind addresses, or secrets, edit `.env` after copying it from `.env.example`.

### Command behavior

- `up` starts the stack, waits for live HTTP readiness, then prints a status summary
- `init` bootstraps missing assets locally, seeds Odysseus config, and waits until ready
- `models` downloads or resumes the configured Ollama and ComfyUI models without the rest of init
- `update` refreshes the upstream Odysseus checkout, pulls newer images, rebuilds, and restarts
- `status` shows container state, service URLs, storage usage, Ollama models, and ComfyUI checkpoints
- `mcp` manages the persistent MCP hub container and installed MCP servers

## Service URLs

| Service | URL |
| --- | --- |
| Open WebUI | `http://127.0.0.1:30000` |
| ComfyUI | `http://127.0.0.1:30001` |
| SearXNG | `http://127.0.0.1:30002/` |
| Qdrant | `http://127.0.0.1:30003` |
| Ollama | `http://127.0.0.1:30004` |
| Odysseus | `http://127.0.0.1:30005` |
| ntfy | `http://127.0.0.1:30006/` |
| MAGNeT Audio | `http://127.0.0.1:30007` |
| MCP hub | `http://127.0.0.1:30008/status` |
| ChromaDB | `http://127.0.0.1:30009` |

## Ollama

- OpenAI-compatible base URL: `http://127.0.0.1:30004/v1`
- Raw Ollama API base URL: `http://127.0.0.1:30004`
- Internal Docker URL: `http://ollama:11434/v1`
- API key: none, leave blank

### Configured local models

- Chat: `gemma4:e4b`
- Reasoning: `deepseek-r1:8b`
- Code: `qwen2.5-coder:7b`
- Vision: `gemma4:e4b`
- Embedding: `nomic-embed-text`

### Embedding model

For Qdrant, RAG, semantic search, and extensions that ask for an embedding model, use:

```text
nomic-embed-text
```

### Qwen3 8B context size

- Recommended default: `8192`
- `16384` works, but on an 8 GB GPU it can shift more work to CPU and slow down generation

## Qdrant

- URL: `http://127.0.0.1:30003`
- Collections endpoint: `http://127.0.0.1:30003/collections`
- Internal Docker URL: `http://qdrant:6333`
- API key: none, leave blank

Persisted data lives in:

```text
./data/qdrant
```

## ComfyUI

The persisted active checkpoint directory is:

```text
./data/comfyui/run/ComfyUI/models/checkpoints
```

Default checkpoint:

```text
sd_xl_base_1.0.safetensors
```

The helper cache for Hugging Face downloads is:

```text
./data/comfyui/hf-cache
```

## Audio generation

The stack includes a MAGNeT audio generation container for text-to-music generation.

- URL: `http://127.0.0.1:30007`
- Health: `http://127.0.0.1:30007/health`
- Default model: `facebook/magnet-small-10secs`
- GPU: required

Example request:

```bash
curl -X POST http://127.0.0.1:30007/generate \
  -H 'Content-Type: application/json' \
  -d '{"prompt":"warm synthwave loop with driving bass","duration":4}'
```

The generated `.wav` files are stored in:

```text
./data/magnet-audio/outputs
```

The model/cache data is stored in:

```text
./data/magnet-audio/cache
```

## MCP hub

The stack now includes a persistent MCP hub container for installing MCP servers later on demand.

- Status URL: `http://127.0.0.1:30008/status`
- Installed server endpoints:
  - SSE: `http://127.0.0.1:30008/servers/<name>/sse`
  - MCP: `http://127.0.0.1:30008/servers/<name>/mcp`
- Persistent data root:

```text
./data/mcp
```

### Main MCP commands

```bash
./stack.sh mcp list
./stack.sh mcp show <name>
./stack.sh mcp endpoints
./stack.sh mcp install-python <name> <package> <entrypoint> -- [server args...]
./stack.sh mcp install-node <name> <package> <entrypoint> -- [server args...]
./stack.sh mcp register <name> <command> -- [server args...]
./stack.sh mcp enable <name>
./stack.sh mcp disable <name>
./stack.sh mcp remove <name>
./stack.sh mcp set-env <name> KEY=VALUE [...]
./stack.sh mcp unset-env <name> KEY [...]
```

### Examples

Install a Python MCP server:

```bash
./stack.sh mcp install-python time mcp-server-time mcp-server-time
```

Install a Node MCP server:

```bash
./stack.sh mcp install-node filesystem @modelcontextprotocol/server-filesystem mcp-server-filesystem -- /data/shared
```

Register an already-present custom command:

```bash
./stack.sh mcp register custom /usr/local/bin/my-mcp-server -- --flag value
```

Notes:

- each MCP server is isolated in its own persistent Python venv or local npm install under `./data/mcp`
- the shared hub endpoint is one host/port, but each installed server keeps its own named path under `/servers/<name>/...`
- when no servers are installed, the hub stays in an idle status mode until something is added

## Odysseus wiring

The wrapper passes service env vars into the container, and `stack.sh` also seeds Odysseus' persisted config so the UI is usable on first boot.

### Seeded Odysseus defaults

- Ollama endpoint name: `Local Ollama`
- Ollama endpoint URL: `http://ollama:11434/v1`
- Default chat model: `gemma4:e4b`
- Search provider: `searxng`
- Search URL: `http://searxng:8080`
- Research search provider: `searxng`

Persisted Odysseus config is stored under:

```text
./data/odysseus/app
```

## Persistence

Heavy assets are stored locally and reused across restarts:

- Ollama models: `./data/ollama`
- Qdrant storage: `./data/qdrant`
- MCP hub data: `./data/mcp`
- Open WebUI data: `./data/open-webui`
- ComfyUI runtime/models: `./data/comfyui/run`
- ComfyUI HF cache: `./data/comfyui/hf-cache`
- Odysseus app data: `./data/odysseus/app`
- Odysseus HF cache: `./data/odysseus/huggingface`

## Useful examples

Download or resume models only:

```bash
./stack.sh models
```

Show live URLs, models, and storage:

```bash
./stack.sh status
```

Refresh everything to latest upstream/images:

```bash
./stack.sh update
```
