<p align="center"><img src="docs/lagoon-icon.png" width="128" alt="Lagoon"></p>

# Lagoon

**A private AI assistant for your Mac: chat, your documents, code in your folders, the web and
your tools, with a model that runs on the Mac itself.**

Lagoon is a desktop app built on [Splash](https://github.com/incoai/splash) by Inco AI, the local
inference engine for Apple silicon, with [OpenCode](https://github.com/anomalyco/opencode) as its
agent. It is a fork of Splash's desktop app, free and open source under the Apache License 2.0.

## What it does

- **Chat** with a local model, which can read web pages and search the web after asking you.
- **Projects** with their own instructions, folder, documents, skills and connectors.
- **Documents**: PDF, Word, RTF, HTML, Markdown, text and code, read as text; small ones go to the
  model whole, long ones it searches.
- **Code**: work in a folder of yours in three modes. *Ask* asks before each change or command,
  *Accept Edits* changes files and asks before commands, and *Plan* only reads. A changes panel
  shows the diffs, and *Undo Last Turn* puts the files back (in a git repository).
- **Skills** (folders with a `SKILL.md`) and **connectors** (MCP servers, local commands or
  addresses), for every chat or per project.
- **Images**, with a model that sees them.
- **Instructions for every chat**, a light or dark look, and zoom (⌘+ / ⌘−).

Every tool asks before it acts, except reading and searching what you gave it. The default model
is [Qwen4-35B-A3B-Uncensored](https://huggingface.co/OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF)
(Q4_K_M, with vision); any model Splash serves works.

## Requirements

- An Apple silicon Mac that Splash supports (M3 or newer), with **48 GB of memory or more**
- macOS 26.4 or later
- About 40 GB free for the default model

## Install

Download `Lagoon-<version>.dmg` from [Releases](../../releases), open it and drag Lagoon into
Applications. It is signed and notarized by Apple, and from 0.8.4 on it updates itself (Lagoon ›
Check for Updates…), taking only updates signed with Lagoon's own key. On first launch it offers to download the
default model, a web search key (optional, your own Tavily, Exa, Firecrawl, Parallel or TinyFish
key) and a folder to work in.

## Privacy

The model runs on your Mac. Nothing you type leaves it unless you let the model use the web (a
page it reads, or your search provider) or a connector that reaches out. Lagoon runs OpenCode with
its telemetry, update checks and model lists turned off, in folders of its own. Your keys and
connector secrets stay in your Keychain.

## Build from source

```bash
cd app && swift build && swift test           # the app and its tests
python3 dev/tools/package_app.py app --version 0.1.0 --macos-min 26.4   # dist/Lagoon.app
```

Packaging copies Inco's prebuilt Splash runtime (1.7.8, checked against its SHA-256) and OpenCode
2.5.0 (checked the same way) into the app. `dev/tools/release_lagoon.sh VERSION` builds, signs, notarizes and
publishes a release with its signed update feed. Splash's own documentation is in [SPLASH-README.md](SPLASH-README.md)
and [docs/](docs/).

## Credits and license

- [Splash](https://github.com/incoai/splash) by Inco AI: the inference engine, its runtime and the
  desktop app Lagoon grew from (Apache License 2.0). Every file Lagoon changed says so.
- [OpenCode](https://github.com/anomalyco/opencode) (MIT), [Sparkle](https://sparkle-project.org)
  (MIT) and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).

Lagoon is licensed under the Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). The
app's Acknowledgements window lists every license it ships.
