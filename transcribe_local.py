"""Checkpointed, local Thai meeting transcription. No audio uploads."""
import argparse
import hashlib
import json
import subprocess
import time
from pathlib import Path

import numpy as np
import mlx_whisper


def timestamp(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600:02}:{seconds // 60 % 60:02}:{seconds % 60:02}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("audio", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--model", type=Path, default=Path(__file__).parent / "models/whisper-turbo-q4")
    parser.add_argument("--chunk-seconds", type=int, default=180)
    parser.add_argument("--language", default="auto")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    probe = args.audio / "meeting.m4a" if args.audio.is_dir() else args.audio
    digest = hashlib.sha256()
    with probe.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    identity = {"sha256": digest.hexdigest(), "model": str(args.model.resolve()), "language": args.language}
    manifest = args.output / "source.json"
    if manifest.exists() and json.loads(manifest.read_text()) != identity:
        raise ValueError("This transcript cache belongs to a different recording or language.")
    if not manifest.exists() and list(args.output.glob("chunk-*.json")):
        raise ValueError("Unverified checkpoints found. Choose a new output folder.")
    manifest_tmp = manifest.with_suffix(".tmp")
    manifest_tmp.write_text(json.dumps(identity))
    manifest_tmp.replace(manifest)
    duration = float(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(probe)
    ]))
    all_segments = []
    begun = time.monotonic()
    total = int(np.ceil(duration / args.chunk_seconds))
    for index in range(total):
        offset = index * args.chunk_seconds
        # Small overlap retains words at chunk boundaries; midpoint filtering avoids duplicates.
        read_start = max(0, offset - 2)
        read_end = min(duration, offset + args.chunk_seconds + 2)
        checkpoint = args.output / f"chunk-{index:03}.json"
        if checkpoint.exists():
            result = json.loads(checkpoint.read_text())
        else:
            command = ["ffmpeg", "-v", "error", "-ss", str(read_start), "-i", str(probe)]
            raw = subprocess.check_output(command + ["-t", str(read_end - read_start), "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"])
            audio = np.frombuffer(raw, dtype=np.float32).copy()
            print(f"BEGIN {index + 1}/{total} {timestamp(offset)}", flush=True)
            result = mlx_whisper.transcribe(
                audio, path_or_hf_repo=str(args.model.resolve()), language=None if args.language == "auto" else args.language, task="transcribe",
                temperature=(0.0, 0.2), condition_on_previous_text=False, verbose=None,
                no_speech_threshold=0.6, logprob_threshold=-1.0,
            )
            temporary = checkpoint.with_suffix(".tmp")
            temporary.write_text(json.dumps(result, ensure_ascii=False, indent=2))
            temporary.replace(checkpoint)
        kept = []
        for segment in result["segments"]:
            start = read_start + segment["start"]
            end = read_start + segment["end"]
            midpoint = (start + end) / 2
            if midpoint < offset or (midpoint >= offset + args.chunk_seconds and index < total - 1):
                continue
            item = {**segment, "start": start, "end": end, "chunk": index}
            kept.append(item)
            all_segments.append(item)
        final_path = args.output / "transcript.json"
        temporary = final_path.with_suffix(".tmp")
        temporary.write_text(json.dumps({
            "source": str(args.audio.resolve()), "model": str(args.model.resolve()), "language": args.language,
            "source_identity": identity, "duration": duration, "completed_chunks": index + 1, "total_chunks": total, "segments": all_segments,
        }, ensure_ascii=False, indent=2))
        temporary.replace(final_path)
        (args.output / "transcript.txt").write_text("\n".join(
            f"[{timestamp(s['start'])}–{timestamp(s['end'])}] {s['text'].strip()}" for s in all_segments
        ) + "\n")
        print(f"DONE {index + 1}/{total}; elapsed={time.monotonic()-begun:.0f}s; " + " ".join(s["text"].strip() for s in kept)[:320], flush=True)
    print("COMPLETE", flush=True)


if __name__ == "__main__":
    main()
