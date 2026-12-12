#!/usr/bin/env python3
# Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
"""Writes app/Sources/Splash/Voice/voice-models.json: every file Baby Blue's voice packs download,
each from a pinned Hugging Face revision, with its size and SHA-256, and where it goes in the
pack's folder. The app downloads exactly these files and checks every hash; FluidAudio then
loads them offline.

    python3 dev/tools/voice_manifest.py            # writes the manifest
    python3 dev/tools/voice_manifest.py --check    # fails if the written one is out of date

Large files' hashes come from the Hub's LFS records; small files are fetched and hashed here.
"""
import argparse
import hashlib
import json
import pathlib
import sys
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "app/Sources/Splash/Voice/voice-models.json"
HUB = "https://huggingface.co"

KOKORO = "FluidInference/kokoro-82m-coreml"
KOKORO_REVISION = "2a6fab11d9a58509115c37b56a82a1b3357893b9"
# The English route of FluidAudio 0.18.6's KokoroAneManager (legacy runtime), as
# ModelNames.KokoroAne lists it, with the fp32 vocoder it fetches for long passes.
KOKORO_MODELS = ["KokoroAlbert", "KokoroPostAlbert", "KokoroAlignment", "KokoroProsody_v2", "KokoroNoise_v2",
                 "KokoroVocoder", "KokoroVocoder_v2", "KokoroTail_v2"]
# Kokoro's English voices graded C or better (hexgrad/Kokoro-82M VOICES.md), af_heart the default.
ENGLISH_VOICES = ["af_heart", "af_bella", "af_nicole", "af_aoede", "af_kore", "af_sarah", "af_alloy", "af_nova",
                  "am_fenrir", "am_michael", "am_puck", "bf_emma", "bf_isabella", "bm_fable", "bm_george"]


def english_speak():
    """Kokoro: its chain in kokoro-82m-coreml/ANE/, its English text-to-phoneme model and lexicons
    in kokoro/ (the folders FluidAudio looks in under its models root), and the voices: af_heart
    as published, the others as the repo's voices/<name>.json, which the app turns into
    <name>.bin as FluidAudio would."""
    entries = []
    for model in KOKORO_MODELS:
        entries.append(("dir", f"ANE/{model}.mlmodelc", f"kokoro-82m-coreml/ANE/{model}.mlmodelc", None))
    entries.append(("file", "ANE/vocab.json", "kokoro-82m-coreml/ANE/vocab.json", None))
    entries.append(("file", "ANE/af_heart.bin", "kokoro-82m-coreml/ANE/af_heart.bin", None))
    for model in ["G2PEncoder", "G2PDecoder"]:
        entries.append(("dir", f"{model}.mlmodelc", f"kokoro/{model}.mlmodelc", None))
    for name in ["g2p_vocab.json", "us_lexicon_cache.json", "gb_lexicon_cache.json"]:
        entries.append(("file", name, f"kokoro/{name}", None))
    for voice in ENGLISH_VOICES[1:]:
        entries.append(("file", f"voices/{voice}.json", f"kokoro-82m-coreml/ANE/{voice}.bin", "kokoroVoice"))
    return {"title": "English voices", "files": files(KOKORO, KOKORO_REVISION, entries),
            "voices": ENGLISH_VOICES}


PARAKEET = "FluidInference/parakeet-tdt-0.6b-v2-coreml"
PARAKEET_REVISION = "ee09c569f73759e6d44c9bd16766f477b2b36d39"


def english_hear():
    """Parakeet TDT 0.6B v2 (CC-BY-4.0), English only, as FluidAudio 0.18.6's AsrModels.load reads
    it: in parakeet-tdt-0.6b-v2/ under the models root (its folder name drops "-coreml")."""
    entries = [("dir", f"{name}.mlmodelc", f"parakeet-tdt-0.6b-v2/{name}.mlmodelc", None)
               for name in ["Preprocessor", "Encoder", "Decoder", "JointDecision"]]
    entries += [("file", name, f"parakeet-tdt-0.6b-v2/{name}", None) for name in ["parakeet_vocab.json", "config.json"]]
    return {"title": "English hearing", "files": files(PARAKEET, PARAKEET_REVISION, entries)}


SILERO = "FluidInference/silero-vad-coreml"
SILERO_REVISION = "b419383c55c110e2c9271fa6ee0ea83d03c70d96"


def talk():
    """Silero VAD (MIT), which tells speech from silence in Talk mode, as FluidAudio 0.18.6's
    VadManager(modelDirectory:) reads it: Models/silero-vad/ under the pack (its folder name drops "-coreml")."""
    name = "silero-vad-unified-256ms-v6.2.1.mlmodelc"
    return {"title": "Talk", "files": files(SILERO, SILERO_REVISION, [
        ("dir", name, f"Models/silero-vad/{name}", None)])}


def get_json(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        return json.load(response)


def tree(repo, revision, path):
    """The files under `path` at `revision`, recursively."""
    url = f"{HUB}/api/models/{repo}/tree/{revision}/{urllib.parse.quote(path)}?recursive=true"
    return [entry for entry in get_json(url) if entry["type"] == "file"]


def info(repo, revision, path):
    url = f"{HUB}/api/models/{repo}/paths-info/{revision}"
    request = urllib.request.Request(url, data=urllib.parse.urlencode({"paths": path}).encode(), method="POST")
    with urllib.request.urlopen(request, timeout=60) as response:
        found = json.load(response)
    if not found:
        raise SystemExit(f"{repo}@{revision} has no {path}")
    return found[0]


def described(repo, revision, entry, path):
    """The file at `path` as the manifest has it: its address, size and SHA-256."""
    url = f"{HUB}/{repo}/resolve/{revision}/{urllib.parse.quote(path)}"
    lfs = entry.get("lfs")
    if lfs:
        return url, lfs["size"], lfs["oid"]
    with urllib.request.urlopen(url, timeout=120) as response:
        data = response.read()
    return url, len(data), hashlib.sha256(data).hexdigest()


def files(repo, revision, entries):
    out = []
    for kind, source, destination, convert in entries:
        found = tree(repo, revision, source) if kind == "dir" else [info(repo, revision, source)]
        if not found:
            raise SystemExit(f"{repo}@{revision} has nothing at {source}")
        for entry in found:
            relative = entry["path"][len(source):].lstrip("/") if kind == "dir" else ""
            url, size, sha = described(repo, revision, entry, entry["path"])
            item = {"url": url, "path": f"{destination}/{relative}" if relative else destination, "size": size, "sha256": sha}
            if convert:
                item["convert"] = convert
            out.append(item)
            print(f"  {item['path']}  {size:,} bytes", file=sys.stderr)
    return out


def manifest():
    packs = {"english-speak": english_speak(), "english-hear": english_hear(), "talk": talk()}
    for pack in packs.values():
        pack["bytes"] = sum(f["size"] for f in pack["files"])
    return {"version": 1, "packs": packs}


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="fail if the written manifest is out of date")
    args = parser.parse_args()
    built = json.dumps(manifest(), indent=1, sort_keys=True) + "\n"
    if args.check:
        if MANIFEST.read_text() != built:
            raise SystemExit(f"{MANIFEST} is out of date: run dev/tools/voice_manifest.py")
        return
    MANIFEST.write_text(built)
    total = sum(p["bytes"] for p in json.loads(built)["packs"].values())
    print(f"wrote {MANIFEST.relative_to(ROOT)}: {total / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
