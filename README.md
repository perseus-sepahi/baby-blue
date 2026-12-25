<p align="center"><img src="docs/baby-blue-icon.png" width="128" alt="Baby Blue"></p>

# Baby Blue

**A private AI assistant for your Mac: chat, your documents, code in your folders, the web and
your tools, with a model that runs on the Mac itself.**

Baby Blue is a desktop app built on [Splash](https://github.com/incoai/splash) by Inco AI, the local
inference engine for Apple silicon, with [OpenCode](https://github.com/anomalyco/opencode) as its
agent. It is a fork of Splash's desktop app, free and open source under the Apache License 2.0.
Website: [perseus-sepahi.github.io/software/baby-blue](https://perseus-sepahi.github.io/software/baby-blue/).

## What it does

- **Chat** with a local model, which can read web pages and search the web after asking you.
- **Projects** with their own instructions, folder, documents, skills and connectors.
- **Documents**: PDF, Word, RTF, HTML, Markdown, text and code, read as text; small ones go to the
  model whole, long ones it searches.
- **Code**: work in a folder of yours in four modes. *Ask* asks before each change or command,
  *Accept Edits* changes files and runs commands that only look, and asks before anything else,
  *Auto* also runs the programs and scripts the work needs and asks only before something
  sensitive (below), and *Plan* only reads. What the
  agent says and does shows in the order it happened, and you can send it a message while it
  works. A changes panel shows the diffs, and *Undo Last Turn* puts the files back (in a git
  repository).
- **Skills** (folders with a `SKILL.md`) and **connectors** (MCP servers, local commands or
  addresses), for every chat or per project.
- **Images**, with a model that sees them.
- **Instructions for every chat**, a light or dark look, and zoom (⌘+ / ⌘−).
- **A working line** under every reply: what the model or agent is doing now, its tokens and its
  speed, so a long turn never looks stalled.

New in 0.11.2:

- **Auto asks far less.** It runs the programs, tools and scripts a task needs, whether or not
  Baby Blue knows them, with the variables a command sets for them, a line's own functions, and
  the process it started and then stops. It deletes what a project can spare: files in the
  project's folder, build folders and temporary files. It still asks, and says why, before it goes
  online, deletes anything else, runs as administrator, reads keys or private files, rewrites git
  history, changes how the Mac is set up, or opens other apps. Auto checks what a command says it
  does; it does not confine the programs it runs, so use it on projects you trust.
- **A folder outside the project is asked about once.** The question has a new answer, *Always
  Allow Here*: for the rest of that chat, changes in that folder go ahead. Deleting there still asks.
- **Replies are read aloud when you ask.** The speaker button under a reply reads it. Reading every
  reply as it is written is off until you turn it on in Settings › Voice; if you had it on, turn it
  on there again.

New in 0.11.1, for voice: what you say in Talk no longer replaces a message you had typed; Talk
and dictation go on when you plug in headphones or change microphone; Esc stops Baby Blue's voice
first and ends the conversation only when it is quiet; and a voice download you cancel no longer
shows as failed.

New in 0.11.0:

- **Fewer questions.** In Accept Edits and Auto, a command that only looks runs without asking:
  `ls`, `cat`, `grep`, `find`, `git status` and their like, piped, looped or with variables,
  wherever they look, except where keys, passwords and private data are kept. In Auto, Python
  given in the command runs too when it only reads and prints. A command in a folder outside the
  project is asked about once, as the command it is. Everything that deletes, goes online, changes
  something outside the folder or isn't known still asks, and says why.
- **Say something while it works.** A message sent as the agent works reaches it before its next
  step, so it can change direction without being stopped. Sent while it asks a question, the
  message is your answer: no, and what to do instead.
- **The reply in order.** What the agent says and the commands it runs show in the order they
  happened, each step's words a paragraph of their own, not all the commands over one block of text.
- **Safer.** Commands the agent runs no longer get OpenCode's own environment, with its password
  and your saved keys in it; a connector gets its own secrets and no other's; the model server's
  key is no longer written to a settings file; and in Accept Edits a change to git's own files or
  to a `.env` asks, as it does in Auto.
- **Fixed:** saving a project no longer undoes documents, skills and connectors changed in the same
  sheet; dictation no longer writes its words twice; the first reply of a new chat is read aloud,
  and Talk no longer ends after it; OpenCode stops when the app quits, and one left running is
  stopped at the next launch; the Changes panel lists every turn's changes, not the last turn's
  alone; the microphone turns off when the window closes; and the app's menus follow the text size.

New in 0.10.1: the window can be made narrow at any zoom. The message box's controls shorten to fit,
and a code chat's changes fold into a bar over it where there is no room beside it.

New in 0.10.0, **Auto mode**: the model edits files and runs the commands it needs in your folder
without stopping at each one. Baby Blue checks every action first and still asks before anything
that deletes files, changes something outside the folder, goes online, touches secrets (`.env`) or
git's history, runs as administrator, or that it doesn't recognize, and says why. It is a check, not a
sandbox: your project's own scripts and tests run unasked and can do what any program of yours can,
so use it on projects you trust, in a git repository.

New in 0.9.0:

- **Voice**, all on your Mac: replies read aloud with neural voices (eight of Kokoro's best,
  American and British, women and men, each to try in Settings › Voice), dictation (⇧⌘D) and
  **Talk**, a spoken conversation that listens, answers aloud and listens again.
- **Math as equations**: LaTeX in replies (`$…$`, `$$…$$`, `\(…\)`, `\[…\]`) is typeset by KaTeX.

Every tool asks before it acts, except reading and searching what you gave it, and what Accept Edits
and Auto do unasked when you choose them. The default model
is [Qwen4-35B-A3B-Uncensored](https://huggingface.co/OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF)
(Q4_K_M, with vision); any model Splash serves works.

## Requirements

- An Apple silicon Mac that Splash supports (M3 or newer), with **48 GB of memory or more**
- macOS 26.4 or later
- About 40 GB free for the default model

## Install

Download [`Baby-Blue.dmg`](../../releases/latest/download/Baby-Blue.dmg) from [Releases](../../releases), open it and drag Baby Blue into
Applications. It is signed and notarized by Apple, and from 0.8.4 on it updates itself (Baby Blue ›
Check for Updates…), taking only updates signed with Baby Blue's own key. On first launch it offers to download the
default model, a web search key (optional, your own Tavily, Exa, Firecrawl, Parallel or TinyFish
key) and a folder to work in.

## Privacy

The model runs on your Mac. Nothing you type leaves it unless you let the model use the web (a
page it reads, or your search provider) or a connector that reaches out. Baby Blue runs OpenCode with
its telemetry, update checks and model lists turned off, in folders of its own. Your keys and
connector secrets stay in your Keychain. Voice models download once from Hugging Face, after you
agree, each file checked against its pinned hash; what Baby Blue reads aloud and what you say to it
never leave your Mac and are never saved.

## Build from source

```bash
cd app && swift build && swift test           # the app and its tests
python3 dev/tools/package_app.py app --version 0.1.0 --macos-min 26.4   # dist/Baby Blue.app
```

Packaging copies Inco's prebuilt Splash runtime (1.7.8, checked against its SHA-256) and OpenCode
2.5.0 (checked the same way) into the app. `dev/tools/release_baby_blue.sh VERSION` builds, signs, notarizes and
publishes a release with its signed update feed. Splash's own documentation is in [SPLASH-README.md](SPLASH-README.md)
and [docs/](docs/).

## Credits and license

- [Splash](https://github.com/incoai/splash) by Inco AI: the inference engine, its runtime and the
  desktop app Baby Blue grew from (Apache License 2.0). Every file Baby Blue changed says so.
- [OpenCode](https://github.com/anomalyco/opencode) (MIT), [Sparkle](https://sparkle-project.org)
  (MIT) and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache License 2.0) for voice, with
  [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (Apache License 2.0),
  [Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) (CC-BY-4.0, NVIDIA)
  and [Silero VAD](https://github.com/snakers4/silero-vad) (MIT), which download on first use; and
  [KaTeX](https://katex.org) (MIT) for math.

Baby Blue is licensed under the Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). The
app's Acknowledgements window lists every license it ships.
