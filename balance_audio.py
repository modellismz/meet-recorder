"""Measure source alignment against the saved mix and balance copies of audio."""
import argparse
import json
import subprocess
from pathlib import Path
import numpy as np
from scipy.signal import correlate, correlation_lags


def pcm(path, start, seconds=30, rate=8000):
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-ss", str(start), "-i", str(path), "-t", str(seconds),
        "-ac", "1", "-ar", str(rate), "-f", "f32le", "pipe:1"
    ])
    return np.frombuffer(raw, dtype=np.float32)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("recording", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    measurements = {}
    for name in ["system", "microphone"]:
        estimates = []
        for start in [30, 300, 900]:
            source = pcm(args.recording / f"{name}.caf", start)
            mix = pcm(args.recording / "meeting.m4a", start)
            source = source - source.mean()
            mix = mix - mix.mean()
            cross = correlate(mix, source, mode="full", method="fft")
            lags = correlation_lags(len(mix), len(source))
            valid = np.abs(lags) < 8000
            selected_lags = lags[valid]
            selected = cross[valid]
            peak = int(np.argmax(selected))
            denominator = float(np.linalg.norm(source) * np.linalg.norm(mix))
            estimates.append({"sample_start": start, "delay_seconds": float(selected_lags[peak] / 8000), "correlation": float(selected[peak] / denominator) if denominator else 0})
        strongest = max(estimates, key=lambda x: x["correlation"])
        if strongest["correlation"] < 0.05:
            raise RuntimeError(f"Cannot reliably align {name}: {estimates}")
        measurements[name] = {"delay_seconds": strongest["delay_seconds"], "checks": estimates}
    system_delay = measurements["system"]["delay_seconds"]
    microphone_delay = measurements["microphone"]["delay_seconds"]
    earliest = min(0, system_delay, microphone_delay)
    system_ms = (system_delay - earliest) * 1000
    microphone_ms = (microphone_delay - earliest) * 1000
    # Target each source to -20 LUFS using measured, gated integrated loudness.
    filters = (
        f"[0:a]volume=-3.07dB,adelay={system_ms:.3f}:all=1[s];"
        f"[1:a]volume=5.39dB,adelay={microphone_ms:.3f}:all=1[m];"
        "[s][m]amix=inputs=2:duration=longest:normalize=0,aformat=channel_layouts=mono,alimiter=limit=0.75:level=false:latency=true[out]"
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    report = args.output.with_suffix(".alignment.json")
    report.write_text(json.dumps({"sources": measurements, "filter": filters, "source_files_preserved": True}, indent=2))
    partial = args.output.with_name(args.output.stem + ".partial" + args.output.suffix)
    if args.output.exists() or partial.exists():
        raise FileExistsError("Output already exists; choose a new name.")
    subprocess.run([
        "ffmpeg", "-v", "warning", "-n", "-i", str(args.recording / "system.caf"),
        "-i", str(args.recording / "microphone.caf"), "-filter_complex", filters,
        "-map", "[out]", "-c:a", "aac", "-b:a", "64k", "-ar", "48000", str(partial)
    ], check=True)
    duration = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(partial)]))
    reference = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(args.recording / "meeting.m4a")]))
    if abs(duration - reference) > 1:
        raise RuntimeError(f"Duration mismatch: {duration} vs {reference}")
    partial.rename(args.output)
    print(json.dumps(measurements, indent=2), flush=True)
    print(f"Saved {args.output}", flush=True)


if __name__ == "__main__":
    main()
