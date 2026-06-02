# MCP server options

Possible reusable MCP servers for this local stack, with a focus on general-purpose document conversion and transcription.

## Recommendation

Use **separate containers per MCP server**, not one giant all-in-one tools container.

That is the better fit here because:

- document conversion, YouTube transcript, and Whisper transcription have very different dependency stacks
- transcription benefits from its own model cache, optional GPU access, and isolated restarts
- updates are cleaner when one server changes upstream without forcing a rebuild of everything else
- some MCP servers are HTTP-friendly, while others are still primarily stdio-oriented

If you want reuse, the best compromise is:

1. maintain **one shared base Docker image** with common tooling like `python`, `ffmpeg`, and `yt-dlp`
2. build **separate final MCP images** on top of that base

## Good candidates

| Use case | Candidate | Notes |
| --- | --- | --- |
| Document conversion / Markdown extraction | `microsoft/markitdown` / `markitdown-mcp` | Best default choice, official, Docker-friendly, can run over HTTP |
| YouTube transcript | `jkawamoto/mcp-youtube-transcript` | Focused transcript server with language and video-info support |
| File/audio/video transcription | Whisper-based MCP server | Best kept in its own container because it is the heavy service |

## 1. MarkItDown

**Best option:** `microsoft/markitdown` with `markitdown-mcp`

Why it is good:

- official project
- actively maintained
- useful for PDFs, Office docs, HTML, and general conversion to Markdown
- easy to expose as an HTTP MCP server in Docker

Operational notes:

- wants `ffmpeg` and `exiftool` in the image
- good fit for a small dedicated utility container
- does not replace a proper local Whisper transcription service

Best role in this stack:

- general document ingestion
- converting local files or URLs into Markdown before sending into agents or RAG flows

## 2. YouTube transcript MCP

**Good option:** `jkawamoto/mcp-youtube-transcript`

Why it is useful:

- purpose-built for YouTube transcript fetching
- supports transcript retrieval, timestamps, language selection, and video metadata
- lighter than a full transcription pipeline because it uses existing caption tracks

Operational notes:

- likely best treated as a small dedicated container or wrapped stdio MCP process
- if you want persistent network access from other services, expose it through an MCP bridge/supergateway
- separate it from Whisper because the workload and dependencies are totally different

Best role in this stack:

- quick transcript extraction from YouTube videos
- language-aware caption retrieval without running local speech-to-text

## 3. File/audio/video transcription

**Best architecture:** dedicated Whisper transcription container

There are two broad styles:

1. a Python MCP server using `faster-whisper`
2. an MCP wrapper around a separate Whisper API backend such as `whisper.cpp`

Why this should be isolated:

- model downloads are large
- warm startup is slower
- GPU access may be needed
- cache and performance tuning are specific to this service

Best role in this stack:

- local audio transcription
- video file transcription
- podcast and general media ingestion

## Practical architecture for this project

Recommended layout:

1. `markitdown-mcp` as its own small HTTP container
2. `youtube-transcript` as its own container or stdio MCP wrapped by an HTTP bridge
3. `whisper-transcribe` as its own container with:
   - persistent cache volume
   - optional GPU access
   - its own restart/update cycle

## Why not one all-in-one MCP container

Avoid a single giant MCP image for this stack because it causes:

- larger image size
- more brittle dependency resolution
- harder debugging when one server breaks
- worse GPU/resource isolation
- unnecessary rebuilds for unrelated changes

The only good part of an all-in-one image is convenience, but you can get most of that convenience from a **shared base image** without combining the runtime services.

## Suggested direction

If these get added to the stack later, the safest order is:

1. add `markitdown-mcp`
2. add a YouTube transcript MCP
3. add a dedicated Whisper transcription service

That gives the most reuse with the least operational risk.
