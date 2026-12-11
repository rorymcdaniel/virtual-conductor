"""Build an offline player: python build.py session.json output.html.

Requires FFmpeg, numpy and scipy. The session names a recording, stereo orchestra
render, title and passages. Balance passages supply start/end recording seconds
and a list of [recording second, orchestra second] alignment anchors spanning
the passage. orchestraTrimDB calibrates the render against orchestral rests in
the recording. A stereo passage uses start/end seconds in the orchestra render.
"""

import argparse
import base64
import json
from pathlib import Path
import subprocess

import numpy as np
from scipy import ndimage, signal

RATE = 48_000
FFT = 4096
HOP = 512


def excerpt(path, start, end):
    audio = subprocess.check_output([
        "ffmpeg", "-v", "error", "-ss", str(start), "-i", str(path),
        "-t", str(end - start), "-map", "0:a:0", "-ac", "2", "-ar", str(RATE),
        "-f", "f32le", "-",
    ])
    samples = np.frombuffer(audio, dtype="<f4").reshape(-1, 2)
    if abs(len(samples) / RATE - (end - start)) > 0.05:
        raise ValueError(f"Requested passage extends past the end of {path}")
    return samples


def spectrum(samples):
    _, times, bins = signal.stft(samples, fs=RATE, nperseg=FFT, noverlap=FFT-HOP)
    return times, bins


def estimate_orchestra(mix, path, start, anchors, trim_db):
    recording_time, score_time = np.asarray(anchors).T
    if (np.any(np.diff(recording_time) <= 0) or np.any(np.diff(score_time) < 0)
            or recording_time[0] > start or recording_time[-1] < start + len(mix)/RATE - 0.05):
        raise ValueError("Alignment anchors must span the excerpt in playback order")
    offset = max(0, score_time[0] - 0.25)
    reference = excerpt(path, offset, score_time[-1] + 0.25).mean(axis=1)
    times, bins = spectrum(mix)
    _, reference_bins = spectrum(reference)
    mapped = np.interp(times + start, recording_time, score_time)
    index = np.rint((mapped - offset) * RATE / HOP).astype(int)
    index = np.clip(index, 0, reference_bins.shape[1] - 1)
    # Estimate the orchestra's share of each recorded time-frequency bin.
    recorded_power = ndimage.gaussian_filter(abs(bins)**2, (1, 3))
    reference_power = ndimage.gaussian_filter(abs(reference_bins)**2, (1, 3))
    ratio = reference_power[:, index] * 10**(trim_db / 10) / (recorded_power + 1e-16)
    mask = ndimage.gaussian_filter(np.clip(ratio, 0, 1), (1, 2))
    _, orchestra = signal.istft(bins * mask, fs=RATE, nperseg=FFT, noverlap=FFT-HOP)
    return orchestra[:len(mix)]


def encode(channels):
    pcm = np.rint(channels * 32767).astype("<i2")
    flac = subprocess.check_output([
        "ffmpeg", "-v", "error", "-f", "s16le", "-ar", str(RATE), "-ac", "2",
        "-i", "pipe:0", "-c:a", "flac", "-f", "flac", "pipe:1",
    ], input=pcm.tobytes())
    return base64.b64encode(flac).decode("ascii")


def build(spec, destination):
    session = json.loads(spec.read_text())
    orchestra = spec.parent / session["orchestra"]
    recording = spec.parent / session["recording"]
    passages = []
    for item in session["passages"]:
        start, end = item["start"], item["end"]
        stereo = item.get("stereo", False)
        match = 1
        if stereo:
            left, right = excerpt(orchestra, start, end).T
            mid, side = (left + right) / 2, (left - right) / 2
            match = float(np.sqrt(np.sum(mid**2) / np.sum(mid**2 + side**2)))
            channels = np.column_stack((mid, side))
        else:
            mix = excerpt(recording, start, end).mean(axis=1)
            estimate = estimate_orchestra(mix, orchestra, start, item["anchors"],
                                          session["orchestraTrimDB"])
            channels = np.column_stack((mix, estimate))
        # The same fixed listening trim applies to every passage and setting.
        channels *= 10**(-2 / 20)
        if np.max(abs(channels)) >= 1:
            raise ValueError("Preview exceeds PCM headroom")
        fade = np.linspace(0, 1, int(0.015 * RATE))[:, None]
        channels[:len(fade)] *= fade
        channels[-len(fade):] *= fade[::-1]
        waveform = [round(float(np.percentile(abs(chunk), 98)), 4)
                    for chunk in np.array_split(channels[:, 0], 180)]
        passages.append(dict(name=item["name"], start=start, end=end, stereo=stereo,
                             match=match, waveform=waveform, audio=encode(channels)))
    payload = dict(title=session["title"], passages=passages)
    template = Path(__file__).with_name("player.html").read_text()
    # Prevent a user-provided title from closing the JSON script element.
    data = json.dumps(payload, separators=(",", ":")).replace("<", r"\u003c")
    destination.write_text(template.replace("<!--SESSION-->", data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.session, args.output)
