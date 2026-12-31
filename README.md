# deepseek-maya-installer-for-resolute

DeepSeek-V4.1-Flash-1214 installer script for Ubuntu 26.04 LTS Resolute Raccoon (Server or Desktop), using the [Project Maya](https://github.com/mw00/project-maya) inference engine

The installer sets up Project Maya v1.2.48 and DeepSeek-V4.1-Flash-1214 as a systemd service behind nginx, for web browsers (PC and smartphone) and coding agents on an intranet. Compiling the engine, downloading the model and writing the engine configuration are left to Maya's own setup (`maya.sh`); this installer adds the CUDA toolkit and the other apt packages, the service user, the systemd unit, the nginx site, ufw rules, the selection of GPUs and network interfaces, and an uninstaller.

> **Status**: the installer `install-deepseek-maya.sh` has been run on one real machine (2026-12-31 and 2027-01-01; two GPUs, `Maya-S`): an installation and re-runs went through, among them one with tensor parallel and without picture input, and the web chat works. Much is still untried, among it coding agents, `--uninstall`, the other quantizations and `--drafting measure`. What was seen there, what was checked on the development machine and what remains to be checked is listed under [Verification](#verification).

## Prerequisites

- Ubuntu 26.04 LTS (Resolute Raccoon), x86_64, Server or Desktop, with the `universe` and `multiverse` components enabled. Ubuntu on WSL is not supported (the installer detects it and stops).
  - On Desktop, the display also uses GPU memory, and the service stops while the machine is suspended.
- A CPU with AVX2
- Root privileges (`sudo`)
- Internet access to GitHub (Maya, llama.cpp source), Hugging Face (models), PyPI (Maya's Python packages) and the Ubuntu apt repositories
- One or more NVIDIA GPUs of the RTX 20 series or newer (compute capability 7.5 or higher). Maya has no CPU-only engine. 12 GB of GPU memory or more is recommended. Several GPUs are used together (see GPU selection under [Options](#options)). AMD GPUs and Intel Arc are not supported by this installer.
- **NVIDIA driver 580 or later, installed in advance**. The installer never installs GPU drivers. Install the driver and reboot (e.g. `sudo ubuntu-drivers install`), so that `nvidia-smi` works. The installer stops with an older driver, because the engine is compiled with CUDA 13.
- A fast NVMe SSD with room for the selected quantization, and enough memory for it (see [Quantization](#quantization)); the installer checks both and warns if they look insufficient. Part of every model (the Engram tables) is always read from the disk, so a hard disk is not suitable.

The CUDA toolkit is not a prerequisite: the installer installs `cuda-toolkit-13` from the Ubuntu repository.

## Usage

```
sudo bash install-deepseek-maya.sh                            # interactive install
sudo bash install-deepseek-maya.sh \
    --destdir /opt/deepseek-maya --quant Maya-S ...           # non-interactive install
sudo bash install-deepseek-maya.sh --uninstall                # uninstall
```

- Run as root. The installer is a single file and needs nothing else from this repository.
- Every prompt has a corresponding command-line option and environment variable. Only values that are not given are asked. When standard input is not a terminal, the defaults are used without prompting.
- Values are taken in this order: command-line option, environment variable, the previous installation (`/etc/deepseek-maya/install.conf`), default.
- Re-running the installer updates the existing installation in place: the systemd unit, the nginx site and the other generated files are overwritten; Maya's source tree and the compiled engine are reused when the pinned version is already installed; the model files already downloaded are checked and reused by Maya; the generated API key is kept. Maya's tuning is done again in every run unless `--no-calibrate` is given. If the quantization changed, the installer removes the engine configurations of the other quantizations and offers to delete their model files (only when run interactively).
- `--uninstall` stops and disables the service and removes the systemd unit, the nginx site configuration, `/etc/deepseek-maya`, the ufw rules added by the installer and destdir (with Maya and all downloaded files). apt packages (including the CUDA toolkit), nginx itself and the service user are kept.

### Options

Asked interactively when not given:

| Option | Environment variable | Default |
|---|---|---|
| `--destdir DIR` | `DSMAYA_DESTDIR` | `/opt/deepseek-maya` |
| `--user NAME` | `DSMAYA_USER` | `dsmaya` |
| `--quant Maya-XS\|Maya-S\|Maya-M\|UD-Q4_K_XL\|UD-Q8_K_XL` | `DSMAYA_QUANT` | `Maya-S` |
| `--gpu PCI[,PCI...]\|auto\|all` | `DSMAYA_GPU` | every usable GPU, as described below (asked when two or more GPUs are usable) |
| `--multi-gpu split\|tp` | `DSMAYA_MULTI_GPU` | `split` (asked when two or more GPUs are selected) |
| `--ctx-size 262144\|524288\|786432\|1048576` | `DSMAYA_CTX_SIZE` | `524288` |
| `--thinking none\|low\|medium\|high\|xhigh\|max\|1-100` | `DSMAYA_THINKING` | `high` |
| `--drafting skip\|measure\|on` | `DSMAYA_DRAFTING` | `skip` |
| `--vision` / `--no-vision` | `DSMAYA_VISION` (`yes`/`no`) | `yes` |
| `--web-port PORT` | `DSMAYA_WEB_PORT` | `58080` |
| `--interfaces all\|IF[,IF...]` | `DSMAYA_INTERFACES` | `all` (asked when two or more interfaces have addresses) |
| `--open-ports` / `--no-open-ports` | `DSMAYA_OPEN_PORTS` (`yes`/`no`) | ask when ufw is active |

Never asked (option or environment variable only):

| Option | Environment variable | Default |
|---|---|---|
| `--parallel N` | `DSMAYA_PARALLEL` | `1` (1 to 8) |
| `--calibrate` / `--no-calibrate` | `DSMAYA_CALIBRATE` (`yes`/`no`) | `yes`; for this run only, not saved |
| `--maya-port PORT` | `DSMAYA_MAYA_PORT` | `58081` |

Actions:

| Option | |
|---|---|
| `--yes` | answer yes to warnings, opening ufw ports and uninstalling |
| `--uninstall` | uninstall |
| `--help` | show the help |

GPU selection: the model runs on one GPU, or on several, across which Maya splits the layers of the model. The more GPU memory there is in all, the more of the model's experts are held there instead of in RAM.

- Usable are the NVIDIA GPUs that answer to `nvidia-smi` and that CUDA 13 can compile for (compute capability 7.5 or higher: the RTX 20 series or newer). They may be of different generations: Maya compiles its engine for the compute capabilities of the selected GPUs.
- By default the installer uses all of them. Only a GPU with less than a quarter of the memory of the largest one is left out of the default (Maya's own setup leaves such a card out too: it gets whole layers like the others and runs out of memory), and with more than 16 usable GPUs all but the 16 largest (Maya's limit).
- When two or more GPUs are usable, the installer lists all of them with numbers, their PCI addresses, total memory, memory in use and compute capability, and asks which ones to use: numbers such as `1,2`, or `all`. The default answer is the default selection, e.g. `1,2,4` when the third of four is a small card. Any of the listed GPUs can be selected, alone or together. NVIDIA GPUs that are too old are named below the list without a number.
- `--gpu` takes PCI addresses as shown by `lspci -D`, separated by commas (e.g. `0000:03:00.0,0000:04:00.0`), `auto` for the default selection, or `all` for every usable GPU, the small ones included.
- The default does not look at whether a GPU is already in use. To keep a GPU for something else (e.g. the llama-server of plamo-3-translate-installer-for-resolute, or the display), name the others with `--gpu`, or leave it out when asked.
- The selection is saved like the other settings, so a re-run keeps it, also after a GPU was added; `--gpu auto` selects again.
- The PCI addresses are converted to the `nvidia-smi` numbers Maya takes (`--gpu N` for one GPU, `--gpus N,M,...` for several, the GPU with the most memory first as in Maya's own order) at installation. Re-run the installer after GPUs were added, removed or moved to other slots.
- How the selected GPUs share the model is the next setting.

Use of several GPUs: with two or more GPUs selected, `--multi-gpu` says how they share the model. With one GPU it has no effect and is not asked.

| `--multi-gpu` | |
|---|---|
| `split` (default) | Layer split: each GPU runs layers of its own, and a token passes through the GPUs one after the other. This is how Maya's own setup arranges these files. |
| `tp` | Tensor parallel: GPUs of one kind (the same amount of memory) split each layer between them, in pairs; a GPU without another of its kind runs layers of its own. Two selected GPUs always form the one pair. |

- Tensor parallel can answer faster, but it is not faster on every machine, and it can read long prompts much slower. Two results with two GPUs connected by PCIe only, both with DeepSeek-V4.1-Flash-1214 on Maya: with 2 x RTX 4060 Ti 16 GB tensor parallel answered at 22.9 tokens/s against 20.7 with the layer split and also read prompts of 4K and 8K tokens faster ([an article on Qiita](https://qiita.com/nabe2030/items/f14ae7623ed9f4e85bad), Maya v1.2.19, another quantization); with 2 x RTX 4090 it read a prompt of 9.2K tokens at 224 tokens/s against 1,092 with the layer split (Maya's `docs/SETTINGS.md`, issue #888 of the Maya project). Maya calls tensor parallel on these files an experimental opt-in, which is why the layer split is the default here.
- To find out which is faster on a machine, install with `--multi-gpu tp` and the tuning (see below, on by default): it starts from tensor parallel, also starts the model with the layer split, and takes the layer split only when that answers more than 5% faster. The installer shows what was measured for each (tokens/s answering and reading a prompt of about 16K tokens) and which one was kept, and warns when the one kept reads the long prompt at less than 60% of the speed of the other. With `--no-calibrate` the selection is used as it is.
- With `split` the tuning does not try tensor parallel for Project Maya's quantizations: without the setting below their experts cannot be split between GPUs. With Unsloth's files a group can form all the same, and the tuning may then take it when it answers more than 5% faster.
- What the installer does: it gives Maya's setup `MAYA_DS4_TP_GGUF_UNEVEN=1` (tensor parallel; without it the experts of Project Maya's quantizations cannot be split between GPUs) or `0`, and after the setup writes the size of a group into the engine configuration (`--tp 2`, or `--tp 1` for the layer split), for which Maya's setup has no option.
- With three GPUs or more, `--tp 2` makes pairs of neighbouring GPUs of one kind (in Maya's order, the most memory first); the tuning also tries larger groups.


Context size: the maximum context length in tokens, one of four choices.

| `--ctx-size` | | GPU memory for the context, per conversation and GPU |
|---|---|---:|
| `262144` | 256K, the size Maya recommends when memory allows | about 0.27 GB |
| `524288` | 512K (default) | about 0.55 GB |
| `786432` | 768K. **Not one of Maya's own choices and not tested by the Maya project.** | about 0.82 GB |
| `1048576` | 1M, the model's own maximum | about 1.10 GB |

The memory is taken from the GPU memory that would otherwise hold experts (about 1.1 KB per position), so a longer context makes answers a little slower. Maya also notes that reading a very long prompt is slow, because part of the work grows with the square of its length. Maya's smaller choices (32K, 64K, 128K) are not offered by this installer.

Thinking: the thinking level a request gets when it names none. Users can still choose another level in the web page or per request. Whoever holds the API key can also save a level for all users in the settings of the web page; Maya keeps it in `<destdir>/project-maya/maya-<name>.shared-settings.json` (see [Files](#files) for `<name>`), and it takes the place of `--thinking` until it is cleared there, also after a re-run of the installer with another `--thinking`. The installer does not change what was saved there; at the end it warns when the saved level differs from `--thinking`.

| `--thinking` | |
|---|---|
| `none` | no thinking (Off in the page) |
| `low` | Low (DeepSeek's effort 50) |
| `medium` | the same as `high` |
| `high` | High (effort 75; default, and the default of Maya and of DeepSeek) |
| `xhigh` | the same as `max` |
| `max` | Max (effort 100) |
| a number from 1 to 100 | DeepSeek's own effort level. It is written into the prompt as a hint to the model; it is not a limit in tokens. |

Maya's limit on the thinking in tokens (`thinking_budget`: 32768) is left at Maya's default. Maya's setting `auto` is not offered.

Drafting: DeepSeek's DSpark drafter proposes several tokens ahead and the model checks them; whether it is faster depends on the machine. `skip` (default) runs without the drafter and measures nothing. `measure` lets Maya's speed calibration measure it during the installation (10 to 30 minutes, the model is loaded twice) and keep it only if it is faster. `on` uses the drafter without measuring. A typical use is to install with `skip` first and to re-run with `--drafting measure` later.

Maya measures only on GPUs that are free: when more than 1.5 GiB of the memory of one of them is in use (more than a display takes, by Maya's reckoning), or another model of Maya is loaded there, it skips the measurement and its setup still ends without an error. With `measure` the installer therefore warns and asks before Maya's setup if a selected GPU has more than 1536 MiB in use, and stops after the setup if the drafter was not measured. Free the GPUs and re-run the installer, or re-run it with `--drafting skip` or `--drafting on`; the downloads are kept.

Tuning: after Maya's setup the installer lets Maya tune the engine for the machine (Maya's `--calibrate`). Maya measures the real output speed with the ways the selected GPUs can be grouped (`--tp`, starting from `--multi-gpu`; with one GPU there is nothing to group) and with fewer CPU threads than the engine takes by itself (`--cpu-threads`), and keeps a setting only when it is clearly faster. Every setting tried is a start of the model of its own, so this takes long: by Maya's estimate 12 to 40 minutes for one GPU, and more for several.

- It is on by default and is done in every run of the installer. `--no-calibrate` leaves it out of that run; the option is not remembered, so the next run tunes again.
- Maya keeps the result (in the engine configuration and in `<destdir>/.config/project-maya/calibration.json`) and applies it in runs without the tuning, but only for the same GPUs, CPU, amount of RAM and quantization and the same `--vision` setting (a result for another context size is taken when there is none for the selected one).
- Like `--drafting measure`, the tuning needs the selected GPUs to themselves (no more than 1.5 GiB of memory in use on each, and no other model of Maya on them): otherwise Maya only warns and tunes nothing, and the engine works with the settings of Maya's setup. The installer says so before Maya's setup when it finds such a GPU, and warns afterwards when Maya recorded no result. Neither stops the installation; to tune later, re-run the installer when the GPUs are free.
- Maya's setup of this model does not tune by itself, so the tuning is a second run of `maya.sh` (`--config <configuration> --calibrate --no-start`), which starts no server. Its output is kept in `<destdir>/project-maya/maya-calibrate.log`.

Parallel requests: `--parallel N` lets Maya answer up to N requests at once. Each one keeps a whole context in GPU memory (the figures in the table above, times N).

Pictures: with `--vision` (default), Maya also downloads the model's vision tower (about 1 GB), so that pictures can be attached in the chat and sent through the APIs. The engine keeps the tower in RAM (about 1 GB) as long as the service runs, whether pictures are sent or not, and borrows about 320 MB of the first GPU's memory while a picture is read (in some arrangements of the GPUs' memory it keeps that much for itself all the time; the engine's log says which). `--no-vision` makes the model text only and saves the download and that memory, which is little beside the model itself. The installer asks.

Network interfaces: when two or more network interfaces have global addresses (container/VM bridges such as `docker0`, `virbr0` and `lxdbr0` are ignored), the installer asks on which of them the web server accepts connections from other hosts (`all` or numbers). With selected interfaces, nginx listens on their current addresses plus `127.0.0.1` (and `::1`), and the ufw rules are limited to them (`ufw allow in on IF to any port PORT proto tcp`). The interface names are saved and the addresses are looked up at installation, so re-run the installer if an address changes. ufw rules added by an earlier run that are no longer wanted are removed.

API key: the web chat page and coding agents always need the API key, and there is no option or question for it; see [API key](#api-key).

### Files

```
<destdir>/                                  default /opt/deepseek-maya; home directory of the service user
  .deepseek-maya-installation               marker checked by --uninstall
  .config/project-maya/calibration.json     result of --calibrate, kept by Maya
  project-maya/                             Maya's source tree (extracted release archive)
    .venv/                                  Maya's Python environment
    third_party/                            llama.cpp source at Maya's pinned commit
    build/maya-ds4                          the compiled DeepSeek engine
    maya-<name>.json                        engine configuration written by Maya's setup
    maya-<name>.json.bak-<date>             the configuration before a setup run changed it (kept by Maya)
    maya-<name>.shared-settings.json        settings saved for all users in the web page (written by Maya; only if any)
    maya-<name>.log                         engine log
    maya-setup.log                          output of the last run of Maya's setup (kept by the installer)
    maya-calibrate.log                      output of the last tuning (kept by the installer)
  models/
    DeepSeek-V4.1-Flash-1214-Maya-GGUF/     Project Maya's quantizations
      Maya-XS/, Maya-S/, Maya-M/            model files of a quantization, with Maya's pack (maya-ds4/) inside
      dspark/, vision/                      the drafter and the vision tower, shared by the quantizations
      Engram-Q6_K/                          the n-gram tables of another of these quantizations, linked (only if shared)
    DeepSeek-V4.1-Flash-1214-GGUF/          Unsloth's quantizations
      UD-Q4_K_XL/, UD-Q8_K_XL/              model files of a quantization, with Maya's pack inside
      dspark/, vision/, Engram-Q6_K/        the drafter, the vision tower and Maya's n-gram tables, shared
    refusal-directions/                     a small file Maya's setup downloads by itself (see Engine)
/etc/deepseek-maya/
  install.conf                              settings of the installation
  maya.env                                  API key (MAYA_API_KEY) and Maya's switches (root and the service user only)
/etc/systemd/system/deepseek-maya.service   maya.sh --config .../maya-<name>.json (127.0.0.1:58081)
/etc/nginx/sites-available/deepseek-maya    (linked from sites-enabled)
/etc/logrotate.d/deepseek-maya              rotation of the engine log
```

`<name>` is Maya's setup id of the quantization (see [Quantization](#quantization)), e.g. `maya-deepseek-1214-maya-s.json` for `Maya-S`. Each quantization has a configuration of its own; after a change of the quantization the installer removes the configurations of the others (with their saved settings and Maya's copies of them), so that only the installed one is left. Their logs stay.

Maya's release archive (the archive of the tag v1.2.48) is downloaded from GitHub over HTTPS with `curl`; `git` is not needed. The installer does not verify the archive with a checksum. Everything else is downloaded and verified by Maya's setup: the llama.cpp source at a pinned commit, its Python packages from PyPI, and the model files, the drafter and the vision tower from pinned Hugging Face revisions with fixed sizes and SHA-256 checksums. The one exception is the small "refusal direction" file (see [Engine](#engine)): Maya's setup fetches it again in every run from the `main` branch of Maya's model repository and checks only its format.

## Models

- DeepSeek-V4.1-Flash-1214
  - https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1214
  - Quantized by Project Maya: https://huggingface.co/peasantsmith/DeepSeek-V4.1-Flash-1214-Maya-GGUF
  - Quantized by Unsloth: https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF

## License

### License of this repository

The files in this repository (the installer and the documentation) are distributed under the MIT License. See [LICENSE](LICENSE).

### License of DeepSeek-V4.1-Flash-1214

The model files downloaded through the installer are not part of this repository. DeepSeek-V4.1-Flash-1214 is distributed by DeepSeek under the MIT License, and so are the quantized files of Project Maya and Unsloth that the installer offers. The installer therefore does not ask for a license confirmation.

- Project Maya itself is distributed under the MIT License; it is built on ggml / llama.cpp (MIT License).
- The CUDA toolkit installed from the Ubuntu `multiverse` component is NVIDIA's proprietary software under NVIDIA's own license.

## Engine

- Project Maya v1.2.48
  - https://github.com/mw00/project-maya/releases/tag/v1.2.48
- Maya publishes source only. The installer downloads the archive of the tag, and Maya's setup compiles the DeepSeek engine (`build/maya-ds4`) on the machine with `cuda-toolkit-13` (CUDA 13.1) and the default `g++` (15.2) of Ubuntu 26.04. This takes minutes to half an hour at the first installation.
- The version is pinned: Maya's update check is disabled (`MAYA_UPDATE_CHECK=0`), and the Update button of Maya's page cannot work without a git checkout. Updating Maya means updating this installer and re-running it.
- Maya's setup and `maya.sh` are always run as the service user, with destdir as its home directory.
- Maya's setup is run without starting the server (`--no-start`); the service is started by systemd afterwards. The tuning (default) and `--drafting measure` load the model during the installation as well, several times: these loads run inside the installer's session, not inside the systemd unit, so the installer lifts the limit on locked memory for these runs itself (the unit has `LimitMEMLOCK=infinity`). With `--no-calibrate` and without `measure` the model is loaded only once, by the service.
- Conversations are kept (`MAYA_DS4_SLOT_KEEP=1`): the DeepSeek engine holds one conversation per parallel request, and without this setting a request that belongs to another conversation makes the engine read the whole prompt again from the first token. With it, a conversation that is replaced is set aside in RAM or under `models/` (in the model folder's `maya-ds4/slots`, up to 16 GB) and taken back when it continues, so a web chat and a coding agent can take turns.
- Downloading models through the page, the Ollama-style API (`/api/tags`, `/api/pull`, `/api/delete`, `/api/chat`, ...) and llama.cpp's `/models/load` and `/models/unload` are turned off (`MAYA_MODEL_MANAGEMENT=0`). The model is selected by the installer only.
- That switch does not cover the Models page of Maya's web page itself (`/api/models/settings`, `/api/models/switch`, `/api/models/delete`), which a holder of the API key can still use (see [API key](#api-key) for what such a person can do). As the source reads, the installed model cannot be removed that way: the model that is running can only be deleted after a switch to another configuration, and the installer leaves no other one. The engine settings of that page can be changed; a re-run of the installer sets them again.
- Maya's setup also downloads a small file of its own, a "refusal direction" for DeepSeek-V4.1-Flash-1214 (a few KB): one direction in the model's internal state that goes with the model declining a request. The engine loads it switched off, and answers are then the same as without the file. A request can switch it on for itself (`"ablate": true`), and the web chat has a switch for it per chat: while such a request is answered, that direction is taken out of the model's computation, so the model also answers requests it would otherwise refuse. Other users' requests are not affected. The installer leaves this as Maya sets it up, off by default, as glm-maya-installer-for-resolute does. When Maya's repository has no such file, Maya's setup goes on without it and the switch is not available.
- At start, the engine pins most of the free RAM (all but about 6 GB) and warms its caches; a start takes minutes.

## Quantization

Selected with `--quant`. The installer gives Maya's setup the setup id of the quantization (`--model <setup id>`); Maya names the engine configuration after it (`maya-<setup id>.json`).

| `--quant` | Provider | Maya's setup id | Download | Memory for the whole model |
|---|---|---|---:|---:|
| `Maya-XS` | Project Maya | `deepseek-1214-maya-xs` | 283 GB | 121 GB |
| `Maya-S` (default) | Project Maya | `deepseek-1214-maya-s` | 316 GB | 154 GB |
| `Maya-M` | Project Maya | `deepseek-1214-maya-m` | 338 GB | 177 GB |
| `UD-Q4_K_XL` | Unsloth | `deepseek-1214-ud-q4_k_xl` | 465 GB | 298 GB |
| `UD-Q8_K_XL` | Unsloth | `deepseek-1214-ud-q8_k_xl` | 472 GB | 306 GB |

- These are the GGUF files of the model that Maya's own setup lists and that the Maya project supports: its own three quantizations and two of Unsloth's. Unsloth's seven smaller files (`UD-IQ1_S` to `UD-Q3_K_XL`) were taken out of Maya's lists in December 2026 and are not offered; Project Maya's quantizations cover that range. The EXL3 files Maya lists as well are not offered either.
- The figures are from Maya v1.2.48 (`tools/ds4/download_1214.json`): the sizes of the files Maya's setup downloads, added up, and Maya's `memory_gb` of each quantization.
- Download: the model files, including the n-gram (Engram) tables (161 GB), which always stay on the SSD, the DSpark drafter (4.3 GB, the same one for every quantization, **also with `--drafting skip`**) and the vision tower (1 GB; not with `--no-vision`). Unsloth's files are used with Maya's own Q6_K n-gram tables instead of the table file among Unsloth's, which is not downloaded; the figures count Maya's tables. Maya builds its pack (about 1 GB) inside the model folder, and kept conversations take up to 16 GB more. The installer checks for the download size plus about 20 GB of free disk space.
- Memory for the whole model: GPU memory and RAM together that hold every expert, the context aside. With less, Maya keeps as many experts as fit and reads the rest from the SSD, which is much slower. The installer says so when the RAM and the memory of the selected GPUs together are less, and warns and asks whether to continue when the machine has less than 32 GB of RAM, the minimum Maya names.
- `Maya-XS` has its experts in about 1.6 bits, `Maya-S` in about 2.2 bits and `Maya-M` in about 2.5 bits. `UD-Q8_K_XL` keeps DeepSeek's own formats and is the closest to the original.
- `Maya-XS` answers with other sampling defaults than the rest (temperature 0.6, top-p 0.95, top-k 20: Maya's "Balanced"); the other quantizations use DeepSeek's own (temperature 1.0, top-p 1.0). These are Maya's choices, written by its setup.
- The three quantizations of Project Maya share their n-gram tables, and so do Unsloth's: a second quantization of the same provider links the copy on the disk instead of downloading it again, as the source reads (to be checked on real hardware).

## Architecture

```
web browser / coding agent
  → nginx (TCP 58080, on the selected network interfaces)
    → Maya server (127.0.0.1:58081; systemd unit deepseek-maya.service, service user)
      → Project Maya engine maya-ds4 (child process of the server; one GPU or several)
```

- Maya's server provides the web chat page with its monitor (`/`), the OpenAI-compatible API (`/v1/chat/completions`, `/v1/responses`, `/v1/models`) and the Anthropic-compatible API (`/v1/messages`) on one port. There is no `/v1/completions`, no `/v1/messages/count_tokens` and no embeddings endpoint.
- nginx (`nginx-full` from apt) is the only part reachable from other hosts. It passes every request on to Maya as it is and never holds the API key; it only refuses a change of Maya's port (see [API key](#api-key)). The site `deepseek-maya` does not use `default_server`, so it can live beside other sites (e.g. those of plamo-3-translate-installer-for-resolute and qwen-strata-installer-for-resolute, whose default is TCP 8080, and glm-maya-installer-for-resolute on TCP 48080); the ports of this installer, TCP 58080 and 58081, are the defaults of none of them. Responses are not buffered (streaming), the timeouts are 3660 seconds and request bodies may be up to 256 MiB (pictures and files are sent inline).
- The service runs as the user given at installation (default `dsmaya`). If the user does not exist, it is created as a system user without login and with destdir as its home directory. An existing user is used only if its home directory is destdir.
- systemd unit: `Type=simple`, `maya.sh --config <destdir>/project-maya/maya-<name>.json --port 58081 --plain`, `EnvironmentFile=/etc/deepseek-maya/maya.env`, `LimitMEMLOCK=infinity` (the engine pins the experts in RAM), `TimeoutStartSec=infinity`, `TimeoutStopSec=600` (the engine saves its conversations and frees the GPUs), `KillMode=mixed`, `Restart=on-failure`, `RestartSec=30`, `After=plamo-3-translate-llama.service plamo-3-translate-uwsgi.service` and `Conflicts=glm-maya.service qwen-strata.service` (see [Coexistence with other services](#coexistence-with-other-services)). Sandboxing is light (`NoNewPrivileges`, `ProtectSystem=full`) until the service has been tested on real hardware.
- Logs: `journalctl -u deepseek-maya` (server) and `<destdir>/project-maya/maya-<name>.log` (engine; rotated weekly by logrotate with `copytruncate`).
- TLS is out of scope. The service is meant for an intranet, not for the internet.

### Coexistence with other services

- **[glm-maya-installer-for-resolute](https://github.com/astanabe/glm-maya-installer-for-resolute)** (`glm-maya.service`, TCP 48080 and 48081) and **[qwen-strata-installer-for-resolute](https://github.com/astanabe/qwen-strata-installer-for-resolute)** (`qwen-strata.service`, TCP 8080 and 8081 by default): all three can be installed on one host, but only one of them runs at a time, because each needs a GPU and most of the RAM.
  - The unit declares `Conflicts=glm-maya.service qwen-strata.service` and the units of the other two installers name `deepseek-maya.service` in the same way, so starting one stops the one that is running.
  - If `glm-maya.service` or `qwen-strata.service` is running or enabled, the installer stops and disables it before Maya's setup (the summary shown before the installation says so). Maya's setup is not a unit start, so `Conflicts=` alone would leave the other service holding its GPU and RAM at that point. The installers of the other two do the same with `deepseek-maya.service`. The service installed or re-installed last is therefore the one that runs and that starts at boot.
  - Switch by hand with `sudo systemctl disable --now glm-maya qwen-strata && sudo systemctl enable --now deepseek-maya`, or likewise for one of the others. Keep only one of the three enabled: with more than one enabled, systemd starts only one of them at boot, and which one is not defined.
  - `--uninstall` does not enable `glm-maya.service` or `qwen-strata.service` again; it prints the commands to do so.
- **[plamo-3-translate-installer-for-resolute](https://github.com/astanabe/plamo-3-translate-installer-for-resolute)** (`plamo-3-translate-llama.service`, `plamo-3-translate-uwsgi.service`, TCP 8080 and 8081 by default): can run at the same time, on another GPU. Because Maya pins most of the RAM that is free when it starts, the unit is ordered after the two plamo services.
  - By default this installer takes every usable GPU, also the one that the llama-server of plamo-3-translate uses. Give `--gpu` with the other GPUs (or leave that GPU out when asked) to keep it for plamo-3-translate.
  - `plamo-3-translate-llama.service` counts as started only when its model is loaded (it waits for the `/health` of its llama-server), so at boot Maya starts after llama-server has taken its memory.
  - The same wait applies to `systemctl start deepseek-maya` or `restart`, and to the start at the end of this installer, while `plamo-3-translate-llama.service` is still loading its model: the command returns when Maya has been started after that. There is no time limit on the plamo side.
  - If llama-server exits while it loads its model, `deepseek-maya` is started when that first attempt has failed; it does not wait for the retries.
  - Restarting the plamo services while Maya runs leaves them only the few GB Maya left free; restart `deepseek-maya` afterwards in that case.

### API key

The web chat page, coding agents and the management functions all need the API key, always. There is no option to change that and the installer does not ask.

- Maya has a single API key that is either required for everything except the web page itself and `/health`, or not set at all. Without a key, Maya trusts requests from `127.0.0.1` for its management functions, and behind nginx every request comes from `127.0.0.1`. The installer therefore always sets a key in Maya (`MAYA_API_KEY` in `/etc/deepseek-maya/maya.env`, generated at the first installation, kept afterwards).
- Maya checks the key itself. nginx passes every request on with the client's own headers; it does not add the key for anybody and does not hold it.
- Without the key, only the page itself (`/`, `/web/`, `/fonts/`) and `/health` answer. `/health` says the model's name, the context size and Maya's version.
- Web chat: the page opens without the key and says "API key needed". Enter the key under Settings › Connect your tools; it is kept in that browser, so this is needed once in each browser (PC and smartphone).
- Coding agents: give them the key as their API key (`Authorization: Bearer <key>` or `x-api-key: <key>`).
- Show the key: `sudo sed -n 's/^MAYA_API_KEY=//p' /etc/deepseek-maya/maya.env`
- Replace the key: delete the `MAYA_API_KEY=` line from `/etc/deepseek-maya/maya.env` and re-run the installer, which generates a new one and restarts the service. Every browser and agent then needs the new key.
- The service is plain HTTP: the key crosses the network unencrypted with every request.

Maya knows only one kind of key: **whoever has it can also use Maya's management functions**, through the page or with the same requests.

- What such a person can change for all users: the context size (the model is loaded again), the engine settings of the Models page (GPUs, pictures, parallel requests, drafting and others, and whether the refusal ablation is on for requests that do not say; the engine starts again), Turbo (faster answers that are no longer exactly the model's), the thinking budget, the Chat settings saved for all users, and the counters and prices of the token usage. Such a person can also read the state of the server and a report of the machine, the engine settings and lines of the log.
- **A change of Maya's port is refused by nginx** (any request to `/api/port` but a `GET`: HTTP 403), with or without the key: Maya would move away from the port that the nginx site and the systemd unit name, and the service would be gone until the installer is re-run. The port is set with `--maya-port` only.
- Not possible, as the source reads: downloading models, deleting the installed model or switching to another one, and updating Maya (see [Engine](#engine)).
- So give the key only to people who may do the above. There is no second password for the management functions.

## Client

- Web browser (PC and smartphone): `http://<server>:58080/`
- Coding agent, OpenAI-compatible: base URL `http://<server>:58080/v1`
- Coding agent, Anthropic-compatible: base URL `http://<server>:58080` (e.g. Claude Code: `ANTHROPIC_BASE_URL=http://<server>:58080`)
- Both need the API key: the web page asks for it once in each browser (Settings › Connect your tools), coding agents take it as their API key (see [API key](#api-key) for how to show it).

The model name (`deepseek-v4.1-flash-1214`) is reported by `/v1/models`, together with the context size (`context_length`). Thinking can be set to Off, Low, High or Max, in the page or per request; without that, the level given with `--thinking` applies, or the level saved for all users in the page's settings if there is one. For reuse of a kept conversation, a client must send each assistant turn's `reasoning_content` back as it received it.

When the model declines a request it should not have declined, the request can be sent again with `"ablate": true` (both APIs), or with the Refusal ablation switch of the chat's settings in the web page; see [Engine](#engine).

## Procedure

1. Ask the user for destdir (default `/opt/deepseek-maya`), user name (default `dsmaya`), quantization (default `Maya-S`), GPUs (only if two or more are usable; default: all of them), how several GPUs share the model (only if two or more are selected; default: layer split), context size (default 524288), thinking level (default `high`), drafting (default `skip`), whether pictures can be read (default yes), web server port (default 58080), network interfaces to listen on (only if two or more have addresses), and whether to open the port in ufw (only if ufw is active and the port is not allowed yet); show a summary
2. Check prerequisites: Ubuntu 26.04 on x86_64 and not WSL, AVX2, the NVIDIA driver (580 or later) and the selected GPUs (compute capability 7.5 or higher), the ports are not in use, destdir is empty or a previous installation, the service user's home directory, free disk space and memory (warn and ask to continue if insufficient)
3. Install missing dependencies via apt: `cuda-toolkit-13 build-essential python3 python3-venv nginx-full curl ca-certificates tar pciutils`
4. Create the service user if needed and prepare destdir
5. Stop the existing `deepseek-maya` service; stop and disable `glm-maya.service` and `qwen-strata.service`, each if it is running or enabled (Maya's setup and the engine need the GPUs and the RAM). If more than 1.5 GiB of the memory of a selected GPU is still in use: with `--drafting measure`, warn and ask whether to continue; else, unless `--no-calibrate` is given, only warn that Maya will skip its tuning
6. Download Maya's release archive and extract it into `<destdir>/project-maya` (skipped when the pinned version is already there; when a tree of another version is replaced, the configuration of the selected quantization, `maya-<name>.json`, and its `maya-<name>.shared-settings.json` are carried over)
7. Generate the API key, or reuse the existing one, and write `maya.env`
8. Run Maya's setup once as the service user, without questions and without starting the model (`maya.sh --setup --yes --plain --no-start --download-model --model <setup id> --gpu N --context N --port N --models-dir <destdir>/models --parallel N --drafting off|measure|on --env MAYA_DS4_SLOT_KEEP=1 --env MAYA_DS4_TP_GGUF_UNEVEN=1|0`, with `--gpus N,M,...` in place of `--gpu N` for several GPUs and with `--no-vision` when pictures are not wanted): it creates `.venv`, fetches the llama.cpp source, compiles the engine, downloads and checks the model, builds the pack, writes `maya-<name>.json` and measures the drafter when asked. Maya's setup also ends without an error when it has done nothing, so the installer checks afterwards that the configuration was written in this run and is for the selected quantization, that the engine exists, that the configuration runs on the selected GPUs, that the pack named in the configuration exists, and with `--drafting measure` that the drafter was measured (`installer.speed_calibration.kept` in the configuration). With several GPUs, write their use into the configuration (`--tp`). Unless `--no-calibrate` is given, run Maya's tuning (`maya.sh --config <configuration> --calibrate --no-start --plain`, as the service user) and report what it kept; a tuning that Maya did not make is a warning. Then set the thinking level in `maya-<name>.json` (`reasoning_effort`), because Maya's setup has no option for it and writes `high` on every run, and remove the configurations of other quantizations
9. Write the systemd unit, the nginx site and the logrotate configuration, test the nginx configuration (on failure the site is disabled again so that other sites are not affected), enable and start the service
10. Configure ufw as answered in step 1 (if ufw became active after step 1, ask here) and save `install.conf`
11. Test: wait until `/health` of Maya answers 200 with the model loaded, then check through nginx that `/health` works, that a management request (`/status`), `/metrics`, `/v1/models` and `/v1/chat/completions` are refused without the key, that a management request is accepted with it, that a change of Maya's port is refused also with it, that `/v1/models` reports the selected context size, and that a short chat completion with the key is answered; the thinking level `/health` reports is shown, and a warning is given if a level saved in the settings of the web page (`GET /settings`) takes the place of `--thinking`. If the quantization changed, offer to delete the model files of the other quantizations (only when run interactively)

## Known limitations

- Run on one real machine only, with one set of settings (see [Verification](#verification)).
- NVIDIA GPUs of the RTX 20 series or newer only. AMD GPUs, Intel Arc, older NVIDIA GPUs (V100, GTX 10) and WSL are not supported.
- Several GPUs: nothing about them could be tried on the development machine. By default every usable GPU is taken, also one that another service uses.
- Tensor parallel (`--multi-gpu tp`) is an experimental setting of Maya for these files; on the one machine it was run on it answered faster, but on some machines it reads long prompts much slower than the layer split (see Use of several GPUs under [Options](#options)). With the tuning, the grouping of the GPUs in use can differ from the one selected.
- The tuning is done again in every run of the installer unless `--no-calibrate` is given, and starts the model several times (by Maya's estimate 12 to 40 minutes for one GPU, more for several).
- The context size 768K is outside Maya's own choices and untested by the Maya project.
- Does not run at the same time as the services of glm-maya-installer-for-resolute and qwen-strata-installer-for-resolute; installing one of the three stops and disables the other two.
- While Maya runs, other programs get little RAM.
- A thinking level saved for all users in the settings of the web page (possible with the API key) takes the place of `--thinking`; the installer warns about it but does not change it.
- `--drafting measure` and the tuning need the selected GPUs to themselves (no more than 1.5 GiB of memory in use on each); otherwise Maya measures nothing. The installer then stops after Maya's setup with `measure`, and only warns about the tuning.
- One API key for everything: every user of the web chat and every coding agent has the key that also opens Maya's management functions (all but the change of the port), there is no way to give somebody the chat alone, and the key is sent unencrypted. Using the page includes switching on Maya's refusal ablation for one's own requests.
- Downloading models, Maya's Ollama-style API and llama.cpp's load and unload requests are turned off, and Maya cannot update itself. The rest of the Models page works for whoever holds the API key.
- Maya's refusal ablation is available to every user of the chat and of the API for their own requests (off unless a request asks for it); see [Engine](#engine).
- After a change of the quantization, Maya is expected to link the n-gram tables (161 GB) of a quantization that is already on the disk instead of downloading them again, but this has not been seen on real hardware. Keep that much disk space free before switching, and delete the other quantization's files only afterwards (the installer offers it at the end).
- Kept conversations use up to 16 GB under `models/` in addition to the figures in the table.
- Claude Code and other Anthropic-compatible clients that call `/v1/messages/count_tokens` get a 404 for that call.
- TLS is out of scope.

## Verification

The development machine has no supported GPU, so the installer cannot be run as a whole there. What is written here about Maya comes from reading the documentation and the source of Maya v1.2.48, and what is written about the apt packages from the package index and the package contents of Ubuntu 26.04.1 (`cuda-toolkit-13` 13.1.1 in `multiverse`; its headers accept GCC up to 15; `nvcc` is installed as `/usr/local/cuda-13.1/bin/nvcc`, where Maya looks for it).

Run on real hardware (2026-12-31, by the user; AMD Ryzen 9 7950X, 192 GB DDR5-5600, 2 x NVIDIA GeForce RTX 3060 12 GB; reported in words, no logs were kept here):

- An installation of `Maya-S` with a context of 1M (`--ctx-size 1048576`) and `--drafting skip` on both GPUs and with the tuning ran to its end. The other settings were the defaults.
- It follows that on this machine the engine builds, that Maya's setup runs without questions with the options the installer gives it (`--model deepseek-1214-maya-s`, `--gpus N,M`) and writes the configuration, the GPUs and the pack as the installer checks them, that the service starts under the unit, and that the installer's own tests at the end pass (the installer stops at the first one that fails): `/health`, 401 without the API key and 200 with it, the refused change of Maya's port, the context size of 1048576 in `/v1/models`, a chat completion.
- The tuning ran and finished, and the installer reported its result.
- Maya downloaded the DSpark drafter although `--drafting skip` was given, as described under [Quantization](#quantization).
- The download of the model ran at about 33 MB/s on a line of 1 Gbps or more; the limit was probably somewhere on the route (from the development machine one connection to the same file gave about 79 MB/s).
- The web chat works, with the API key entered in the page.
- A re-run of the installer with the same settings went through.
- Speed: just under 20 tokens/s while answering, as the server's lines in `systemctl status deepseek-maya` show. glm-maya-installer-for-resolute with `Maya-M-Derisked` gave about the same on the same machine.
- While it answers, the engine keeps one thread busy on each physical core and leaves the second threads of the cores alone, as its source says.
- 2027-01-01, on the same machine: a re-installation with `--multi-gpu tp` and `--no-vision` went through. The tuning kept tensor parallel, and the web chat then answered at about 25 tokens/s, against just under 20 before (with the layer split and with picture input); the difference can be felt.
- The tuning of that run, from `maya-calibrate.log` (Maya's own measurement: short questions with thinking off, and one prompt of 16,245 tokens):

  | Grouping | Groups the engine formed | Answering | Reading the long prompt |
  |---|---|---:|---:|
  | `--tp 2` (tensor parallel) | 2/2 | 19.5 tokens/s | 639 tokens/s |
  | `--tp 1` (layer split) | 1/1 | 17.0 tokens/s | 467 tokens/s |

  So on this machine tensor parallel is faster in both, by about 15% in answering and 37% in reading, and the engine does form the group of two GPUs with the settings the installer writes. With 12 CPU threads in place of the engine's own 16 answering stayed at 19.5 tokens/s, so the engine's own number was kept. Maya announced 18 to 50 minutes for this tuning (three starts of the model).

Checked on the development machine (2026-12-31, before that run), without root and without a GPU, by sourcing the installer into test scripts:

- `bash -n` and `shellcheck` (0.11): no findings
- Settings: the order option, environment variable, `install.conf`, default; the five quantizations in any case, with Maya's setup id, key and folder of each; an unknown quantization and each of Unsloth's seven files that are not offered stop the installer; the options for the API key of earlier installers are refused as unknown, and their environment variables and their lines in an `install.conf` are not read; the tuning is on unless `--no-calibrate` or `DSMAYA_CALIBRATE=no` is given (the option wins over the environment, an invalid value stops), and is neither saved in nor read from `install.conf`; the summary, the help and the list of quantizations in the question
- GPU selection with a stand-in for `nvidia-smi` (102 checks together with the settings): one GPU; two alike; four usable GPUs of which the third is small beside one that is too old (the default is the other three, the most memory first; `all` adds the small one, never the old one); a GPU at exactly a quarter of the largest one kept and one below left out; 17 GPUs (16 taken, `all` stops); `--gpu` with one address, several, short ones, the same one twice, `auto` and `all`, and what stops (an invalid address, an unknown GPU, a GPU too old for CUDA 13, which is also named when it is the only one); a saved selection that is kept and one that is gone (chosen again with a warning); a compute capability that is not reported; the conversion of the PCI addresses to Maya's numbers in the order given to Maya; the question (the default answer, numbers, `all`, an invalid answer asked again)
- `preflight` and the check of GPUs in use (27 checks): the driver floor, the lowest compute capability of several GPUs, the memory of all selected GPUs added up against the figure of the quantization, RAM below Maya's minimum, disk space; a GPU with 1537 MiB in use is named and one with 1536 MiB is not; with the tuning alone a warning, with `--drafting measure` a question (stops without a terminal unless `--yes`), nothing with `--no-calibrate` and without `measure`, and only selected GPUs count
- Maya's setup and tuning, with a stand-in for the release archive whose `maya.py` parses the options as Maya names them, ignores `--calibrate` in a setup as Maya's does for this model, and tunes only on a start of a configuration (79 checks): the arguments of the setup for one GPU (`--gpu N`) and for two (`--gpus N,M`), for two quantizations and the `--drafting`, `--parallel`, `--ctx-size` and `--vision` settings; that the tuning is a second run (`--config <configuration> --calibrate --no-start --plain`) and that there is none with `--no-calibrate`; the environment of both runs (no API key, the update check off, standard input not a terminal) and the two logs; what the installer reports of the tuning; a tuning that Maya skips or that ends with an error (a warning, and the installation goes on); the checks after the setup (a setup that fails, that does nothing, also when a configuration of an earlier run is there, that writes the configuration of another quantization or one for other GPUs, without the engine, without the pack, with a measurement that did not run or broke off or that does not keep the drafter); `reasoning_effort` as a word or as a JSON number with the rest of the configuration unchanged (the result of the tuning and the refusal direction among it); an `api_key` left in the configuration is removed; after a change of the quantization the configuration of the other one is gone with its start script and Maya's copy of it, while a file of the user's own, the logs, the selected quantization's files and the model files stay; reuse of an extracted tree of the pinned version, replacement of a tree of another version (the selected quantization's configuration and saved settings carried over, not a symbolic link, not another configuration), refusal of an archive of another version
- Generated files (35 checks): the systemd unit (`systemd-analyze verify` reports nothing), the logrotate rule (the one log, no wildcard), the final message and the warning about a saved thinking level with the names of the selected quantization, `install.conf` (written and read back, with the GPUs), and the order of the steps of the installation
- More of the settings and the files (96 checks): the question about picture input (what it says, Enter, yes and no, an invalid answer asked again, not asked when given by option or environment or without a terminal, the saved answer as the default); invalid values stop the installer (a context size outside the four choices, `--thinking auto`, `0` and `101`, `--drafting off`, `--parallel 0` and `9`, equal ports, a system directory or a relative path as destdir, an unknown interface, `root` as the user); the warning about a thinking level saved in the settings of the web page, against a small server answering `GET /settings` (nothing saved, the same level, also as `medium` for `high` or `xhigh` for `max`, another level, a number given with `--thinking`, no answer or 401: a notice that it was not checked); `maya.env` (mode 0640; the key kept on a re-run; a new key when its line was deleted; no `nginx-key.conf` written, and one left behind removed); the hints after `--uninstall`; the notice before the start while `plamo-3-translate-llama.service` is still starting
- The handling of `glm-maya.service` and `qwen-strata.service` in the summary and before Maya's setup (unchanged; 7 checks with a stand-in for `systemctl`)
- The use of several GPUs (2027-01-01, 74 checks, with the stand-in for Maya made to treat `--tp` and `MAYA_DS4_TP_GGUF_UNEVEN` as Maya's setup and tuning do): the option, the environment variable, `install.conf`, an invalid value; the question (asked only with two or more GPUs selected and when not given; Enter takes the layer split; an invalid answer stops); the summary; `MAYA_DS4_TP_GGUF_UNEVEN=1` or `0` given to Maya's setup and checked in the configuration; `--tp 2` or `--tp 1` written after the setup, also when Maya's setup kept the width of the configuration before; the tuning's measurements shown for each grouping with the one kept, the tuning taking the layer split when it answers faster, the warning when the grouping kept reads a long prompt much slower, and the choice applied again at the next run; `--no-calibrate`; three GPUs; one GPU (nothing set, nothing shown)
- The nginx site in a private nginx in front of a small server that enforces the key as Maya does and treats paths as Maya does (1277 checks): every path the page and agents use and the management paths are refused without a key, with a placeholder key in either header and when sent as the page sends them, and answered with the real key (as `Authorization: Bearer` and as `x-api-key`), with the path, the query string and the client's own headers passed on unchanged and no key added anywhere; a change of the port is refused with `POST`, `PUT`, `DELETE` and `PATCH`, with and without the key, in every spelling tried (slashes at the end, doubled slashes, `.` and `..`, encoded characters, a query string) and never reaches the server, while reading the port with the key works; the site file has neither the key nor an `include`
- The installer's own tests at the end (`smoke_test`) against that server through that nginx (20 checks): all of them pass, among them that the port change is refused, with a request that Maya itself would refuse too if it got through; they stop the installer when the server reports another context size and when the site lets a change of the port through
- The offer to delete other quantizations: only their own folders in the two folders of the model, never `dspark/`, `vision/`, `Engram-Q6_K/`, `refusal-directions/` or a folder the installer does not offer, not a folder that a symbolic link points into, and not when the installer does not run interactively

Still to be done on real hardware:

- `apt-get install --no-install-recommends cuda-toolkit-13` on a machine that has no CUDA toolkit yet provides `nvcc` (the installer stops after apt if it finds none; the test machine may have had the package from glm-maya-installer-for-resolute already)
- ufw: the question, the rules that are added and removed
- The GPUs selected by PCI address are the ones Maya loads (compare the memory in use per GPU in `nvidia-smi`); a selection of one GPU of two
- `--no-vision` (the service ran with it): how much RAM and GPU memory it leaves free, and on a new installation that Maya's setup downloads no vision tower
- `--multi-gpu tp` on other machines (see above for the one it was run on), a case in which the tuning takes the layer split, the installer's own lines about the groupings (`installer.calibration.tp_sweep` as it reads it) and its warning, and that a re-run that changes the choice back changes the configuration
- That the files are where the installer expects them for the offer to delete (`models/DeepSeek-V4.1-Flash-1214-Maya-GGUF/Maya-S`, and `models/DeepSeek-V4.1-Flash-1214-GGUF/<name>` for Unsloth's)
- The tuning on one GPU: the time it takes (with two GPUs Maya announced 18 to 50 minutes), what it writes (`--tp` and `--cpu-threads` in the configuration, `installer.calibration` with `date` and `tok_s`, `calibration.json` in `<destdir>/.config/project-maya/`), that a run with `--no-calibrate` keeps the result, and what Maya does with 1 to 1.5 GiB of GPU memory in use (it should tune and say so) and with more (it should skip, and the installer warn)
- One of Unsloth's quantizations (`UD-Q4_K_XL` or `UD-Q8_K_XL`): Maya's setup takes it by its setup id, leaves out Unsloth's own table file and uses Maya's tables
- The refusal direction: whether Maya's repository has the file for this model, that the configuration then has `"ablate"` and `--ablate ... --ablate-default off`, that answers are unchanged without `"ablate": true`, and that the installer's rewriting of `reasoning_effort` leaves it in place
- The service starts with the other three context sizes, in particular 786432 (768K), which is not one of Maya's own, and `/v1/models` reports it
- `MAYA_API_KEY`, `MAYA_MODEL_MANAGEMENT=0` and `MAYA_UPDATE_CHECK=0` from the unit's `EnvironmentFile` are what the server enforces; with the key, the Models page cannot delete the installed model, as read in the source (see [Engine](#engine))
- Each `--thinking` value is accepted at start (Maya stops the start for a value it does not take), and a number such as `42` works
- A thinking level saved in the settings of the web page is written to `maya-<name>.shared-settings.json`, is reported by `GET /settings` (`defaults.reasoning_effort`) and makes the installer warn at the end of a re-run; after clearing it in the page the warning is gone
- `--drafting measure`: after a measurement the configuration has `installer.speed_calibration.kept` (`dspark` or `none`) and the installer reports the result; with more than 1.5 GiB of a GPU's memory in use the installer warns before Maya's setup and stops after it, and the configuration then runs without the drafter (first installation) or as before (re-run)
- A re-run with another quantization (the configuration of the first one is removed, the service starts the new one), and `--uninstall` with a fresh installation after it
- Whether Maya downloads its Q6_K n-gram tables again after a change of the quantization (between two of Project Maya's quantizations, between two of Unsloth's, and across), and that the folders the installer offers to delete are the right ones and can be deleted without breaking the installed quantization
- `logrotate -d /etc/logrotate.d/deepseek-maya`
- Through nginx: the web chat on a smartphone, and the token usage in the page's settings (`GET /api/usage`); replies from `/v1/chat/completions` and `/v1/messages` to a coding agent that was given the key, and 401 for both with a placeholder key; the Port field of the page's settings answers with an error (403) and Maya stays on its port; Maya treats no other spelling of a path as `/api/port` than the ones nginx refuses
- A web chat and a coding agent taking turns reuse their kept conversations
- `systemctl stop` and `restart` timings
- With glm-maya-installer-for-resolute and qwen-strata-installer-for-resolute installed: installing any one of the three stops and disables the other two, `systemctl start` of one stops the one that is running, and only the enabled one starts at boot
- Side by side with plamo-3-translate-installer-for-resolute, each on its own GPU, and after a reboot Maya started only when the llama-server of plamo-3-translate has loaded its model (`systemd-analyze critical-chain deepseek-maya.service`, journal timestamps)
- Speed measured with Maya's own tools (`maya.sh --bench`, `tools/agent_bench.py`), at the other context sizes, with and without the tuning, and whether `--drafting measure` keeps the drafter and what it gains
