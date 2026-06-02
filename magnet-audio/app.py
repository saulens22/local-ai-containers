import logging
import os
import re
from pathlib import Path
from threading import RLock
from uuid import uuid4

import torch
import torchaudio
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field

LOG = logging.getLogger("magnet-audio")
logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO").upper())

DEFAULT_MODEL = os.getenv("AUDIO_MODEL", "facebook/magnet-small-10secs")
OUTPUT_DIR = Path(os.getenv("AUDIO_OUTPUT_DIR", "/data/outputs"))
OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

app = FastAPI(title="MAGNeT Audio API", version="1.0.0")

_MODEL = None
_MODEL_NAME = None
_MODEL_LOCK = RLock()


class GenerateRequest(BaseModel):
    prompt: str = Field(..., min_length=1, max_length=500)
    duration: float = Field(6.0, gt=0.0, le=30.0)
    model: str | None = None
    output_name: str | None = None


def _max_duration_for_model(model_name: str) -> float:
    if "30secs" in model_name:
        return 30.0
    return 10.0


def _sanitize_filename(name: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-._")
    return cleaned or f"audio-{uuid4().hex[:8]}"


def _load_model(model_name: str):
    global _MODEL, _MODEL_NAME

    if _MODEL is not None and _MODEL_NAME == model_name:
        return _MODEL

    with _MODEL_LOCK:
        if _MODEL is not None and _MODEL_NAME == model_name:
            return _MODEL

        if _MODEL is not None and torch.cuda.is_available():
            try:
                del _MODEL
                torch.cuda.empty_cache()
            except Exception:
                pass

        LOG.info("Loading MAGNeT model: %s", model_name)
        from audiocraft.models import MAGNeT

        _MODEL = MAGNeT.get_pretrained(model_name)
        _MODEL_NAME = model_name
        return _MODEL


@app.get("/health")
def health():
    return {
        "ok": True,
        "model_loaded": _MODEL is not None,
        "model_name": _MODEL_NAME or DEFAULT_MODEL,
        "cuda_available": torch.cuda.is_available(),
        "output_dir": str(OUTPUT_DIR),
        "output_count": len(list(OUTPUT_DIR.glob("*.wav"))),
    }


@app.post("/generate")
def generate_audio(body: GenerateRequest):
    model_name = body.model or DEFAULT_MODEL
    max_duration = _max_duration_for_model(model_name)
    if body.duration > max_duration:
        raise HTTPException(
            status_code=400,
            detail=f"Model {model_name} supports up to {max_duration:.0f} seconds",
        )

    with _MODEL_LOCK:
        LOG.info("Generating audio with model=%s duration=%s", model_name, body.duration)
        model = _load_model(model_name)
        model.duration = body.duration

        with torch.inference_mode():
            wav = model.generate([body.prompt])[0].detach().cpu()

        stem = _sanitize_filename(body.output_name or f"{model_name.split('/')[-1]}-{uuid4().hex[:8]}")
        output_path = OUTPUT_DIR / f"{stem}.wav"
        torchaudio.save(str(output_path), wav, model.sample_rate)
        LOG.info("Saved generated audio to %s", output_path)

    return {
        "ok": True,
        "model": model_name,
        "duration": body.duration,
        "sample_rate": model.sample_rate,
        "output_path": str(output_path),
        "filename": output_path.name,
    }
