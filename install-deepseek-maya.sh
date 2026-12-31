#!/bin/bash
# DeepSeek-V4.1-Flash-1214 + Project Maya installer for Ubuntu 26.04 LTS (Resolute Raccoon), x86_64,
# Server or Desktop.
#
#   bash install-deepseek-maya.sh [options]     install or update in place
#   bash install-deepseek-maya.sh --uninstall   uninstall
#
# Compiling the engine, downloading the model and writing the engine configuration are left
# to Maya's own setup (maya.sh).  This installer adds the CUDA toolkit and the other apt
# packages, the service user, the systemd unit, the nginx site, ufw rules, the selection of
# GPUs and network interfaces, and uninstall.
#
# See README.md or --help for the options.

set -euo pipefail
umask 022

readonly DSMAYAINS_APP_NAME="deepseek-maya"
readonly DSMAYAINS_CONF_DIR="/etc/$DSMAYAINS_APP_NAME"
readonly DSMAYAINS_CONF_FILE="$DSMAYAINS_CONF_DIR/install.conf"
readonly DSMAYAINS_ENV_FILE="$DSMAYAINS_CONF_DIR/maya.env"
readonly DSMAYAINS_UNIT="$DSMAYAINS_APP_NAME.service"
readonly DSMAYAINS_UNIT_DIR="/etc/systemd/system"
readonly DSMAYAINS_NGINX_SITE="/etc/nginx/sites-available/$DSMAYAINS_APP_NAME"
readonly DSMAYAINS_NGINX_LINK="/etc/nginx/sites-enabled/$DSMAYAINS_APP_NAME"
readonly DSMAYAINS_LOGROTATE_FILE="/etc/logrotate.d/$DSMAYAINS_APP_NAME"
readonly DSMAYAINS_MARKER=".$DSMAYAINS_APP_NAME-installation"

# Project Maya release (pinned).  The archive of the tag is downloaded with curl; it is not
# verified with a checksum (GitHub does not guarantee that generated archives stay
# byte-identical).  Everything else is downloaded and verified by Maya's setup.
readonly DSMAYAINS_MAYA_VERSION="1.2.48"
readonly DSMAYAINS_MAYA_URL="https://github.com/mw00/project-maya/archive/refs/tags/v$DSMAYAINS_MAYA_VERSION.tar.gz"
# The model as it is shown, and the name Maya's server gives it (/v1/models).  Maya's --model
# takes the setup id of a quantization, and the configuration and the folders are named
# after the quantization: see DSMAYAINS_QUANT.
readonly DSMAYAINS_MODEL="DeepSeek-V4.1-Flash-1214"
readonly DSMAYAINS_MODEL_NAME="deepseek-v4.1-flash-1214"
# Maya requires NVIDIA driver 580 or later when the engine is built with CUDA 13, and
# CUDA 13 cannot compile for a compute capability below 7.5 (RTX 20 series).
readonly DSMAYAINS_NVIDIA_MIN_DRIVER="580"
readonly DSMAYAINS_MIN_COMPUTE_CAP="7.5"
# Maya's speed calibration (--drafting measure) and its tuning (--calibrate) do nothing
# when one of the GPUs has more than this much memory (MiB) in use: more than a display
# takes, by Maya's reckoning (maya.py, DISPLAY_MIB).
readonly DSMAYAINS_GPU_BUSY_MIB=1536
# Maya splits the layers of the model across this many GPUs at most (--gpus).
readonly DSMAYAINS_MAX_GPUS=16
# The default selection leaves out a GPU with less than this share (percent) of the memory
# of the largest usable GPU, as Maya's own setup does: such a card gets whole layers of the
# split like the others and runs out of memory.
readonly DSMAYAINS_SMALL_GPU_PERCENT=25
# The units of glm-maya-installer-for-resolute and qwen-strata-installer-for-resolute:
# never run together with this service.
readonly DSMAYAINS_EXCLUSIVE_UNITS="glm-maya.service qwen-strata.service"
# The units of plamo-3-translate-installer-for-resolute: this service is started after them.
readonly DSMAYAINS_PLAMO_UNITS="plamo-3-translate-llama.service plamo-3-translate-uwsgi.service"

readonly DSMAYAINS_BASE_PACKAGES="cuda-toolkit-13 build-essential python3 python3-venv nginx-full curl ca-certificates tar pciutils"

# Quantizations: "<Maya's setup id (--model); with "maya-" before it, the name of the
# configuration> <Maya's key (installer.ds4_quant in the configuration)> <folder under
# models/> <provider> <download, GB> <GPU memory + RAM for the whole model, GB>".
# These are the GGUF files of the model that Maya's own setup lists.  Figures from Maya
# 1.2.48 (tools/ds4/download_1214.json): the download includes the DSpark drafter (4.3 GB)
# and the vision tower (1 GB).  Unsloth's files are used with Maya's Q6_K n-gram (Engram)
# tables (161 GB, included in the download) in place of their own table file, which is not
# downloaded.
declare -A DSMAYAINS_QUANT=(
  [Maya-XS]="deepseek-1214-maya-xs 1214-maya-xs DeepSeek-V4.1-Flash-1214-Maya-GGUF/Maya-XS Project-Maya 283 121"
  [Maya-S]="deepseek-1214-maya-s 1214-maya-s DeepSeek-V4.1-Flash-1214-Maya-GGUF/Maya-S Project-Maya 316 154"
  [Maya-M]="deepseek-1214-maya-m 1214-maya-m DeepSeek-V4.1-Flash-1214-Maya-GGUF/Maya-M Project-Maya 338 177"
  [UD-Q4_K_XL]="deepseek-1214-ud-q4_k_xl 1214-gguf-q4 DeepSeek-V4.1-Flash-1214-GGUF/UD-Q4_K_XL Unsloth 465 298"
  [UD-Q8_K_XL]="deepseek-1214-ud-q8_k_xl 1214-gguf-q8 DeepSeek-V4.1-Flash-1214-GGUF/UD-Q8_K_XL Unsloth 472 306"
)
readonly DSMAYAINS_QUANTS="Maya-XS Maya-S Maya-M UD-Q4_K_XL UD-Q8_K_XL"
# Disk space needed besides the downloads: pack, kept conversations, llama.cpp source, build
# and .venv (bytes).
readonly DSMAYAINS_EXTRA_DISK=$((20 * 1000 * 1000 * 1000))
# RAM (GiB) below which Maya is not expected to work (the minimum Maya names).
readonly DSMAYAINS_MIN_RAM_GB=32
# Context sizes offered (256K, 512K, 768K, 1M).  768K is not one of Maya's own choices.
readonly DSMAYAINS_CTX_SIZES="262144 524288 786432 1048576"
readonly DSMAYAINS_THINKING_LEVELS="none low medium high xhigh max"
readonly DSMAYAINS_DRAFTING_MODES="skip measure on"
# How several GPUs share the model: split = layer split (each GPU runs layers of its own;
# the default, as Maya's own setup writes it for these files), tp = tensor parallel (GPUs
# of one kind split each layer between them, in pairs).
readonly DSMAYAINS_MULTI_GPU_MODES="tp split"
# The size of a tensor-parallel group the installer writes (Maya's --tp): pairs, as Maya's
# own setup writes for the files it runs tensor parallel by itself.  Maya's tuning tries the
# other sizes.
readonly DSMAYAINS_TP_WIDTH=2
# Seconds to wait for the service to load the model.
readonly DSMAYAINS_HEALTH_TIMEOUT=3600

# Settings: KEY -> default.  Values come from options > environment > install.conf > default.
# GPU: empty or "auto" = the default GPUs, "all" = every usable GPU (see validate_gpus).
readonly DSMAYAINS_KEYS="DESTDIR USER QUANT GPU MULTI_GPU CTX_SIZE THINKING DRAFTING WEB_PORT MAYA_PORT INTERFACES PARALLEL VISION"
declare -A DSMAYAINS_DEFAULT=(
  [DESTDIR]=/opt/deepseek-maya [USER]=dsmaya [QUANT]=Maya-S [GPU]="" [MULTI_GPU]=split [CTX_SIZE]=524288
  [THINKING]=high [DRAFTING]=skip [WEB_PORT]=58080 [MAYA_PORT]=58081 [INTERFACES]=all
  [PARALLEL]=1 [VISION]=yes
)
declare -A DSMAYAINS_ARG=() DSMAYAINS_VAL=() DSMAYAINS_SAVED=() DSMAYAINS_FROM_USER=()
DSMAYAINS_ACTION=install
DSMAYAINS_ASSUME_YES=no
DSMAYAINS_OPEN_PORTS=""   # yes/no: open the port in ufw; empty: ask when ufw is active
DSMAYAINS_CALIBRATE=""    # yes/no: Maya's tuning in this run; empty: yes.  Never saved.
DSMAYAINS_INTERACTIVE=no
[[ -t 0 ]] && DSMAYAINS_INTERACTIVE=yes
DSMAYAINS_UFW_RULES=""    # ufw rules added by the installer: PORT (any interface) or PORT@INTERFACE
DSMAYAINS_API_KEY=""
DSMAYAINS_TMP=""
DSMAYAINS_MODEL_ID=""
DSMAYAINS_N_CTX=""

# ---------------------------------------------------------------- utilities

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()   { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: bash $(basename "$0") [options]

Installs $DSMAYAINS_MODEL with the Project Maya $DSMAYAINS_MAYA_VERSION inference engine as a
systemd service behind nginx (web chat page and OpenAI/Anthropic-compatible API).
Values that are not given are asked interactively; when standard input is
not a terminal, defaults are used.  Re-running updates the installation.
The web chat page and coding agents always need the API key, which is
generated at the first installation and shown at the end.

Options asked interactively when not given (environment variable in brackets):
  --destdir DIR            install directory and home of the service user
                           [DSMAYA_DESTDIR] (default ${DSMAYAINS_DEFAULT[DESTDIR]})
  --user NAME              service user [DSMAYA_USER] (default ${DSMAYAINS_DEFAULT[USER]})
  --quant TYPE             Maya-XS, Maya-S, Maya-M (Project Maya), UD-Q4_K_XL or
                           UD-Q8_K_XL (Unsloth) [DSMAYA_QUANT] (default ${DSMAYAINS_DEFAULT[QUANT]})
  --gpu PCI[,PCI...]|auto|all
                           the GPUs used by Maya, by PCI address such as
                           0000:03:00.0; several GPUs share the layers of the
                           model [DSMAYA_GPU] (default, and auto: every usable
                           NVIDIA GPU but those with less than a quarter of the
                           memory of the largest one; all: those too; asked when
                           two or more GPUs are usable)
  --multi-gpu split|tp     how two or more GPUs share the model: split = layer
                           split (each GPU runs layers of its own, as Maya sets
                           these files up), tp = tensor parallel (GPUs of one kind
                           split each layer between them, in pairs; it can answer
                           faster, but on some machines it reads long prompts much
                           slower; with it Maya's tuning measures both and keeps
                           the faster) [DSMAYA_MULTI_GPU] (default ${DSMAYAINS_DEFAULT[MULTI_GPU]}; asked
                           when two or more GPUs are selected)
  --ctx-size N             maximum context in tokens: 262144 (256K), 524288 (512K),
                           786432 (768K; not tested by the Maya project) or
                           1048576 (1M) [DSMAYA_CTX_SIZE] (default ${DSMAYAINS_DEFAULT[CTX_SIZE]})
  --thinking LEVEL         thinking level of requests that name none: none, low,
                           medium, high, xhigh, max, or DeepSeek's effort 1-100
                           [DSMAYA_THINKING] (default ${DSMAYAINS_DEFAULT[THINKING]})
  --drafting skip|measure|on
                           DeepSeek's DSpark drafter: skip = not used, nothing is
                           measured; measure = Maya measures it (10 to 30 minutes;
                           the GPUs must be free) and keeps it only if it is
                           faster; on = used without measuring
                           [DSMAYA_DRAFTING] (default ${DSMAYAINS_DEFAULT[DRAFTING]})
  --vision                 picture input: download the model's vision tower (1 GB),
                           which the engine keeps in RAM (about 1 GB) while it runs
  --no-vision              text only: neither the download nor that RAM
                           [DSMAYA_VISION=yes|no] (default ${DSMAYAINS_DEFAULT[VISION]})
  --web-port PORT          web server (nginx) port [DSMAYA_WEB_PORT] (default ${DSMAYAINS_DEFAULT[WEB_PORT]})
  --interfaces all|IF[,IF...]
                           network interfaces on which the web server accepts
                           connections from other hosts [DSMAYA_INTERFACES] (default
                           all; asked when two or more interfaces have addresses);
                           127.0.0.1 always works
  --open-ports             open the web server port in ufw when ufw is active
  --no-open-ports          do not open ports in ufw [DSMAYA_OPEN_PORTS=yes|no]
                           (default: ask when ufw is active)

Options that are never asked:
  --parallel N             requests answered at once, 1-8; each keeps a whole
                           context in GPU memory [DSMAYA_PARALLEL] (default ${DSMAYAINS_DEFAULT[PARALLEL]})
  --calibrate              let Maya tune the engine for this machine in this run:
                           it starts the model several times (12 to 40 minutes on
                           one GPU by Maya's estimate, more on several; needs the
                           GPUs free) (default)
  --no-calibrate           do not: Maya uses the result of an earlier tuning of
                           the same machine and settings, if it has one
                           [DSMAYA_CALIBRATE=yes|no]
                           Not remembered: every run tunes unless it is given.
  --maya-port PORT         port of Maya on 127.0.0.1 [DSMAYA_MAYA_PORT] (default ${DSMAYAINS_DEFAULT[MAYA_PORT]})

Actions:
  --yes                    answer yes to warnings, opening ufw ports and uninstalling
  --uninstall              uninstall
  -h, --help               show this help
EOF
}

yesno() {  # normalize yes/no; prints "yes", "no" or nothing
  case "${1,,}" in
    y|yes|true|1|on) echo yes ;;
    n|no|false|0|off) echo no ;;
  esac
}

trim() {  # print $1 without leading and trailing whitespace
  local DSMAYAINS_s=$1
  DSMAYAINS_s="${DSMAYAINS_s#"${DSMAYAINS_s%%[![:space:]]*}"}"
  DSMAYAINS_s="${DSMAYAINS_s%"${DSMAYAINS_s##*[![:space:]]}"}"
  printf '%s' "$DSMAYAINS_s"
}

# ask_yn "question" y|n -> returns 0 for yes.  Invalid input is asked again.
ask_yn() {
  local DSMAYAINS_answer DSMAYAINS_hint="[y/N]"
  [[ $2 != y ]] || DSMAYAINS_hint="[Y/n]"
  while :; do
    read -r -p "$1 $DSMAYAINS_hint " DSMAYAINS_answer || die "no input"
    DSMAYAINS_answer=$(trim "$DSMAYAINS_answer")
    [[ -n $DSMAYAINS_answer ]] || DSMAYAINS_answer=$2
    case $(yesno "$DSMAYAINS_answer") in
      yes) return 0 ;;
      no) return 1 ;;
    esac
    warn "answer yes or no"
  done
}

# confirm "question" -> returns 0 for yes.  --yes answers yes; non-interactive answers no.
confirm() {
  [[ $DSMAYAINS_ASSUME_YES == yes ]] && return 0
  [[ $DSMAYAINS_INTERACTIVE == yes ]] || return 1
  ask_yn "$1" n
}

# Warn about a problem and ask whether to continue.
warn_continue() {
  warn "$1"
  confirm "Continue anyway?" || die "aborted (use --yes to continue despite warnings)"
}

ask_bool() {  # ask_bool KEY "question" [extra help]: sets VAL[KEY] to yes/no unless given by option/env
  local DSMAYAINS_key=$1 DSMAYAINS_default=n
  [[ -n ${DSMAYAINS_FROM_USER[$DSMAYAINS_key]:-} || $DSMAYAINS_INTERACTIVE != yes ]] && return 0
  [[ -z ${3:-} ]] || printf '%s\n' "$3"
  [[ ${DSMAYAINS_VAL[$DSMAYAINS_key]} != yes ]] || DSMAYAINS_default=y
  if ask_yn "$2" "$DSMAYAINS_default"; then
    DSMAYAINS_VAL[$DSMAYAINS_key]=yes
  else
    DSMAYAINS_VAL[$DSMAYAINS_key]=no
  fi
}

ask() {  # ask KEY "prompt" [extra help]: sets VAL[KEY] unless given by option/env
  local DSMAYAINS_key=$1 DSMAYAINS_prompt=$2 DSMAYAINS_answer
  [[ -n ${DSMAYAINS_FROM_USER[$DSMAYAINS_key]:-} || $DSMAYAINS_INTERACTIVE != yes ]] && return 0
  [[ -n ${3:-} ]] && printf '%s\n' "$3"
  read -r -p "$DSMAYAINS_prompt [${DSMAYAINS_VAL[$DSMAYAINS_key]}]: " DSMAYAINS_answer || die "no input"
  DSMAYAINS_answer=$(trim "$DSMAYAINS_answer")
  [[ -n $DSMAYAINS_answer ]] && DSMAYAINS_VAL[$DSMAYAINS_key]=$DSMAYAINS_answer
  return 0
}

human() { numfmt --to=iec --suffix=B "$1"; }

service_exists() { [[ -f $DSMAYAINS_UNIT_DIR/$1 ]]; }

# version_ge A B: is version A >= B (dotted numbers)?
version_ge() { [[ $(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1) == "$2" ]]; }

# quant_field N [QUANT]: field N (1 Maya's setup id, 2 Maya's key, 3 folder under models/,
# 4 provider, 5 download in GB, 6 memory for the whole model in GB) of a quantization
# (default: the selected one).
quant_field() {
  local DSMAYAINS_fields
  read -r -a DSMAYAINS_fields <<<"${DSMAYAINS_QUANT[${2:-${DSMAYAINS_VAL[QUANT]}}]}"
  echo "${DSMAYAINS_fields[$(($1 - 1))]}"
}

# maya_name [QUANT]: the name Maya gives the files of a quantization in its tree: "maya-"
# and its setup id (maya.py, ds4_config_path), e.g. maya-deepseek-1214-maya-s.
maya_name() { echo "maya-$(quant_field 1 "${1:-}")"; }

# ctx_label N: "512K" for 524288.
ctx_label() {
  if (($1 == 1048576)); then echo "1M"; else echo "$(($1 / 1024))K"; fi
}

# json_get FILE KEY...: print the value at a path of a JSON file ("-": standard input; a
# number is an index into a list); prints nothing when it is not there.  true and false are
# printed in lower case.
json_get() {
  python3 -I -c '
import json, sys
try:
    v = json.load(sys.stdin if sys.argv[1] == "-" else open(sys.argv[1], encoding="utf-8"))
    for k in sys.argv[2:]:
        v = v[int(k)] if isinstance(v, list) else v[k]
except Exception:
    sys.exit(0)
if isinstance(v, bool):
    v = "true" if v else "false"
print(json.dumps(v) if isinstance(v, (dict, list)) else v)
' "$@" 2>/dev/null || true
}

# config_arg FILE FLAG: print the value that follows FLAG in the engine arguments ("args")
# of a configuration of Maya; prints nothing when it is not there.
config_arg() {
  python3 -I -c '
import json, sys
try:
    a = json.load(open(sys.argv[1], encoding="utf-8"))["args"]
    print(a[a.index(sys.argv[2]) + 1])
except Exception:
    sys.exit(0)
' "$@" 2>/dev/null || true
}

cleanup_tmp() {
  [[ -z $DSMAYAINS_TMP ]] || rm -rf "$DSMAYAINS_TMP"
}

# ------------------------------------------------------------------ options

parse_args() {
  local DSMAYAINS_opt DSMAYAINS_key
  while (($#)); do
    DSMAYAINS_opt=$1
    case $DSMAYAINS_opt in
      --destdir|--user|--quant|--gpu|--multi-gpu|--ctx-size|--thinking|--drafting|--web-port|--maya-port|--interfaces|--parallel)
        (($# >= 2)) || die "$DSMAYAINS_opt requires a value"
        DSMAYAINS_key=${DSMAYAINS_opt#--}; DSMAYAINS_key=${DSMAYAINS_key//-/_}; DSMAYAINS_key=${DSMAYAINS_key^^}
        DSMAYAINS_ARG[$DSMAYAINS_key]=$2; shift 2 ;;
      --destdir=*|--user=*|--quant=*|--gpu=*|--multi-gpu=*|--ctx-size=*|--thinking=*|--drafting=*|--web-port=*|--maya-port=*|--interfaces=*|--parallel=*)
        DSMAYAINS_key=${DSMAYAINS_opt%%=*}; DSMAYAINS_key=${DSMAYAINS_key#--}; DSMAYAINS_key=${DSMAYAINS_key//-/_}; DSMAYAINS_key=${DSMAYAINS_key^^}
        DSMAYAINS_ARG[$DSMAYAINS_key]=${DSMAYAINS_opt#*=}; shift ;;
      --vision) DSMAYAINS_ARG[VISION]=yes; shift ;;
      --no-vision) DSMAYAINS_ARG[VISION]=no; shift ;;
      --calibrate) DSMAYAINS_CALIBRATE=yes; shift ;;
      --no-calibrate) DSMAYAINS_CALIBRATE=no; shift ;;
      --open-ports) DSMAYAINS_OPEN_PORTS=yes; shift ;;
      --no-open-ports) DSMAYAINS_OPEN_PORTS=no; shift ;;
      --yes|-y) DSMAYAINS_ASSUME_YES=yes; shift ;;
      --uninstall) DSMAYAINS_ACTION=uninstall; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $DSMAYAINS_opt" ;;
    esac
  done
}

# install.conf is parsed, never sourced.
load_saved_config() {
  local DSMAYAINS_line DSMAYAINS_key DSMAYAINS_value
  [[ -f $DSMAYAINS_CONF_FILE ]] || return 0
  while IFS= read -r DSMAYAINS_line || [[ -n $DSMAYAINS_line ]]; do
    [[ $DSMAYAINS_line =~ ^([A-Z_]+)=(.*)$ ]] || continue
    DSMAYAINS_key=${BASH_REMATCH[1]}; DSMAYAINS_value=${BASH_REMATCH[2]}
    DSMAYAINS_value=${DSMAYAINS_value#\'}; DSMAYAINS_value=${DSMAYAINS_value%\'}
    DSMAYAINS_SAVED[$DSMAYAINS_key]=$DSMAYAINS_value
  done < "$DSMAYAINS_CONF_FILE"
}

# Merge options > environment > install.conf > default into VAL.
resolve_values() {
  local DSMAYAINS_key DSMAYAINS_env DSMAYAINS_b
  for DSMAYAINS_key in $DSMAYAINS_KEYS; do
    DSMAYAINS_env="DSMAYA_$DSMAYAINS_key"
    if [[ -n ${DSMAYAINS_ARG[$DSMAYAINS_key]:-} ]]; then
      DSMAYAINS_VAL[$DSMAYAINS_key]=${DSMAYAINS_ARG[$DSMAYAINS_key]}; DSMAYAINS_FROM_USER[$DSMAYAINS_key]=1
    elif [[ -n ${!DSMAYAINS_env:-} ]]; then
      DSMAYAINS_VAL[$DSMAYAINS_key]=${!DSMAYAINS_env}; DSMAYAINS_FROM_USER[$DSMAYAINS_key]=1
    elif [[ -n ${DSMAYAINS_SAVED[$DSMAYAINS_key]:-} ]]; then
      DSMAYAINS_VAL[$DSMAYAINS_key]=${DSMAYAINS_SAVED[$DSMAYAINS_key]}
    else
      DSMAYAINS_VAL[$DSMAYAINS_key]=${DSMAYAINS_DEFAULT[$DSMAYAINS_key]}
    fi
  done
  if [[ -z $DSMAYAINS_OPEN_PORTS && -n ${DSMAYA_OPEN_PORTS:-} ]]; then
    DSMAYAINS_OPEN_PORTS=$(yesno "$DSMAYA_OPEN_PORTS")
    [[ -n $DSMAYAINS_OPEN_PORTS ]] || die "invalid value for DSMAYA_OPEN_PORTS: $DSMAYA_OPEN_PORTS (use yes or no)"
  fi
  # --calibrate is for this run only: it is not among the keys saved in install.conf.
  if [[ -z $DSMAYAINS_CALIBRATE && -n ${DSMAYA_CALIBRATE:-} ]]; then
    DSMAYAINS_CALIBRATE=$(yesno "$DSMAYA_CALIBRATE")
    [[ -n $DSMAYAINS_CALIBRATE ]] || die "invalid value for DSMAYA_CALIBRATE: $DSMAYA_CALIBRATE (use yes or no)"
  fi
  [[ -n $DSMAYAINS_CALIBRATE ]] || DSMAYAINS_CALIBRATE=yes
  DSMAYAINS_b=$(yesno "${DSMAYAINS_VAL[VISION]}")
  [[ -n $DSMAYAINS_b ]] || die "invalid value for DSMAYA_VISION: ${DSMAYAINS_VAL[VISION]} (use yes or no)"
  DSMAYAINS_VAL[VISION]=$DSMAYAINS_b
  return 0
}

# ------------------------------------------------------------- GPU selection
#
# The model runs on one NVIDIA GPU, or with its layers split across several.  Usable are the
# NVIDIA GPUs that answer to nvidia-smi and that CUDA 13 can compile for (compute capability
# DSMAYAINS_MIN_COMPUTE_CAP or higher).  By default all of them are used; any of them can be
# selected.  GPUs are selected by PCI address (stable across reboots) and converted to the
# nvidia-smi indexes, which is what Maya's --gpu and --gpus take, when Maya's setup is run.

# Print the makers of display controllers (nvidia, amd, intel) found on PCI.
gpu_vendors() {
  local DSMAYAINS_dev DSMAYAINS_class DSMAYAINS_vendor
  for DSMAYAINS_dev in /sys/bus/pci/devices/*; do
    [[ -r $DSMAYAINS_dev/class && -r $DSMAYAINS_dev/vendor ]] || continue
    DSMAYAINS_class=$(<"$DSMAYAINS_dev/class"); DSMAYAINS_vendor=$(<"$DSMAYAINS_dev/vendor")
    [[ $DSMAYAINS_class == 0x03* ]] || continue
    case $DSMAYAINS_vendor in
      0x10de) echo nvidia ;;
      0x1002) echo amd ;;
      0x8086) echo intel ;;
    esac
  done | sort -u
}

# normalize_pci ADDRESS: print a PCI address as dddd:bb:dd.f (lower case), or nothing if invalid.
normalize_pci() {
  local DSMAYAINS_a=${1,,}
  [[ $DSMAYAINS_a =~ ^[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$ ]] && DSMAYAINS_a="0000:$DSMAYAINS_a"
  [[ $DSMAYAINS_a =~ ^([0-9a-f]{4,8}):([0-9a-f]{2}:[0-9a-f]{2}\.[0-7])$ ]] || return 0
  printf '%04x:%s\n' "$((16#${BASH_REMATCH[1]}))" "${BASH_REMATCH[2]}"
}

# Print "index<TAB>PCI address" for each NVIDIA GPU that answers to nvidia-smi.
nvidia_devices() {
  local DSMAYAINS_out DSMAYAINS_idx DSMAYAINS_bus
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  DSMAYAINS_out=$(nvidia-smi --query-gpu=index,pci.bus_id --format=csv,noheader 2>/dev/null) || return 0
  while IFS=, read -r DSMAYAINS_idx DSMAYAINS_bus; do
    DSMAYAINS_idx=$(trim "$DSMAYAINS_idx"); DSMAYAINS_bus=$(normalize_pci "$(trim "$DSMAYAINS_bus")")
    [[ $DSMAYAINS_idx =~ ^[0-9]+$ && -n $DSMAYAINS_bus ]] && printf '%s\t%s\n' "$DSMAYAINS_idx" "$DSMAYAINS_bus"
  done <<<"$DSMAYAINS_out"
  return 0
}

# Print "PCI address<TAB>compute capability" (e.g. 8.6) for each NVIDIA GPU whose compute
# capability nvidia-smi reports.
gpu_caps() {
  local DSMAYAINS_out DSMAYAINS_pci DSMAYAINS_cap
  DSMAYAINS_out=$(nvidia-smi --query-gpu=pci.bus_id,compute_cap --format=csv,noheader 2>/dev/null) || return 0
  while IFS=, read -r DSMAYAINS_pci DSMAYAINS_cap; do
    DSMAYAINS_pci=$(normalize_pci "$(trim "$DSMAYAINS_pci")"); DSMAYAINS_cap=$(trim "$DSMAYAINS_cap")
    [[ -n $DSMAYAINS_pci && $DSMAYAINS_cap =~ ^[0-9]+\.[0-9]+$ ]] && printf '%s\t%s\n' "$DSMAYAINS_pci" "$DSMAYAINS_cap"
  done <<<"$DSMAYAINS_out"
  return 0
}

# Print "nvidia<TAB>PCI address<TAB>total MiB<TAB>used MiB<TAB>name<TAB>compute capability"
# for each NVIDIA GPU that answers to nvidia-smi, in the order of nvidia-smi.  The compute
# capability is "-" when nvidia-smi does not report it; no field is empty.
gpu_all() {
  local DSMAYAINS_out DSMAYAINS_caps DSMAYAINS_pci DSMAYAINS_total DSMAYAINS_used DSMAYAINS_name DSMAYAINS_cap
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  DSMAYAINS_out=$(nvidia-smi --query-gpu=pci.bus_id,memory.total,memory.used,name --format=csv,noheader,nounits 2>/dev/null) || DSMAYAINS_out=""
  DSMAYAINS_caps=$(gpu_caps)
  while IFS=, read -r DSMAYAINS_pci DSMAYAINS_total DSMAYAINS_used DSMAYAINS_name; do
    DSMAYAINS_pci=$(normalize_pci "$(trim "$DSMAYAINS_pci")")
    DSMAYAINS_total=$(trim "$DSMAYAINS_total"); DSMAYAINS_used=$(trim "$DSMAYAINS_used")
    [[ -n $DSMAYAINS_pci && $DSMAYAINS_total =~ ^[0-9]+$ ]] || continue
    [[ $DSMAYAINS_used =~ ^[0-9]+$ ]] || DSMAYAINS_used=0
    DSMAYAINS_name=$(trim "$DSMAYAINS_name")
    DSMAYAINS_cap=$(awk -F '\t' -v p="$DSMAYAINS_pci" '$1 == p {print $2; exit}' <<<"$DSMAYAINS_caps")
    printf 'nvidia\t%s\t%s\t%s\t%s\t%s\n' "$DSMAYAINS_pci" "$DSMAYAINS_total" "$DSMAYAINS_used" "${DSMAYAINS_name:-NVIDIA GPU}" "${DSMAYAINS_cap:--}"
  done <<<"$DSMAYAINS_out"
  return 0
}

# Print the lines of gpu_all for the GPUs Maya can use: those CUDA 13 can compile for.  A
# GPU whose compute capability is not reported counts as usable (preflight warns).
gpu_candidates() {
  local DSMAYAINS_line DSMAYAINS_cap
  while IFS= read -r DSMAYAINS_line; do
    [[ -n $DSMAYAINS_line ]] || continue
    DSMAYAINS_cap=${DSMAYAINS_line##*$'\t'}
    [[ $DSMAYAINS_cap == - ]] || version_ge "$DSMAYAINS_cap" "$DSMAYAINS_MIN_COMPUTE_CAP" || continue
    printf '%s\n' "$DSMAYAINS_line"
  done <<<"$(gpu_all)"
  return 0
}

# Print the lines of gpu_all for the NVIDIA GPUs that are too old for CUDA 13.
gpu_too_old() {
  local DSMAYAINS_line DSMAYAINS_cap
  while IFS= read -r DSMAYAINS_line; do
    [[ -n $DSMAYAINS_line ]] || continue
    DSMAYAINS_cap=${DSMAYAINS_line##*$'\t'}
    [[ $DSMAYAINS_cap != - ]] || continue
    version_ge "$DSMAYAINS_cap" "$DSMAYAINS_MIN_COMPUTE_CAP" || printf '%s\n' "$DSMAYAINS_line"
  done <<<"$(gpu_all)"
  return 0
}

# gpu_sorted LINES: candidate lines in the order Maya's own setup gives the GPUs of a split:
# the largest memory first (in whole GB), then the PCI address.  The first GPU leads.
gpu_sorted() {
  [[ -n $1 ]] || return 0
  awk -F '\t' -v OFS='\t' '{print int($3 / 1024 + 0.5), $0}' <<<"$1" \
    | LC_ALL=C sort -t $'\t' -k1,1nr -k3,3 | cut -f2-
}

# gpu_default CANDIDATES: the candidate lines of the default selection, in Maya's order:
# every usable GPU, but not one with less than a quarter of the memory of the largest one,
# and DSMAYAINS_MAX_GPUS at most.
gpu_default() {
  local DSMAYAINS_lines
  [[ -n $1 ]] || return 0
  DSMAYAINS_lines=$(awk -F '\t' -v pct="$DSMAYAINS_SMALL_GPU_PERCENT" '
    { line[++n] = $0; total[n] = $3 + 0; if (total[n] > max) max = total[n] }
    END { for (i = 1; i <= n; i++) if (total[i] * 100 >= max * pct) print line[i] }' <<<"$1")
  gpu_sorted "$DSMAYAINS_lines" | sed -n "1,${DSMAYAINS_MAX_GPUS}p"
}

# gpu_selected CANDIDATES: print the candidate lines of the GPUs in VAL[GPU], in its order.
gpu_selected() {
  local DSMAYAINS_p
  for DSMAYAINS_p in ${DSMAYAINS_VAL[GPU]//,/ }; do
    awk -F '\t' -v p="$DSMAYAINS_p" '$2 == p' <<<"$1"
  done
}

# Stop early when Maya has nothing to run on: it has no CPU-only engine.
require_gpu() {
  local DSMAYAINS_vendors DSMAYAINS_old
  [[ -z $(gpu_candidates) ]] || return 0
  DSMAYAINS_old=$(gpu_too_old | awk -F '\t' '{printf "%s%s (%s, compute capability %s)", (NR > 1 ? ", " : ""), $2, $5, $6}')
  [[ -z $DSMAYAINS_old ]] \
    || die "no NVIDIA GPU of this machine can be used: $DSMAYAINS_old. CUDA 13 cannot compile for a compute capability below $DSMAYAINS_MIN_COMPUTE_CAP; a GPU of the RTX 20 series or newer is needed"
  DSMAYAINS_vendors=$(gpu_vendors | paste -sd, -)
  if [[ $DSMAYAINS_vendors == *nvidia* ]]; then
    die "an NVIDIA GPU was found but nvidia-smi does not work; install the NVIDIA driver $DSMAYAINS_NVIDIA_MIN_DRIVER or later first (e.g. sudo ubuntu-drivers install), reboot and re-run"
  fi
  die "no NVIDIA GPU was found (detected: ${DSMAYAINS_vendors:-none}); this installer needs an NVIDIA GPU of the RTX 20 series or newer"
}

# Check VAL[GPU] (PCI addresses separated by commas, "auto" or "all") or choose the default
# GPUs, and put them in Maya's order.
validate_gpus() {
  local DSMAYAINS_v=${DSMAYAINS_VAL[GPU],,} DSMAYAINS_cands DSMAYAINS_list DSMAYAINS_tok DSMAYAINS_a DSMAYAINS_sel="" DSMAYAINS_lines DSMAYAINS_old DSMAYAINS_set=() DSMAYAINS_from=${DSMAYAINS_FROM_USER[GPU]:-}
  DSMAYAINS_cands=$(gpu_candidates)
  [[ -n $DSMAYAINS_cands ]] || die "no GPU that Maya can use was found"
  DSMAYAINS_list=$(cut -f2 <<<"$DSMAYAINS_cands")
  [[ $DSMAYAINS_v != auto ]] || DSMAYAINS_v=""
  [[ $DSMAYAINS_v != all ]] || DSMAYAINS_v=$(paste -sd, - <<<"$DSMAYAINS_list")
  for DSMAYAINS_tok in ${DSMAYAINS_v//,/ }; do
    DSMAYAINS_a=$(normalize_pci "$DSMAYAINS_tok")
    [[ -n $DSMAYAINS_a ]] || die "invalid PCI address in --gpu: $DSMAYAINS_tok (use e.g. 0000:03:00.0, several separated by commas, or auto or all)"
    if ! grep -qx "$DSMAYAINS_a" <<<"$DSMAYAINS_list"; then
      if [[ -n $DSMAYAINS_from ]]; then
        DSMAYAINS_old=$(gpu_too_old | awk -F '\t' -v p="$DSMAYAINS_a" '$2 == p {printf "%s, compute capability %s", $5, $6}')
        [[ -z $DSMAYAINS_old ]] \
          || die "GPU $DSMAYAINS_a ($DSMAYAINS_old) cannot be used: CUDA 13 cannot compile for a compute capability below $DSMAYAINS_MIN_COMPUTE_CAP (usable: $(paste -sd' ' <<<"$DSMAYAINS_list"))"
        die "GPU $DSMAYAINS_a is not an NVIDIA GPU that answers to nvidia-smi (usable: $(paste -sd' ' <<<"$DSMAYAINS_list"))"
      fi
      warn "the saved GPU selection ($DSMAYAINS_v) does not match this machine; choosing the GPUs again"
      DSMAYAINS_sel=""
      break
    fi
    [[ ",$DSMAYAINS_sel," == *",$DSMAYAINS_a,"* ]] || DSMAYAINS_sel+="${DSMAYAINS_sel:+,}$DSMAYAINS_a"
  done
  if [[ -n $DSMAYAINS_sel ]]; then
    DSMAYAINS_VAL[GPU]=$DSMAYAINS_sel
    DSMAYAINS_lines=$(gpu_selected "$DSMAYAINS_cands")
  else
    DSMAYAINS_lines=$(gpu_default "$DSMAYAINS_cands")
  fi
  DSMAYAINS_VAL[GPU]=$(gpu_sorted "$DSMAYAINS_lines" | cut -f2 | paste -sd, -)
  read -r -a DSMAYAINS_set <<<"${DSMAYAINS_VAL[GPU]//,/ }"
  ((${#DSMAYAINS_set[@]} >= 1)) || die "no GPU that Maya can use was found"
  ((${#DSMAYAINS_set[@]} <= DSMAYAINS_MAX_GPUS)) \
    || die "${#DSMAYAINS_set[@]} GPUs are selected: Maya splits the model across $DSMAYAINS_MAX_GPUS at most; name them with --gpu"
}

# Ask which GPUs to use when two or more are usable: all of them are listed with numbers, and
# the default answer is the numbers of the default selection (or of the installation before).
prompt_gpus() {
  local DSMAYAINS_cands DSMAYAINS_pcis=() DSMAYAINS_pci DSMAYAINS_total DSMAYAINS_used DSMAYAINS_name DSMAYAINS_cap DSMAYAINS_i DSMAYAINS_default="" DSMAYAINS_answer DSMAYAINS_tok DSMAYAINS_sel DSMAYAINS_ok DSMAYAINS_old
  [[ -z ${DSMAYAINS_FROM_USER[GPU]:-} && $DSMAYAINS_INTERACTIVE == yes ]] || return 0
  DSMAYAINS_cands=$(gpu_candidates)
  while IFS=$'\t' read -r _ DSMAYAINS_pci _; do
    [[ -n $DSMAYAINS_pci ]] || continue
    DSMAYAINS_pcis+=("$DSMAYAINS_pci")
  done <<<"$DSMAYAINS_cands"
  ((${#DSMAYAINS_pcis[@]} >= 2)) || return 0
  echo "GPUs that Maya can use (the layers of the model are split across the selected ones):"
  DSMAYAINS_i=0
  while IFS=$'\t' read -r _ DSMAYAINS_pci DSMAYAINS_total DSMAYAINS_used DSMAYAINS_name DSMAYAINS_cap; do
    [[ -n $DSMAYAINS_pci ]] || continue
    DSMAYAINS_i=$((DSMAYAINS_i + 1))
    printf '  %d) %s  %s (%s MiB, %s MiB in use, compute capability %s)\n' "$DSMAYAINS_i" "$DSMAYAINS_pci" "$DSMAYAINS_name" "$DSMAYAINS_total" "$DSMAYAINS_used" "$DSMAYAINS_cap"
  done <<<"$DSMAYAINS_cands"
  DSMAYAINS_old=$(gpu_too_old | awk -F '\t' '{printf "%s%s %s (compute capability %s)", (NR > 1 ? ", " : ""), $2, $5, $6}')
  [[ -z $DSMAYAINS_old ]] || echo "Not usable, too old for CUDA 13: $DSMAYAINS_old"
  for DSMAYAINS_i in "${!DSMAYAINS_pcis[@]}"; do
    [[ ",${DSMAYAINS_VAL[GPU]}," != *",${DSMAYAINS_pcis[$DSMAYAINS_i]},"* ]] || DSMAYAINS_default+="${DSMAYAINS_default:+,}$((DSMAYAINS_i + 1))"
  done
  while :; do
    read -r -p "GPUs to use (numbers such as 1,2, or all) [$DSMAYAINS_default]: " DSMAYAINS_answer || die "no input"
    DSMAYAINS_answer=$(trim "$DSMAYAINS_answer")
    DSMAYAINS_answer=${DSMAYAINS_answer:-$DSMAYAINS_default}
    if [[ ${DSMAYAINS_answer,,} == all ]]; then
      DSMAYAINS_VAL[GPU]=$(IFS=,; echo "${DSMAYAINS_pcis[*]}")
      break
    fi
    DSMAYAINS_sel=""; DSMAYAINS_ok=yes
    for DSMAYAINS_tok in ${DSMAYAINS_answer//,/ }; do
      if [[ $DSMAYAINS_tok =~ ^[0-9]{1,4}$ ]] && ((10#$DSMAYAINS_tok >= 1 && 10#$DSMAYAINS_tok <= ${#DSMAYAINS_pcis[@]})); then
        DSMAYAINS_i=$((10#$DSMAYAINS_tok - 1))
        [[ ",$DSMAYAINS_sel," == *",${DSMAYAINS_pcis[$DSMAYAINS_i]},"* ]] || DSMAYAINS_sel+="${DSMAYAINS_sel:+,}${DSMAYAINS_pcis[$DSMAYAINS_i]}"
      else
        DSMAYAINS_ok=no
      fi
    done
    if [[ $DSMAYAINS_ok == yes && -n $DSMAYAINS_sel ]]; then
      DSMAYAINS_VAL[GPU]=$DSMAYAINS_sel
      break
    fi
    warn "answer all, or numbers between 1 and ${#DSMAYAINS_pcis[@]} separated by commas"
  done
  validate_gpus
}

# Print the selected GPUs, one per line.
gpu_lines() {
  gpu_selected "$(gpu_candidates)" | awk -F '\t' '{printf "%s (%s, %s MiB)\n", $2, $5, $3}'
}

# Print the selected GPUs on one line.
gpu_label() {
  local DSMAYAINS_l
  DSMAYAINS_l=$(gpu_lines | paste -sd'|' -)
  echo "${DSMAYAINS_l//|/ + }"
}

# How many GPUs are selected.
gpu_count() {
  local DSMAYAINS_set=()
  read -r -a DSMAYAINS_set <<<"${DSMAYAINS_VAL[GPU]//,/ }"
  echo "${#DSMAYAINS_set[@]}"
}

# Print the nvidia-smi indexes of the selected GPUs, separated by commas and in the order of
# the selection, as Maya's --gpu (one) and --gpus (several) take them.
gpu_indexes() {
  local DSMAYAINS_devs DSMAYAINS_p DSMAYAINS_id DSMAYAINS_out=""
  DSMAYAINS_devs=$(nvidia_devices)
  for DSMAYAINS_p in ${DSMAYAINS_VAL[GPU]//,/ }; do
    DSMAYAINS_id=$(awk -F '\t' -v p="$DSMAYAINS_p" '$2 == p {print $1; exit}' <<<"$DSMAYAINS_devs")
    [[ -n $DSMAYAINS_id ]] || die "GPU $DSMAYAINS_p was not found among the NVIDIA GPUs; re-run the installer and select the GPUs again"
    DSMAYAINS_out+="${DSMAYAINS_out:+,}$DSMAYAINS_id"
  done
  [[ -n $DSMAYAINS_out ]] || die "no GPU is selected; re-run the installer and select the GPUs again"
  echo "$DSMAYAINS_out"
}

# Print the lowest CUDA compute capability (e.g. 8.6) among the selected GPUs, or nothing
# when nvidia-smi reports it for none of them.
gpu_compute_cap() {
  gpu_selected "$(gpu_candidates)" | cut -f6 | grep -E '^[0-9]+\.[0-9]+$' | sort -V | sed -n '1p' || true
}

# Print the PCI addresses of the selected GPUs whose compute capability is not reported,
# separated by ", ".
gpu_cap_unknown() {
  gpu_selected "$(gpu_candidates)" | awk -F '\t' '$6 == "-" {printf "%s%s", (n++ ? ", " : ""), $2}'
}

# Check VAL[MULTI_GPU] (tp or split, any case).
validate_multi_gpu() {
  DSMAYAINS_VAL[MULTI_GPU]=${DSMAYAINS_VAL[MULTI_GPU],,}
  [[ ${DSMAYAINS_VAL[MULTI_GPU]} =~ ^[a-z]+$ && " $DSMAYAINS_MULTI_GPU_MODES " == *" ${DSMAYAINS_VAL[MULTI_GPU]} "* ]] \
    || die "--multi-gpu must be one of: $DSMAYAINS_MULTI_GPU_MODES (given: ${DSMAYAINS_VAL[MULTI_GPU]})"
}

# Ask how the GPUs share the model when two or more are selected.
prompt_multi_gpu() {
  [[ $(gpu_count) != 1 ]] || return 0
  ask MULTI_GPU "Use of several GPUs (split, tp)" "How the selected GPUs share the model:
  split  layer split: each GPU runs layers of its own (as Maya's own setup arranges these files)
  tp     tensor parallel: GPUs of one kind split each layer between them, in pairs. It can answer faster;
         on some machines it reads long prompts much slower (Maya calls it experimental for these files).
         With tp, Maya's tuning measures both and takes the layer split when that answers clearly faster."
  validate_multi_gpu
}

# How several GPUs share the model, for the summary (nothing to say for one GPU).
multi_gpu_label() {
  if [[ ${DSMAYAINS_VAL[MULTI_GPU]} == tp ]]; then
    echo "tensor parallel (--tp $DSMAYAINS_TP_WIDTH: GPUs of one kind in pairs)"
  else
    echo "layer split (each GPU runs layers of its own)"
  fi
}

# The value of Maya's MAYA_DS4_TP_GGUF_UNEVEN for this installation: 1 lets the experts of
# a GGUF file be split between the GPUs of a tensor-parallel group, which Maya leaves off by
# itself; 0 for the layer split and for one GPU.
tp_uneven() {
  if [[ $(gpu_count) != 1 && ${DSMAYAINS_VAL[MULTI_GPU]} == tp ]]; then echo 1; else echo 0; fi
}

# Print the NVIDIA driver version (the oldest if the GPUs disagree), or nothing.
nvidia_driver_version() {
  local DSMAYAINS_v
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  DSMAYAINS_v=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null) || return 0
  DSMAYAINS_v=$(grep -E '^[0-9]+(\.[0-9]+)*$' <<<"$DSMAYAINS_v" | sort -V | head -n1 || true)
  echo "$DSMAYAINS_v"
}

# ------------------------------------------------------- network interfaces
#
# nginx cannot bind to an interface, so the selected interfaces are turned into their
# current addresses when the configuration is written (re-run the installer if an address
# changes).  127.0.0.1 (and ::1) are always included so that local clients and the test at
# the end keep working.  ufw rules are limited with "in on IF".

# Print "interface<TAB>address address ..." for each interface with a global address
# (container and VM bridges excluded; temporary/deprecated IPv6 addresses skipped).
net_interfaces() {
  local DSMAYAINS_out DSMAYAINS_ifc DSMAYAINS_fam DSMAYAINS_addr DSMAYAINS_rest DSMAYAINS_order=()
  local -A DSMAYAINS_addrs=()
  DSMAYAINS_out=$(ip -o addr show scope global 2>/dev/null || true)
  while read -r _ DSMAYAINS_ifc DSMAYAINS_fam DSMAYAINS_addr DSMAYAINS_rest; do
    [[ -n $DSMAYAINS_ifc && ( $DSMAYAINS_fam == inet || $DSMAYAINS_fam == inet6 ) ]] || continue
    [[ $DSMAYAINS_rest == *temporary* || $DSMAYAINS_rest == *deprecated* || $DSMAYAINS_rest == *tentative* ]] && continue
    DSMAYAINS_ifc=${DSMAYAINS_ifc%%@*}
    case $DSMAYAINS_ifc in lo|docker*|br-*|veth*|virbr*|lxdbr*|cni*) continue ;; esac
    [[ -n ${DSMAYAINS_addrs[$DSMAYAINS_ifc]+x} ]] || DSMAYAINS_order+=("$DSMAYAINS_ifc")
    DSMAYAINS_addrs[$DSMAYAINS_ifc]+="${DSMAYAINS_addrs[$DSMAYAINS_ifc]:+ }${DSMAYAINS_addr%/*}"
  done <<<"$DSMAYAINS_out"
  for DSMAYAINS_ifc in "${DSMAYAINS_order[@]}"; do
    printf '%s\t%s\n' "$DSMAYAINS_ifc" "${DSMAYAINS_addrs[$DSMAYAINS_ifc]}"
  done
}

# Print the addresses of the selected interfaces, one per line (nothing for "all").
listen_addresses() {
  local DSMAYAINS_list DSMAYAINS_ifc DSMAYAINS_addr_list=()
  [[ ${DSMAYAINS_VAL[INTERFACES]} != all ]] || return 0
  DSMAYAINS_list=$(net_interfaces)
  for DSMAYAINS_ifc in ${DSMAYAINS_VAL[INTERFACES]//,/ }; do
    read -r -a DSMAYAINS_addr_list <<<"$(awk -F '\t' -v i="$DSMAYAINS_ifc" '$1 == i {print $2}' <<<"$DSMAYAINS_list")"
    ((${#DSMAYAINS_addr_list[@]} == 0)) || printf '%s\n' "${DSMAYAINS_addr_list[@]}"
  done
}

interfaces_label() {
  local DSMAYAINS_list DSMAYAINS_ifc DSMAYAINS_out=""
  if [[ ${DSMAYAINS_VAL[INTERFACES]} == all ]]; then echo "all"; return 0; fi
  DSMAYAINS_list=$(net_interfaces)
  for DSMAYAINS_ifc in ${DSMAYAINS_VAL[INTERFACES]//,/ }; do
    DSMAYAINS_out+="${DSMAYAINS_out:+, }$DSMAYAINS_ifc ($(awk -F '\t' -v i="$DSMAYAINS_ifc" '$1 == i {gsub(/ /, ", ", $2); print $2}' <<<"$DSMAYAINS_list"))"
  done
  echo "$DSMAYAINS_out (and 127.0.0.1)"
}

validate_interfaces() {
  local DSMAYAINS_v=${DSMAYAINS_VAL[INTERFACES]} DSMAYAINS_list DSMAYAINS_ifc DSMAYAINS_out=()
  if [[ -z $DSMAYAINS_v || ${DSMAYAINS_v,,} == all ]]; then DSMAYAINS_VAL[INTERFACES]=all; return 0; fi
  DSMAYAINS_list=$(net_interfaces | cut -f1)
  for DSMAYAINS_ifc in ${DSMAYAINS_v//,/ }; do
    [[ $DSMAYAINS_ifc =~ ^[A-Za-z0-9_.:-]{1,15}$ ]] || die "invalid interface name: $DSMAYAINS_ifc"
    if ! grep -qxF "$DSMAYAINS_ifc" <<<"$DSMAYAINS_list"; then
      if [[ -n ${DSMAYAINS_FROM_USER[INTERFACES]:-} ]]; then
        die "interface $DSMAYAINS_ifc has no global address (available: $(paste -sd' ' <<<"$DSMAYAINS_list"))"
      fi
      warn "the saved interface selection ($DSMAYAINS_v) does not match this machine; listening on all interfaces"
      DSMAYAINS_VAL[INTERFACES]=all; return 0
    fi
    [[ " ${DSMAYAINS_out[*]} " == *" $DSMAYAINS_ifc "* ]] || DSMAYAINS_out+=("$DSMAYAINS_ifc")
  done
  DSMAYAINS_VAL[INTERFACES]=$(IFS=,; echo "${DSMAYAINS_out[*]}")
}

# Ask on which interfaces to accept connections when two or more have addresses.
prompt_interfaces() {
  local DSMAYAINS_list DSMAYAINS_names=() DSMAYAINS_ifc DSMAYAINS_addrs DSMAYAINS_i DSMAYAINS_default="" DSMAYAINS_answer DSMAYAINS_tok DSMAYAINS_sel=() DSMAYAINS_ok
  [[ -z ${DSMAYAINS_FROM_USER[INTERFACES]:-} && $DSMAYAINS_INTERACTIVE == yes ]] || return 0
  DSMAYAINS_list=$(net_interfaces)
  [[ -n $DSMAYAINS_list ]] || return 0
  while IFS=$'\t' read -r DSMAYAINS_ifc DSMAYAINS_addrs; do DSMAYAINS_names+=("$DSMAYAINS_ifc"); done <<<"$DSMAYAINS_list"
  ((${#DSMAYAINS_names[@]} >= 2)) || return 0
  echo "Network interfaces on which the web server accepts connections from other hosts"
  echo "(127.0.0.1 is always available on this machine):"
  DSMAYAINS_i=0
  while IFS=$'\t' read -r DSMAYAINS_ifc DSMAYAINS_addrs; do
    DSMAYAINS_i=$((DSMAYAINS_i + 1))
    printf '  %d) %-12s %s\n' "$DSMAYAINS_i" "$DSMAYAINS_ifc" "${DSMAYAINS_addrs// /, }"
  done <<<"$DSMAYAINS_list"
  if [[ ${DSMAYAINS_VAL[INTERFACES]} == all ]]; then
    DSMAYAINS_default=all
  else
    for DSMAYAINS_i in "${!DSMAYAINS_names[@]}"; do
      [[ ",${DSMAYAINS_VAL[INTERFACES]}," == *",${DSMAYAINS_names[$DSMAYAINS_i]},"* ]] && DSMAYAINS_default+="${DSMAYAINS_default:+,}$((DSMAYAINS_i + 1))"
    done
  fi
  while :; do
    read -r -p "Interfaces (all, or numbers such as 1,2) [$DSMAYAINS_default]: " DSMAYAINS_answer || die "no input"
    DSMAYAINS_answer=$(trim "$DSMAYAINS_answer")
    DSMAYAINS_answer=${DSMAYAINS_answer:-$DSMAYAINS_default}
    if [[ ${DSMAYAINS_answer,,} == all ]]; then DSMAYAINS_VAL[INTERFACES]=all; return 0; fi
    DSMAYAINS_sel=(); DSMAYAINS_ok=yes
    for DSMAYAINS_tok in ${DSMAYAINS_answer//,/ }; do
      if [[ $DSMAYAINS_tok =~ ^[0-9]+$ ]] && ((DSMAYAINS_tok >= 1 && DSMAYAINS_tok <= ${#DSMAYAINS_names[@]})); then
        DSMAYAINS_ifc=${DSMAYAINS_names[$((DSMAYAINS_tok - 1))]}
        [[ " ${DSMAYAINS_sel[*]} " == *" $DSMAYAINS_ifc "* ]] || DSMAYAINS_sel+=("$DSMAYAINS_ifc")
      else
        DSMAYAINS_ok=no
      fi
    done
    if [[ $DSMAYAINS_ok == yes && ${#DSMAYAINS_sel[@]} -gt 0 ]]; then
      DSMAYAINS_VAL[INTERFACES]=$(IFS=,; echo "${DSMAYAINS_sel[*]}")
      return 0
    fi
    warn "answer all, or numbers between 1 and ${#DSMAYAINS_names[@]} separated by commas"
  done
}

# ------------------------------------------------------------------ prompts

prompt_values() {
  local DSMAYAINS_q DSMAYAINS_list="" DSMAYAINS_f
  [[ $DSMAYAINS_INTERACTIVE == yes ]] || return 0
  ask DESTDIR "Install directory (becomes the home directory of the service user)"
  ask USER "Service user"
  for DSMAYAINS_q in $DSMAYAINS_QUANTS; do
    read -r -a DSMAYAINS_f <<<"${DSMAYAINS_QUANT[$DSMAYAINS_q]}"
    DSMAYAINS_list+=$(printf '  %-11s %-12s download %3s GB, GPU memory + RAM for the whole model about %3s GB' "$DSMAYAINS_q" "${DSMAYAINS_f[3]}" "${DSMAYAINS_f[4]}" "${DSMAYAINS_f[5]}")$'\n'
  done
  ask QUANT "Quantization" "Quantizations of $DSMAYAINS_MODEL (larger is closer to the original and needs more memory):"$'\n'"${DSMAYAINS_list%$'\n'}"
  ask CTX_SIZE "Maximum context in tokens" "Context sizes: 262144 (256K), 524288 (512K), 786432 (768K; not tested by the Maya project), 1048576 (1M)"
  ask THINKING "Thinking level (none, low, medium, high, xhigh, max, or 1-100)"
  ask DRAFTING "Drafting (skip: no drafter; measure: Maya measures it, 10 to 30 minutes; on: use the drafter)"
  ask_bool VISION "Enable picture input?" "Picture input: Maya downloads the model's vision tower (1 GB) and the engine keeps it in RAM (about 1 GB) as long as it runs; text only saves both."
  ask WEB_PORT "Web server port"
}

validate() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_p DSMAYAINS_q DSMAYAINS_found="" DSMAYAINS_t
  [[ $DSMAYAINS_d == /* ]] || die "destdir must be an absolute path: $DSMAYAINS_d"
  [[ $DSMAYAINS_d =~ ^/[A-Za-z0-9._/-]+$ && $DSMAYAINS_d != *//* && $DSMAYAINS_d != */./* && $DSMAYAINS_d != */../* && $DSMAYAINS_d != */. && $DSMAYAINS_d != */.. ]] \
    || die "destdir may contain only letters, digits and . _ - / : $DSMAYAINS_d"
  DSMAYAINS_d=${DSMAYAINS_d%/}; DSMAYAINS_VAL[DESTDIR]=$DSMAYAINS_d
  case $DSMAYAINS_d in
    ""|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/usr/*|/var|/var/lib|/etc/*|/proc/*|/sys/*|/dev/*|/run/*|/boot/*|/root/*)
      die "destdir must not be a system directory: $DSMAYAINS_d" ;;
  esac
  [[ ${DSMAYAINS_VAL[USER]} =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "invalid user name: ${DSMAYAINS_VAL[USER]}"
  [[ ${DSMAYAINS_VAL[USER]} != root ]] || die "the service user must not be root"
  for DSMAYAINS_q in $DSMAYAINS_QUANTS; do
    [[ ${DSMAYAINS_q,,} != "${DSMAYAINS_VAL[QUANT],,}" ]] || DSMAYAINS_found=$DSMAYAINS_q
  done
  [[ -n $DSMAYAINS_found ]] || die "quantization must be one of: $DSMAYAINS_QUANTS"
  DSMAYAINS_VAL[QUANT]=$DSMAYAINS_found
  [[ ${DSMAYAINS_VAL[CTX_SIZE]} =~ ^[0-9]{1,7}$ ]] || die "context size must be one of: $DSMAYAINS_CTX_SIZES (given: ${DSMAYAINS_VAL[CTX_SIZE]})"
  DSMAYAINS_VAL[CTX_SIZE]=$((10#${DSMAYAINS_VAL[CTX_SIZE]}))
  [[ " $DSMAYAINS_CTX_SIZES " == *" ${DSMAYAINS_VAL[CTX_SIZE]} "* ]] || die "context size must be one of: $DSMAYAINS_CTX_SIZES (given: ${DSMAYAINS_VAL[CTX_SIZE]})"
  DSMAYAINS_t=${DSMAYAINS_VAL[THINKING],,}
  if [[ $DSMAYAINS_t =~ ^[0-9]{1,3}$ ]]; then
    DSMAYAINS_t=$((10#$DSMAYAINS_t))
    ((DSMAYAINS_t >= 1 && DSMAYAINS_t <= 100)) || die "thinking level must be one of: $DSMAYAINS_THINKING_LEVELS, or a number from 1 to 100 (given: ${DSMAYAINS_VAL[THINKING]})"
  else
    [[ " $DSMAYAINS_THINKING_LEVELS " == *" $DSMAYAINS_t "* ]] || die "thinking level must be one of: $DSMAYAINS_THINKING_LEVELS, or a number from 1 to 100 (given: ${DSMAYAINS_VAL[THINKING]})"
  fi
  DSMAYAINS_VAL[THINKING]=$DSMAYAINS_t
  DSMAYAINS_VAL[DRAFTING]=${DSMAYAINS_VAL[DRAFTING],,}
  [[ " $DSMAYAINS_DRAFTING_MODES " == *" ${DSMAYAINS_VAL[DRAFTING]} "* ]] || die "drafting must be one of: $DSMAYAINS_DRAFTING_MODES"
  [[ ${DSMAYAINS_VAL[PARALLEL]} =~ ^[1-8]$ ]] || die "parallel must be a number from 1 to 8: ${DSMAYAINS_VAL[PARALLEL]}"
  for DSMAYAINS_p in WEB_PORT MAYA_PORT; do
    [[ ${DSMAYAINS_VAL[$DSMAYAINS_p]} =~ ^[0-9]{1,5}$ ]] || die "invalid port number: ${DSMAYAINS_VAL[$DSMAYAINS_p]}"
    DSMAYAINS_VAL[$DSMAYAINS_p]=$((10#${DSMAYAINS_VAL[$DSMAYAINS_p]}))
    ((DSMAYAINS_VAL[$DSMAYAINS_p] >= 1 && DSMAYAINS_VAL[$DSMAYAINS_p] <= 65535)) || die "invalid port number: ${DSMAYAINS_VAL[$DSMAYAINS_p]}"
  done
  ((DSMAYAINS_VAL[WEB_PORT] != DSMAYAINS_VAL[MAYA_PORT])) || die "the web server port and the Maya port must differ"
  validate_gpus
  validate_multi_gpu
  validate_interfaces
}

thinking_label() {
  if [[ ${DSMAYAINS_VAL[THINKING]} =~ ^[0-9]+$ ]]; then echo "${DSMAYAINS_VAL[THINKING]} of 100"; else echo "${DSMAYAINS_VAL[THINKING]}"; fi
}

show_summary() {
  local DSMAYAINS_ctx=${DSMAYAINS_VAL[CTX_SIZE]} DSMAYAINS_note="" DSMAYAINS_vision="yes" DSMAYAINS_tuning="no (--no-calibrate; this run only)" DSMAYAINS_others DSMAYAINS_gpus DSMAYAINS_gpu_title="GPU" DSMAYAINS_multi=""
  [[ $DSMAYAINS_ctx != 786432 ]] || DSMAYAINS_note="; not tested by the Maya project"
  [[ ${DSMAYAINS_VAL[VISION]} == yes ]] || DSMAYAINS_vision="no (text only)"
  [[ $DSMAYAINS_CALIBRATE != yes ]] || DSMAYAINS_tuning="yes (Maya's --calibrate, the model started several times; --no-calibrate leaves it out)"
  # One GPU a line; the layers of the model are split across several.
  DSMAYAINS_gpus=$(gpu_lines | sed '2,$s/^/                         /')
  if [[ $(gpu_count) != 1 ]]; then
    DSMAYAINS_gpu_title="GPUs"
    DSMAYAINS_multi=$'\n'"  Use of several GPUs  : $(multi_gpu_label)"
  fi
  cat <<EOF

Installation settings:
  Install directory    : ${DSMAYAINS_VAL[DESTDIR]}
  Service user         : ${DSMAYAINS_VAL[USER]}
  Model                : $DSMAYAINS_MODEL ${DSMAYAINS_VAL[QUANT]} ($(quant_field 4); download $(quant_field 5) GB)
  Engine               : Project Maya $DSMAYAINS_MAYA_VERSION (compiled on this machine with CUDA 13)
  $(printf '%-21s' "$DSMAYAINS_gpu_title"): $DSMAYAINS_gpus$DSMAYAINS_multi
  Context size         : $DSMAYAINS_ctx tokens ($(ctx_label "$DSMAYAINS_ctx")$DSMAYAINS_note)
  Thinking             : $(thinking_label)
  Drafting             : ${DSMAYAINS_VAL[DRAFTING]}
  Parallel requests    : ${DSMAYAINS_VAL[PARALLEL]}
  Pictures             : $DSMAYAINS_vision
  Tuning               : $DSMAYAINS_tuning
  Web server           : port ${DSMAYAINS_VAL[WEB_PORT]} (nginx)
  Listen on            : $(interfaces_label)
  Open ports in ufw    : $(ufw_label)
  Maya                 : 127.0.0.1:${DSMAYAINS_VAL[MAYA_PORT]}
  API key              : required (web chat page, coding agents and management)
EOF
  DSMAYAINS_others=$(exclusive_units_in_use | paste -sd, -)
  if [[ -n $DSMAYAINS_others ]]; then
    echo "  Other services       : ${DSMAYAINS_others//,/, } will be stopped and disabled"
  fi
  echo
  if [[ $DSMAYAINS_INTERACTIVE == yes && $DSMAYAINS_ASSUME_YES != yes ]]; then
    confirm "Proceed with the installation?" || die "aborted"
  fi
}

# -------------------------------------------------------------- preflight

check_platform() {
  [[ $EUID -eq 0 ]] || die "run as root (e.g. sudo bash $0)"
  [[ $(uname -m) == x86_64 ]] || die "only x86_64 is supported (found $(uname -m))"
  [[ -r /etc/os-release ]] || die "cannot read /etc/os-release"
  local DSMAYAINS_id DSMAYAINS_version
  # Parse instead of sourcing, so that os-release cannot clash with our variables.
  DSMAYAINS_id=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')
  DSMAYAINS_version=$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"')
  [[ $DSMAYAINS_id == ubuntu && $DSMAYAINS_version == 26.04 ]] || die "only Ubuntu 26.04 is supported (found ${DSMAYAINS_id:-?} ${DSMAYAINS_version:-?})"
  if [[ -e /proc/sys/fs/binfmt_misc/WSLInterop || -n ${WSL_DISTRO_NAME:-} ]] || grep -qi microsoft /proc/version 2>/dev/null; then
    die "Ubuntu on WSL is not supported"
  fi
  command -v systemctl >/dev/null || die "systemd is required"
}

# port_in_use_by_others PORT [UNIT]: is TCP port PORT used by a process that does not
# belong to the systemd unit UNIT?
port_in_use_by_others() {
  local DSMAYAINS_port=$1 DSMAYAINS_unit=${2:-} DSMAYAINS_listeners DSMAYAINS_pids DSMAYAINS_pid
  DSMAYAINS_listeners=$(ss -Hltnp "sport = :$DSMAYAINS_port" 2>/dev/null) || DSMAYAINS_listeners=""
  [[ -n $DSMAYAINS_listeners ]] || return 1
  [[ -n $DSMAYAINS_unit ]] || return 0
  DSMAYAINS_pids=$(grep -o 'pid=[0-9]*' <<<"$DSMAYAINS_listeners" | cut -d= -f2 | sort -u || true)
  [[ -n $DSMAYAINS_pids ]] || return 0
  for DSMAYAINS_pid in $DSMAYAINS_pids; do
    grep -qsF "/$DSMAYAINS_unit" "/proc/$DSMAYAINS_pid/cgroup" || return 0
  done
  return 1
}

port_free() { [[ -z $(ss -Hltn "sport = :$1" 2>/dev/null || true) ]]; }

existing_dir() {  # nearest existing ancestor of $1
  local DSMAYAINS_d=$1
  while [[ ! -d $DSMAYAINS_d ]]; do DSMAYAINS_d=$(dirname "$DSMAYAINS_d"); done
  echo "$DSMAYAINS_d"
}

preflight() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_u=${DSMAYAINS_VAL[USER]} DSMAYAINS_unit="" DSMAYAINS_home DSMAYAINS_need DSMAYAINS_have DSMAYAINS_avail DSMAYAINS_mem DSMAYAINS_vram DSMAYAINS_driver DSMAYAINS_cap DSMAYAINS_note="" DSMAYAINS_which DSMAYAINS_ngpu
  info "Checking prerequisites"

  # Ports.  The web port may be held by nginx only if it was ours before; the Maya port
  # only by our own service.
  [[ -f $DSMAYAINS_NGINX_LINK && ${DSMAYAINS_SAVED[WEB_PORT]:-} == "${DSMAYAINS_VAL[WEB_PORT]}" ]] && DSMAYAINS_unit=nginx.service
  if port_in_use_by_others "${DSMAYAINS_VAL[WEB_PORT]}" "$DSMAYAINS_unit"; then
    die "TCP port ${DSMAYAINS_VAL[WEB_PORT]} is already in use: $(ss -Hltnp "sport = :${DSMAYAINS_VAL[WEB_PORT]}" | head -n1)"
  fi
  if port_in_use_by_others "${DSMAYAINS_VAL[MAYA_PORT]}" "$DSMAYAINS_UNIT"; then
    die "TCP port ${DSMAYAINS_VAL[MAYA_PORT]} is already in use: $(ss -Hltnp "sport = :${DSMAYAINS_VAL[MAYA_PORT]}" | head -n1)"
  fi

  # Existing destdir must be empty or a previous installation (uninstall removes it).
  if [[ -d $DSMAYAINS_d && ! -e $DSMAYAINS_d/$DSMAYAINS_MARKER ]] && [[ -n $(ls -A "$DSMAYAINS_d") ]]; then
    die "$DSMAYAINS_d exists and is not empty; choose another directory"
  fi

  # Maya's setup and maya.sh run as the service user with destdir as its home directory.
  if id -u "$DSMAYAINS_u" >/dev/null 2>&1; then
    DSMAYAINS_home=$(getent passwd "$DSMAYAINS_u" | cut -d: -f6)
    [[ ${DSMAYAINS_home%/} == "$DSMAYAINS_d" ]] \
      || die "user $DSMAYAINS_u exists and its home directory is ${DSMAYAINS_home:-unset}, not $DSMAYAINS_d; choose another user name or destdir (or change it with: usermod -d $DSMAYAINS_d $DSMAYAINS_u)"
  fi

  grep -qw avx2 /proc/cpuinfo || warn_continue "this CPU does not report AVX2, which this installer expects (Maya warns about such CPUs)"

  # GPU driver and GPU.  Drivers are never installed here.
  DSMAYAINS_driver=$(nvidia_driver_version)
  [[ -n $DSMAYAINS_driver ]] || die "nvidia-smi does not work; install the NVIDIA driver first (e.g. sudo ubuntu-drivers install), reboot and re-run"
  version_ge "$DSMAYAINS_driver" "$DSMAYAINS_NVIDIA_MIN_DRIVER" \
    || die "NVIDIA driver $DSMAYAINS_driver is too old: the engine is compiled with CUDA 13, which needs driver $DSMAYAINS_NVIDIA_MIN_DRIVER or later; update the driver (e.g. sudo ubuntu-drivers install), reboot and re-run"
  # The compute capability: the lowest one of the selection decides.  GPUs too old for
  # CUDA 13 are not among the usable ones; the check stays for what nvidia-smi says now.
  DSMAYAINS_cap=$(gpu_compute_cap)
  DSMAYAINS_ngpu=$(gpu_count)
  DSMAYAINS_which=$(gpu_cap_unknown)
  if [[ -n $DSMAYAINS_which ]]; then
    warn "nvidia-smi does not report the compute capability of GPU $DSMAYAINS_which; CUDA 13 needs $DSMAYAINS_MIN_COMPUTE_CAP or higher (RTX 20 series or newer)"
  fi
  if [[ -n $DSMAYAINS_cap ]]; then
    DSMAYAINS_which="GPU ${DSMAYAINS_VAL[GPU]} has"
    ((DSMAYAINS_ngpu == 1)) || DSMAYAINS_which="the lowest of the selected GPUs (${DSMAYAINS_VAL[GPU]//,/, }) has"
    version_ge "$DSMAYAINS_cap" "$DSMAYAINS_MIN_COMPUTE_CAP" \
      || die "$DSMAYAINS_which compute capability $DSMAYAINS_cap: CUDA 13 cannot compile for less than $DSMAYAINS_MIN_COMPUTE_CAP (GPUs of the RTX 20 series or newer are needed)"
  fi
  info "NVIDIA driver $DSMAYAINS_driver, $(gpu_label)${DSMAYAINS_cap:+, compute capability $DSMAYAINS_cap$( ((DSMAYAINS_ngpu == 1)) || echo " or higher")}"

  # Disk space: model files and the rest, minus what destdir already holds.
  DSMAYAINS_need=$(($(quant_field 5) * 1000 * 1000 * 1000 + DSMAYAINS_EXTRA_DISK))
  DSMAYAINS_have=0
  [[ ! -d $DSMAYAINS_d ]] || DSMAYAINS_have=$(($(du -sk "$DSMAYAINS_d" 2>/dev/null | cut -f1) * 1024))
  DSMAYAINS_need=$((DSMAYAINS_need - DSMAYAINS_have))
  DSMAYAINS_avail=$(($(df --output=avail -k "$(existing_dir "$DSMAYAINS_d")" | tail -n1) * 1024))
  if ((DSMAYAINS_avail < DSMAYAINS_need)); then
    warn_continue "not enough free disk space in $(existing_dir "$DSMAYAINS_d"): $(human "$DSMAYAINS_avail") available, about $(human "$DSMAYAINS_need") more needed for ${DSMAYAINS_VAL[QUANT]}"
  fi

  # Memory (MiB): RAM, and RAM plus the memory of the selected GPUs against what holds the
  # whole model.
  DSMAYAINS_mem=$(($(awk '/^MemTotal:/ {print $2}' /proc/meminfo) / 1024))
  DSMAYAINS_vram=$(gpu_selected "$(gpu_candidates)" | awk -F '\t' '{s += $3} END {print s + 0}')
  [[ $DSMAYAINS_vram =~ ^[0-9]+$ ]] || DSMAYAINS_vram=0
  ((DSMAYAINS_ngpu == 1)) || DSMAYAINS_note=" on $DSMAYAINS_ngpu GPUs"
  if ((DSMAYAINS_mem < DSMAYAINS_MIN_RAM_GB * 1024)); then
    warn_continue "this machine has $((DSMAYAINS_mem / 1024)) GB of RAM; Maya names $DSMAYAINS_MIN_RAM_GB GB as the minimum"
  elif ((DSMAYAINS_mem + DSMAYAINS_vram < $(quant_field 6) * 1024)); then
    warn "this machine has $((DSMAYAINS_mem / 1024)) GB of RAM and $((DSMAYAINS_vram / 1024)) GB of GPU memory$DSMAYAINS_note; ${DSMAYAINS_VAL[QUANT]} is held whole from about $(quant_field 6) GB. Maya will keep as many experts as fit and read the rest from the SSD, which is much slower."
  fi
}

# ---------------------------------------------------------------- install

install_packages() {
  local DSMAYAINS_missing=() DSMAYAINS_p
  for DSMAYAINS_p in $DSMAYAINS_BASE_PACKAGES; do
    [[ $(dpkg-query -W -f='${Status}' "$DSMAYAINS_p" 2>/dev/null || true) == "install ok installed" ]] || DSMAYAINS_missing+=("$DSMAYAINS_p")
  done
  if ((${#DSMAYAINS_missing[@]} == 0)); then
    info "Required packages are already installed"
  else
    info "Installing packages: ${DSMAYAINS_missing[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends "${DSMAYAINS_missing[@]}" \
      || die "apt-get install failed (cuda-toolkit-13 is in the multiverse component, the others in main and universe; are they enabled?)"
  fi
  # Maya looks for nvcc in PATH and in /usr/local/cuda*/bin.
  if ! command -v nvcc >/dev/null 2>&1 && [[ -z $(compgen -G '/usr/local/cuda*/bin/nvcc' || true) ]]; then
    die "nvcc was not found after installing cuda-toolkit-13 (expected /usr/local/cuda-13.*/bin/nvcc); Maya cannot compile its engine without it"
  fi
}

# The home directory of the service user is destdir.
ensure_user() {
  local DSMAYAINS_u=${DSMAYAINS_VAL[USER]}
  if id -u "$DSMAYAINS_u" >/dev/null 2>&1; then
    info "Using existing user $DSMAYAINS_u"
  else
    info "Creating system user $DSMAYAINS_u"
    useradd --system --user-group --no-create-home --home-dir "${DSMAYAINS_VAL[DESTDIR]}" --shell /usr/sbin/nologin "$DSMAYAINS_u"
  fi
}

# Everything in destdir belongs to the service user: Maya writes its configuration, its
# logs, .venv and the build inside its own tree, and the packs inside the model folders.
prepare_destdir() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_u=${DSMAYAINS_VAL[USER]}
  install -d -m 0755 "$DSMAYAINS_d" "$DSMAYAINS_d/models"
  touch "$DSMAYAINS_d/$DSMAYAINS_MARKER"
  chown -R "$DSMAYAINS_u:$DSMAYAINS_u" "$DSMAYAINS_d"
}

# run_as USER HOME COMMAND [ARGS...]: run a command as the service user with a clean
# environment, HOME set to destdir and Maya's update check off.  The API key is never
# passed here: the service reads it from maya.env.
run_as() {
  local DSMAYAINS_user=$1 DSMAYAINS_home=$2
  shift 2
  (
    cd "$DSMAYAINS_home" || exit 1
    # PYTHONUNBUFFERED: the progress of Maya's setup is shown as it happens (its output is a pipe).
    exec env -i "HOME=$DSMAYAINS_home" "USER=$DSMAYAINS_user" "LOGNAME=$DSMAYAINS_user" \
      PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      LANG=C.UTF-8 "TERM=${TERM:-dumb}" MAYA_UPDATE_CHECK=0 PYTHONUNBUFFERED=1 \
      runuser -u "$DSMAYAINS_user" -- "$@"
  )
}

maya_tree() { echo "${DSMAYAINS_VAL[DESTDIR]}/project-maya"; }

# maya_config [QUANT], maya_log [QUANT]: the engine configuration Maya's setup writes for a
# quantization (default: the selected one) and the engine log beside it.
maya_config() { echo "$(maya_tree)/$(maya_name "${1:-}").json"; }
maya_log() { echo "$(maya_tree)/$(maya_name "${1:-}").log"; }

# Maya's setup and the engine need the GPUs and the RAM, so the service is stopped first.
stop_service() {
  service_exists "$DSMAYAINS_UNIT" || return 0
  # Always: a unit waiting for its automatic restart is neither active nor failed.
  info "Stopping $DSMAYAINS_UNIT"
  systemctl stop "$DSMAYAINS_UNIT" || die "cannot stop $DSMAYAINS_UNIT"
}

# unit_in_use UNIT: is a unit of another installer running, starting, waiting for its
# automatic restart, or enabled at boot?
unit_in_use() {
  service_exists "$1" || return 1
  if systemctl is-enabled --quiet "$1" 2>/dev/null; then return 0; fi
  case $(systemctl show -p ActiveState --value "$1" 2>/dev/null || true) in
    ""|inactive|failed) return 1 ;;
  esac
  return 0
}

# Print the units of the other installers that are in use, one per line.
exclusive_units_in_use() {
  local DSMAYAINS_x
  for DSMAYAINS_x in $DSMAYAINS_EXCLUSIVE_UNITS; do
    if unit_in_use "$DSMAYAINS_x"; then echo "$DSMAYAINS_x"; fi
  done
}

# glm-maya and qwen-strata are not meant to run at the same time as this service: each
# needs a GPU and most of the RAM.  They are stopped and disabled before Maya's setup
# (not a unit start, so Conflicts= does not act there); --uninstall prints how to enable
# them again.  Their files are never touched.
disable_exclusive_units() {
  local DSMAYAINS_x
  for DSMAYAINS_x in $DSMAYAINS_EXCLUSIVE_UNITS; do
    unit_in_use "$DSMAYAINS_x" || continue
    info "Stopping and disabling $DSMAYAINS_x (it does not run together with $DSMAYAINS_UNIT)"
    systemctl disable --now "$DSMAYAINS_x" || die "cannot stop $DSMAYAINS_x"
  done
}

# Maya's speed calibration (--drafting measure) and its tuning (--calibrate) need the GPUs to
# themselves: when one of them has more memory in use than a display takes, Maya skips them
# with a warning and still ends without an error (up to that much it measures all the same,
# and says so).  Checked after the services were stopped and before the hours of Maya's
# setup.  A measurement that is skipped stops the installer after Maya's setup, so that is
# asked about here; a tuning that is skipped only leaves the engine with its own settings.
gpu_busy_check() {
  local DSMAYAINS_pci DSMAYAINS_used DSMAYAINS_busy="" DSMAYAINS_what="its speed calibration (--drafting measure)"
  [[ ${DSMAYAINS_VAL[DRAFTING]} == measure || $DSMAYAINS_CALIBRATE == yes ]] || return 0
  [[ $DSMAYAINS_CALIBRATE != yes ]] || DSMAYAINS_what+=" and its tuning (--calibrate)"
  while IFS=$'\t' read -r _ DSMAYAINS_pci _ DSMAYAINS_used _; do
    [[ $DSMAYAINS_used =~ ^[0-9]+$ ]] || continue
    ((DSMAYAINS_used > DSMAYAINS_GPU_BUSY_MIB)) || continue
    DSMAYAINS_busy+="${DSMAYAINS_busy:+, }GPU $DSMAYAINS_pci has $DSMAYAINS_used MiB"
  done <<<"$(gpu_selected "$(gpu_candidates)")"
  [[ -n $DSMAYAINS_busy ]] || return 0
  if [[ ${DSMAYAINS_VAL[DRAFTING]} == measure ]]; then
    warn_continue "GPU memory is in use: $DSMAYAINS_busy (a desktop session or another program?). Maya skips $DSMAYAINS_what when a GPU has more than $DSMAYAINS_GPU_BUSY_MIB MiB in use; the installer then stops after Maya's setup, because the drafter was not measured. Free the GPU, or re-run with --drafting on or skip."
  else
    warn "GPU memory is in use: $DSMAYAINS_busy (a desktop session or another program?). Maya skips its tuning (--calibrate) when a GPU has more than $DSMAYAINS_GPU_BUSY_MIB MiB in use, and the engine then keeps its own settings. To tune later, free the GPU and re-run the installer; --no-calibrate leaves the tuning out."
  fi
}

wait_port_free() {  # wait_port_free PORT SECONDS
  local DSMAYAINS_start=$SECONDS
  until port_free "$1"; do
    ((SECONDS - DSMAYAINS_start < $2)) || return 1
    sleep 1
  done
}

# Download the archive of the pinned tag and extract it into <destdir>/project-maya.  A
# tree of the pinned version is reused (with its .venv, build and configuration).
install_maya() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_u=${DSMAYAINS_VAL[USER]} DSMAYAINS_tree DSMAYAINS_new DSMAYAINS_old DSMAYAINS_tar DSMAYAINS_have="" DSMAYAINS_f
  DSMAYAINS_tree=$(maya_tree)
  [[ ! -f $DSMAYAINS_tree/VERSION ]] || DSMAYAINS_have=$(tr -d '[:space:]' < "$DSMAYAINS_tree/VERSION")
  if [[ $DSMAYAINS_have == "$DSMAYAINS_MAYA_VERSION" && -f $DSMAYAINS_tree/maya.sh && -f $DSMAYAINS_tree/maya.py ]]; then
    info "Project Maya $DSMAYAINS_MAYA_VERSION is already in $DSMAYAINS_tree"
    return 0
  fi
  info "Downloading Project Maya $DSMAYAINS_MAYA_VERSION ($DSMAYAINS_MAYA_URL)"
  DSMAYAINS_TMP=$(mktemp -d /tmp/deepseek-maya-install.XXXXXX)
  chmod 0755 "$DSMAYAINS_TMP"
  DSMAYAINS_tar="$DSMAYAINS_TMP/project-maya.tar.gz"
  curl --fail --silent --show-error --location --retry 5 --retry-delay 5 --output "$DSMAYAINS_tar" "$DSMAYAINS_MAYA_URL" \
    || die "download failed: $DSMAYAINS_MAYA_URL"
  chmod 0644 "$DSMAYAINS_tar"
  # Extracted beside the final place and moved, so that an interrupted extraction is never
  # taken for an installed tree.
  DSMAYAINS_new="$DSMAYAINS_tree.new"; DSMAYAINS_old="$DSMAYAINS_tree.old"
  rm -rf --one-file-system "${DSMAYAINS_new:?}" "${DSMAYAINS_old:?}"
  run_as "$DSMAYAINS_u" "$DSMAYAINS_d" mkdir "$DSMAYAINS_new" || die "cannot create $DSMAYAINS_new"
  run_as "$DSMAYAINS_u" "$DSMAYAINS_d" tar -xzf "$DSMAYAINS_tar" -C "$DSMAYAINS_new" --strip-components=1 --no-same-owner </dev/null \
    || die "cannot extract Maya's archive into $DSMAYAINS_new"
  cleanup_tmp; DSMAYAINS_TMP=""
  [[ -f $DSMAYAINS_new/VERSION && $(tr -d '[:space:]' < "$DSMAYAINS_new/VERSION") == "$DSMAYAINS_MAYA_VERSION" && -f $DSMAYAINS_new/maya.sh && -f $DSMAYAINS_new/maya.py ]] \
    || die "the downloaded archive is not Project Maya $DSMAYAINS_MAYA_VERSION (see $DSMAYAINS_new)"
  [[ -x $DSMAYAINS_new/maya.sh ]] || run_as "$DSMAYAINS_u" "$DSMAYAINS_d" chmod 0755 "$DSMAYAINS_new/maya.sh"
  if [[ -e $DSMAYAINS_tree ]]; then
    # Another version, or an incomplete tree: replaced.  The configuration of the selected
    # quantization is carried over so that Maya's setup keeps what it keeps from "the config
    # before", and so are the settings a holder of the API key saved for all users in the
    # web page.
    warn "replacing $DSMAYAINS_tree (version ${DSMAYAINS_have:-unknown}) with Project Maya $DSMAYAINS_MAYA_VERSION; the engine is compiled again"
    mv "$DSMAYAINS_tree" "$DSMAYAINS_old"
    for DSMAYAINS_f in "$(maya_name).json" "$(maya_name).shared-settings.json"; do
      [[ ! -f $DSMAYAINS_old/$DSMAYAINS_f || -L $DSMAYAINS_old/$DSMAYAINS_f ]] \
        || run_as "$DSMAYAINS_u" "$DSMAYAINS_d" cp -p "$DSMAYAINS_old/$DSMAYAINS_f" "$DSMAYAINS_new/$DSMAYAINS_f"
    done
  fi
  mv "$DSMAYAINS_new" "$DSMAYAINS_tree"
  rm -rf --one-file-system "${DSMAYAINS_old:?}"
}

# Keep the API key across re-runs so that clients keep working.  maya.env is read by
# systemd (EnvironmentFile) and may be read by the service user; it also carries Maya's
# switches.  Maya demands the key itself; nginx does not hold it (a nginx-key.conf written
# by an installer that let nginx add the key is removed).  A new key is generated when
# maya.env has none: delete its MAYA_API_KEY line to replace a key.
write_key_files() {
  local DSMAYAINS_key=""
  install -d -m 0755 "$DSMAYAINS_CONF_DIR"
  [[ ! -f $DSMAYAINS_ENV_FILE ]] || DSMAYAINS_key=$(sed -n 's/^MAYA_API_KEY=//p;T;q' "$DSMAYAINS_ENV_FILE")
  if [[ $DSMAYAINS_key =~ ^[A-Za-z0-9_-]{24,128}$ ]]; then
    info "Keeping the existing API key"
  else
    info "Generating an API key"
    DSMAYAINS_key="sk-dsmaya-$(od -An -tx1 -N24 /dev/urandom | tr -d ' \n')"
  fi
  DSMAYAINS_API_KEY=$DSMAYAINS_key
  ( umask 077
    printf '# Generated by install-deepseek-maya.sh; changes are overwritten on re-run.\nMAYA_API_KEY=%s\nMAYA_UPDATE_CHECK=0\nMAYA_MODEL_MANAGEMENT=0\n' "$DSMAYAINS_key" > "$DSMAYAINS_ENV_FILE.tmp" )
  chown "root:${DSMAYAINS_VAL[USER]}" "$DSMAYAINS_ENV_FILE.tmp"
  chmod 0640 "$DSMAYAINS_ENV_FILE.tmp"
  mv -f "$DSMAYAINS_ENV_FILE.tmp" "$DSMAYAINS_ENV_FILE"
  rm -f "$DSMAYAINS_CONF_DIR/nginx-key.conf"
}

# Run Maya's setup once as the service user, without questions and without starting the
# model: it creates .venv, fetches the llama.cpp source, compiles the engine, downloads and
# checks the model, builds the pack and writes the configuration of the quantization
# (maya-<setup id>.json).  Every option below is needed:
#   --setup           without it a re-run with a configuration starts the server instead
#   --port            without it the setup writes port 8080 into the configuration
#   --gpu / --gpus    without them the setup makes its own choice of GPUs
#   --env MAYA_DS4_TP_GGUF_UNEVEN=1|0
#                     without it the setup keeps the value of the configuration before, which
#                     may be for the other use of several GPUs (see set_gpu_layout)
#   --drafting        without it the speed calibration runs (--yes measures)
#   --download-model  without it nothing is downloaded and the setup still exits with 0
# The exit code is therefore not trusted: the files the service needs are checked afterwards.
# The same holds for --drafting measure: the speed calibration is skipped when a GPU is in
# use, and a failure of it does not stop the setup either.  Maya writes the "installer" part
# of the configuration anew on every run, so installer.speed_calibration.kept ("dspark" or
# "none") is there only when the drafter was measured in this run; .failed has the reason
# when the measurement broke off.  Without a measurement a new configuration runs without
# the drafter, and one written over an earlier one keeps that one's --dspark.
# Maya's --calibrate is not passed here: its setup of this model does not tune (see
# calibrate_maya).  The API key is not passed: the service reads MAYA_API_KEY from maya.env.
# shellcheck disable=SC2016
setup_maya() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_u=${DSMAYAINS_VAL[USER]} DSMAYAINS_tree DSMAYAINS_cfg DSMAYAINS_log DSMAYAINS_pack DSMAYAINS_gpu DSMAYAINS_drafting DSMAYAINS_args DSMAYAINS_got DSMAYAINS_start DSMAYAINS_rc=0 DSMAYAINS_kept DSMAYAINS_failed
  DSMAYAINS_tree=$(maya_tree)
  DSMAYAINS_cfg=$(maya_config)
  DSMAYAINS_log="$DSMAYAINS_tree/maya-setup.log"
  DSMAYAINS_gpu=$(gpu_indexes)
  wait_port_free "${DSMAYAINS_VAL[MAYA_PORT]}" 60 || die "TCP port ${DSMAYAINS_VAL[MAYA_PORT]} is still in use: $(ss -Hltnp "sport = :${DSMAYAINS_VAL[MAYA_PORT]}" | head -n1)"
  DSMAYAINS_drafting=${DSMAYAINS_VAL[DRAFTING]}
  [[ $DSMAYAINS_drafting != skip ]] || DSMAYAINS_drafting=off
  DSMAYAINS_args=(--setup --yes --plain --no-start --download-model --model "$(quant_field 1)")
  # One GPU, or the layers of the model split across several (nvidia-smi's numbers).
  if [[ $DSMAYAINS_gpu == *,* ]]; then
    DSMAYAINS_args+=(--gpus "$DSMAYAINS_gpu")
  else
    DSMAYAINS_args+=(--gpu "$DSMAYAINS_gpu")
  fi
  DSMAYAINS_args+=(--context "${DSMAYAINS_VAL[CTX_SIZE]}" --port "${DSMAYAINS_VAL[MAYA_PORT]}"
    --models-dir "$DSMAYAINS_d/models" --parallel "${DSMAYAINS_VAL[PARALLEL]}"
    --drafting "$DSMAYAINS_drafting")
  [[ ${DSMAYAINS_VAL[VISION]} == yes ]] || DSMAYAINS_args+=(--no-vision)
  DSMAYAINS_args+=(--env MAYA_DS4_SLOT_KEEP=1 --env "MAYA_DS4_TP_GGUF_UNEVEN=$(tp_uneven)")
  DSMAYAINS_start=$(date +%s)
  info "Running maya.sh ${DSMAYAINS_args[*]}"
  info "This compiles the engine (minutes to half an hour at the first installation) and downloads the model ($(quant_field 5) GB for ${DSMAYAINS_VAL[QUANT]}); it can take hours. Log: $DSMAYAINS_log"
  # The log is written by the service user (tee), never by root inside a folder of that user.
  # ulimit: --drafting measure starts the engine here, outside the unit and its
  # LimitMEMLOCK=infinity, and the engine pins its memory.
  ( ulimit -l unlimited 2>/dev/null || true
    run_as "$DSMAYAINS_u" "$DSMAYAINS_d" bash -o pipefail -c '"$@" 2>&1 | tee "$0"' "$DSMAYAINS_log" "$DSMAYAINS_tree/maya.sh" "${DSMAYAINS_args[@]}" </dev/null ) || DSMAYAINS_rc=$?
  ((DSMAYAINS_rc == 0)) || die "Maya's setup failed (exit code $DSMAYAINS_rc; see $DSMAYAINS_log); fix the problem reported above and re-run the installer (downloads are resumed)"
  # Written in this run: a configuration left by an earlier run proves nothing.
  [[ -f $DSMAYAINS_cfg && $(stat -c %Y "$DSMAYAINS_cfg") -ge $DSMAYAINS_start ]] \
    || die "Maya's setup did not write $DSMAYAINS_cfg (see $DSMAYAINS_log); it stops like this when it has not downloaded the model"
  DSMAYAINS_got=$(json_get "$DSMAYAINS_cfg" installer ds4_quant)
  [[ $DSMAYAINS_got == "$(quant_field 2)" ]] \
    || die "$DSMAYAINS_cfg is for the quantization '${DSMAYAINS_got:-unknown}', not '$(quant_field 2)': Maya's setup did not finish (see $DSMAYAINS_log)"
  [[ -x $DSMAYAINS_tree/build/maya-ds4 ]] || die "Maya's setup did not build $DSMAYAINS_tree/build/maya-ds4 (see $DSMAYAINS_log)"
  # The GPUs the service will run on are the ones selected ("gpu": nvidia-smi's numbers).
  DSMAYAINS_got=$(json_get "$DSMAYAINS_cfg" gpu | tr -d '[] ')
  [[ $DSMAYAINS_got == "$DSMAYAINS_gpu" ]] \
    || die "$DSMAYAINS_cfg runs on the GPUs '${DSMAYAINS_got:-unknown}' (nvidia-smi's numbers), not on the selected '$DSMAYAINS_gpu' (see $DSMAYAINS_log)"
  DSMAYAINS_got=$(json_get "$DSMAYAINS_cfg" env MAYA_DS4_TP_GGUF_UNEVEN)
  [[ $DSMAYAINS_got == "$(tp_uneven)" ]] \
    || die "$DSMAYAINS_cfg has MAYA_DS4_TP_GGUF_UNEVEN '${DSMAYAINS_got:-unset}' in its \"env\", not '$(tp_uneven)' as given to Maya's setup (see $DSMAYAINS_log)"
  # The pack is where the configuration says (Maya puts it in maya-ds4/ inside the folder
  # of the quantization).
  DSMAYAINS_pack=$(config_arg "$DSMAYAINS_cfg" --pack)
  [[ -n $DSMAYAINS_pack && -f $DSMAYAINS_pack/ds4.txt ]] \
    || die "Maya's setup did not build the pack ${DSMAYAINS_pack:-of ${DSMAYAINS_VAL[QUANT]}} (see $DSMAYAINS_log)"
  if [[ ${DSMAYAINS_VAL[DRAFTING]} == measure ]]; then
    DSMAYAINS_kept=$(json_get "$DSMAYAINS_cfg" installer speed_calibration kept)
    DSMAYAINS_failed=$(json_get "$DSMAYAINS_cfg" installer speed_calibration failed)
    [[ -n $DSMAYAINS_kept ]] \
      || die "Maya's setup did not measure the drafter${DSMAYAINS_failed:+ ($DSMAYAINS_failed)}; see $DSMAYAINS_log. Maya skips the measurement when a GPU has more than $DSMAYAINS_GPU_BUSY_MIB MiB of its memory in use. Free the GPUs and re-run the installer, or re-run it with --drafting skip or --drafting on (the downloads are kept)"
    if [[ $DSMAYAINS_kept == none ]]; then
      info "Speed calibration: the drafter is not faster on this machine; Maya runs without it"
    else
      info "Speed calibration: the drafter is faster on this machine; Maya uses it"
    fi
  fi
}

# How two or more GPUs share the model (--multi-gpu).  Maya's engine takes the size of a
# tensor-parallel group as --tp N in the configuration's "args": N GPUs of one kind (the
# same memory) split each layer between them, the others run layers of their own; 1 is the
# layer split.  Maya's setup has no option for it and writes --tp 1 for the GGUF files this
# installer offers, because the experts of Maya's own quantizations split between GPUs only
# with MAYA_DS4_TP_GGUF_UNEVEN=1 in the configuration's "env" (setup_maya gives that to the
# setup); with a configuration before, the setup keeps that one's --tp.  So --tp is set
# here after each setup run, before the tuning, which starts from it.  Done as the service
# user, with the service stopped, through a temporary file.  One GPU: nothing to set.
set_gpu_layout() {
  local DSMAYAINS_cfg DSMAYAINS_tp=1
  [[ $(gpu_count) != 1 ]] || return 0
  DSMAYAINS_cfg=$(maya_config)
  [[ ${DSMAYAINS_VAL[MULTI_GPU]} != tp ]] || DSMAYAINS_tp=$DSMAYAINS_TP_WIDTH
  run_as "${DSMAYAINS_VAL[USER]}" "${DSMAYAINS_VAL[DESTDIR]}" python3 -I -c '
import json, os, sys
path, tp = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
args = cfg.get("args") if isinstance(cfg, dict) else None
if not isinstance(args, list):
    sys.exit("no engine arguments in " + path)
if "--tp" in args[:-1]:
    args[args.index("--tp") + 1] = tp
else:
    args += ["--tp", tp]
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
' "$DSMAYAINS_cfg" "$DSMAYAINS_tp" </dev/null || die "cannot set the use of the GPUs (--tp) in $DSMAYAINS_cfg"
  info "Use of several GPUs: $(multi_gpu_label)"
}

# tp_sweep FILE: what Maya's tuning measured for each size of a tensor-parallel group it
# tried (installer.calibration.tp_sweep in the configuration), a line each:
# "<--tp><TAB><tokens/s answering, the median><TAB><tokens/s reading a long prompt>".
tp_sweep() {
  python3 -I -c '
import json, statistics, sys
try:
    sweep = json.load(open(sys.argv[1], encoding="utf-8"))["installer"]["calibration"]["tp_sweep"]
    for tp in sorted(sweep, key=int):
        r = sweep[tp]
        print("%d\t%.1f\t%d" % (int(tp), statistics.median(r["decode"]), r["prompt"]))
except Exception:
    sys.exit(0)
' "$1" 2>/dev/null || true
}

# Maya's tuning for this machine (--calibrate; default, --no-calibrate leaves it out): it
# measures how the GPUs are best grouped (--tp) and how many CPU threads the engine should
# use (--cpu-threads), each setting with a start of the model of its own, and writes the
# faster ones into the configuration and into ~/.config/project-maya/calibration.json of
# the service user, from where a later setup of the same machine and settings applies them.
# Maya's setup of this model does not tune, with or without --calibrate, so this is a run of
# its own after the setup: a start of the installed configuration with --calibrate and
# --no-start ("only tune"), which starts no server and needs no port.  It needs the GPUs to
# itself and never ends with an error; a tuning that was not made leaves the engine with the
# settings of the setup, which is a warning here and not an error.  Maya's setup writes the
# "installer" part of the configuration anew, so installer.calibration is there only when
# this run has tuned.
# With several GPUs the tuning starts from the --tp of set_gpu_layout and also measures the
# other groupings the engine can form: it keeps another one only when that answers more
# than 5% faster, and it never gives up the one it started from for reading a long prompt
# slowly.  What it measured is shown, with a warning when the grouping it kept reads a long
# prompt much slower than another one.
# shellcheck disable=SC2016
calibrate_maya() {
  local DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_u=${DSMAYAINS_VAL[USER]} DSMAYAINS_tree DSMAYAINS_cfg DSMAYAINS_log DSMAYAINS_rc=0 DSMAYAINS_date DSMAYAINS_speed DSMAYAINS_tp DSMAYAINS_threads DSMAYAINS_sweep DSMAYAINS_t DSMAYAINS_dec DSMAYAINS_read DSMAYAINS_kept_read="" DSMAYAINS_best_read=0 DSMAYAINS_best_tp=""
  [[ $DSMAYAINS_CALIBRATE == yes ]] || return 0
  DSMAYAINS_tree=$(maya_tree)
  DSMAYAINS_cfg=$(maya_config)
  DSMAYAINS_log="$DSMAYAINS_tree/maya-calibrate.log"
  info "Running maya.sh --config $DSMAYAINS_cfg --calibrate --no-start --plain"
  info "This tunes the engine for this machine: the model is started several times (Maya names 12 to 40 minutes for one GPU, more for several). Log: $DSMAYAINS_log"
  # ulimit: the engine is started here, outside the unit and its LimitMEMLOCK=infinity, and
  # pins its memory.
  ( ulimit -l unlimited 2>/dev/null || true
    run_as "$DSMAYAINS_u" "$DSMAYAINS_d" bash -o pipefail -c '"$@" 2>&1 | tee "$0"' "$DSMAYAINS_log" "$DSMAYAINS_tree/maya.sh" --config "$DSMAYAINS_cfg" --calibrate --no-start --plain </dev/null ) || DSMAYAINS_rc=$?
  DSMAYAINS_date=$(json_get "$DSMAYAINS_cfg" installer calibration date)
  if ((DSMAYAINS_rc != 0)) || [[ -z $DSMAYAINS_date ]]; then
    warn "Maya's tuning (--calibrate) did not finish$( ((DSMAYAINS_rc == 0)) || echo " (exit code $DSMAYAINS_rc)"); see $DSMAYAINS_log. The engine keeps the settings of Maya's setup. To tune, re-run the installer when the GPUs are free."
    return 0
  fi
  DSMAYAINS_speed=$(json_get "$DSMAYAINS_cfg" installer calibration tok_s)
  [[ -z $DSMAYAINS_speed ]] || DSMAYAINS_speed=" ($DSMAYAINS_speed tokens/s when measured)"
  DSMAYAINS_tp=$(config_arg "$DSMAYAINS_cfg" --tp)
  DSMAYAINS_threads=$(config_arg "$DSMAYAINS_cfg" --cpu-threads)
  [[ -n $DSMAYAINS_threads ]] || DSMAYAINS_threads="left to the engine"
  info "Tuning: --tp ${DSMAYAINS_tp:-unset}, CPU threads $DSMAYAINS_threads$DSMAYAINS_speed"
  [[ $(gpu_count) != 1 ]] || return 0
  # Several GPUs: what was measured for each grouping (1 = the layer split).
  DSMAYAINS_sweep=$(tp_sweep "$DSMAYAINS_cfg")
  [[ -n $DSMAYAINS_sweep ]] || return 0
  while IFS=$'\t' read -r DSMAYAINS_t DSMAYAINS_dec DSMAYAINS_read; do
    info "  measured with --tp $DSMAYAINS_t$([[ $DSMAYAINS_t != 1 ]] || echo " (layer split)"): $DSMAYAINS_dec tokens/s answering, $DSMAYAINS_read tokens/s reading a long prompt$([[ $DSMAYAINS_t != "$DSMAYAINS_tp" ]] || echo " (kept)")"
    [[ $DSMAYAINS_t != "$DSMAYAINS_tp" ]] || DSMAYAINS_kept_read=$DSMAYAINS_read
    if ((DSMAYAINS_read > DSMAYAINS_best_read)); then DSMAYAINS_best_read=$DSMAYAINS_read; DSMAYAINS_best_tp=$DSMAYAINS_t; fi
  done <<<"$DSMAYAINS_sweep"
  if [[ -n $DSMAYAINS_kept_read ]] && ((DSMAYAINS_kept_read > 0 && DSMAYAINS_kept_read * 10 < DSMAYAINS_best_read * 6)); then
    warn "with --tp $DSMAYAINS_tp the engine reads a long prompt at $DSMAYAINS_kept_read tokens/s, with --tp $DSMAYAINS_best_tp at $DSMAYAINS_best_read: where long prompts matter (coding agents, large files), re-run the installer with --multi-gpu $([[ $DSMAYAINS_best_tp == 1 ]] && echo split || echo tp)"
  fi
}

# Maya's setup has no option for the thinking level and writes "reasoning_effort": "high"
# on every run, so it is set here after each setup run (a number as a JSON number).  A key
# left in the configuration ("api_key") would take the place of the one in maya.env when
# maya.py starts the server, so it is removed.  Maya's refusal ablation ("ablate", --ablate
# in "args") and the result of its tuning (--tp, --cpu-threads) are left as Maya wrote them.
# Done as the service user, with the service stopped, through a temporary file.
set_thinking() {
  local DSMAYAINS_cfg DSMAYAINS_out
  DSMAYAINS_cfg=$(maya_config)
  DSMAYAINS_out=$(run_as "${DSMAYAINS_VAL[USER]}" "${DSMAYAINS_VAL[DESTDIR]}" python3 -I -c '
import json, os, sys
path, effort = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
if not isinstance(cfg, dict):
    sys.exit("not a JSON object: " + path)
cfg["reasoning_effort"] = int(effort) if effort.isdigit() else effort
had_key = cfg.pop("api_key", None) is not None
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
print("key-removed" if had_key else "ok")
' "$DSMAYAINS_cfg" "${DSMAYAINS_VAL[THINKING]}" </dev/null) || die "cannot set the thinking level in $DSMAYAINS_cfg"
  [[ $DSMAYAINS_out != key-removed ]] || warn "an API key in $DSMAYAINS_cfg was removed; the key in $DSMAYAINS_ENV_FILE is the one in use"
  info "Thinking level: $(thinking_label) (reasoning_effort in $DSMAYAINS_cfg)"
}

# Each quantization has a configuration of its own, so a change of quantization leaves the
# old one beside the new one.  The configurations of the other quantizations are removed
# with what belongs to them (the settings before a change made in the web page, the settings
# saved there, the start script, and the copies Maya's setup keeps of a configuration it
# changed, maya-<name>.json.bak-<date>), each by its name; their logs stay.
remove_other_configs() {
  local DSMAYAINS_tree DSMAYAINS_q DSMAYAINS_n DSMAYAINS_f DSMAYAINS_found=()
  DSMAYAINS_tree=$(maya_tree)
  for DSMAYAINS_q in $DSMAYAINS_QUANTS; do
    [[ $DSMAYAINS_q != "${DSMAYAINS_VAL[QUANT]}" ]] || continue
    DSMAYAINS_n=$(maya_name "$DSMAYAINS_q")
    for DSMAYAINS_f in "$DSMAYAINS_n.json" "$DSMAYAINS_n.json.prev" "$DSMAYAINS_n.shared-settings.json" "run-$DSMAYAINS_n.sh"; do
      [[ ! -e $DSMAYAINS_tree/$DSMAYAINS_f && ! -L $DSMAYAINS_tree/$DSMAYAINS_f ]] || DSMAYAINS_found+=("$DSMAYAINS_tree/$DSMAYAINS_f")
    done
    for DSMAYAINS_f in "$DSMAYAINS_tree/$DSMAYAINS_n.json.bak-"*; do
      [[ ! -e $DSMAYAINS_f && ! -L $DSMAYAINS_f ]] || DSMAYAINS_found+=("$DSMAYAINS_f")
    done
  done
  ((${#DSMAYAINS_found[@]} > 0)) || return 0
  info "Removing the configurations of other quantizations: ${DSMAYAINS_found[*]##*/}"
  run_as "${DSMAYAINS_VAL[USER]}" "${DSMAYAINS_VAL[DESTDIR]}" rm -f -- "${DSMAYAINS_found[@]}" </dev/null \
    || die "cannot remove the configurations of other quantizations in $DSMAYAINS_tree"
}

write_unit() {
  local DSMAYAINS_u=${DSMAYAINS_VAL[USER]} DSMAYAINS_d=${DSMAYAINS_VAL[DESTDIR]} DSMAYAINS_tree DSMAYAINS_groups="" DSMAYAINS_g
  DSMAYAINS_tree=$(maya_tree)
  for DSMAYAINS_g in video render; do
    if getent group "$DSMAYAINS_g" >/dev/null; then DSMAYAINS_groups+=" $DSMAYAINS_g"; fi
  done
  info "Writing the systemd unit"
  # KillMode=mixed: only maya.py gets SIGTERM; it stops its server and its engine in turn
  # (up to about 150 s; the engine saves its conversations and frees the GPUs).
  # After= the plamo-3-translate services: Maya pins nearly all RAM that is free at its
  # start, so they come first.  The llama unit of plamo-3-translate stays "activating" until
  # its model is loaded, and a start of this unit waits for that.  Conflicts= glm-maya and
  # qwen-strata: starting one stops the other.  Both are ignored when those units are not
  # installed.
  # Sandboxing is light on purpose until tested on real hardware.
  cat > "$DSMAYAINS_UNIT_DIR/$DSMAYAINS_UNIT" <<EOF
# Generated by install-deepseek-maya.sh; changes are overwritten on re-run.
[Unit]
Description=$DSMAYAINS_MODEL on Project Maya (maya.sh)
After=network-online.target $DSMAYAINS_PLAMO_UNITS
Wants=network-online.target
Conflicts=$DSMAYAINS_EXCLUSIVE_UNITS

[Service]
Type=simple
User=$DSMAYAINS_u
Group=$DSMAYAINS_u
${DSMAYAINS_groups:+SupplementaryGroups=${DSMAYAINS_groups# }
}WorkingDirectory=$DSMAYAINS_tree
Environment=HOME=$DSMAYAINS_d
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
Environment=LANG=C.UTF-8
EnvironmentFile=$DSMAYAINS_ENV_FILE
ExecStart=$DSMAYAINS_tree/maya.sh --config $(maya_config) --port ${DSMAYAINS_VAL[MAYA_PORT]} --plain
Restart=on-failure
RestartSec=30
TimeoutStartSec=infinity
TimeoutStopSec=600
KillMode=mixed
LimitMEMLOCK=infinity
NoNewPrivileges=yes
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$DSMAYAINS_UNIT_DIR/$DSMAYAINS_UNIT"
}

# Maya appends to the engine log for ever; rotate it in place.  Only the log of the selected
# quantization, by its name: maya-*.log would also match maya-setup.log.
write_logrotate() {
  cat > "$DSMAYAINS_LOGROTATE_FILE" <<EOF
# Generated by install-deepseek-maya.sh; changes are overwritten on re-run.
$(maya_log) {
    su ${DSMAYAINS_VAL[USER]} ${DSMAYAINS_VAL[USER]}
    weekly
    rotate 4
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
}
EOF
  chmod 0644 "$DSMAYAINS_LOGROTATE_FILE"
}

# Print the nginx site.  Maya always has an API key and demands it itself for everything but
# its web page (/, /web/, /fonts/) and /health, from the page and from agents alike, so every
# request is passed on with the client's own headers and nginx never holds the key.
# One request is refused here: a change of Maya's port (any method but GET on /api/port).
# A holder of the key could make it through the page, and Maya would then move away from the
# port this site and the unit name until the installer is run again.  Maya drops slashes at
# the end of a path before it compares it, hence the pattern; nginx matches the normalized
# path (decoded, without "..", doubled slashes merged).
nginx_site() {
  local DSMAYAINS_port=${DSMAYAINS_VAL[WEB_PORT]} DSMAYAINS_listen DSMAYAINS_a
  if [[ ${DSMAYAINS_VAL[INTERFACES]} == all ]]; then
    DSMAYAINS_listen="    listen $DSMAYAINS_port;"
    [[ ! -e /proc/net/if_inet6 ]] || DSMAYAINS_listen+=$'\n'"    listen [::]:$DSMAYAINS_port;"
  else
    DSMAYAINS_listen="    listen 127.0.0.1:$DSMAYAINS_port;"
    [[ ! -e /proc/net/if_inet6 ]] || DSMAYAINS_listen+=$'\n'"    listen [::1]:$DSMAYAINS_port;"
    while read -r DSMAYAINS_a; do
      [[ -n $DSMAYAINS_a ]] || continue
      if [[ $DSMAYAINS_a == *:* ]]; then DSMAYAINS_listen+=$'\n'"    listen [$DSMAYAINS_a]:$DSMAYAINS_port;"
      else DSMAYAINS_listen+=$'\n'"    listen $DSMAYAINS_a:$DSMAYAINS_port;"; fi
    done <<<"$(listen_addresses)"
  fi
  cat <<EOF
# Generated by install-deepseek-maya.sh; changes are overwritten on re-run.
# The API key is demanded by Maya itself, for everything but its web page and /health.

server {
$DSMAYAINS_listen
    server_name _;

    # Pictures and files are sent inline.
    client_max_body_size 256m;
    # Streamed answers; long generations and long waits for a free slot.
    proxy_buffering off;
    proxy_read_timeout 3660s;
    proxy_send_timeout 3660s;
    # Maya refuses a POST whose Origin does not equal the Host header, port included.
    proxy_set_header Host \$http_host;
    proxy_set_header X-Forwarded-Proto \$scheme;

    location / {
        proxy_pass http://127.0.0.1:${DSMAYAINS_VAL[MAYA_PORT]};
    }

    # Maya's port is set by the installer: changing it through the page is refused (reading
    # it is not).
    location ~ ^/api/port/*\$ {
        limit_except GET {
            deny all;
        }
        proxy_pass http://127.0.0.1:${DSMAYAINS_VAL[MAYA_PORT]};
    }
}
EOF
}

write_nginx() {
  info "Writing nginx site configuration"
  nginx_site > "$DSMAYAINS_NGINX_SITE"
  chmod 0644 "$DSMAYAINS_NGINX_SITE"
  ln -sfn "$DSMAYAINS_NGINX_SITE" "$DSMAYAINS_NGINX_LINK"
  if ! nginx -t 2>&1; then
    # Do not leave a broken site enabled: it would stop other sites from being reloaded.
    rm -f "$DSMAYAINS_NGINX_LINK"
    die "nginx configuration test failed; the site $DSMAYAINS_APP_NAME was disabled again (see $DSMAYAINS_NGINX_SITE)"
  fi
}

start_services() {
  local DSMAYAINS_u
  info "Starting services"
  systemctl daemon-reload
  systemctl enable "$DSMAYAINS_UNIT" nginx.service
  systemctl reset-failed "$DSMAYAINS_UNIT" 2>/dev/null || true
  # The start waits for units this one is ordered after while they are being started.
  for DSMAYAINS_u in $DSMAYAINS_PLAMO_UNITS; do
    [[ $(systemctl show -p ActiveState --value "$DSMAYAINS_u" 2>/dev/null || true) != activating ]] \
      || info "$DSMAYAINS_u is still starting (loading its model); $DSMAYAINS_UNIT is started when it has finished"
  done
  systemctl restart "$DSMAYAINS_UNIT" || {
    journalctl -u "$DSMAYAINS_UNIT" -n 30 --no-pager >&2 || true
    die "failed to start $DSMAYAINS_UNIT"
  }
  if systemctl is-active --quiet nginx.service; then
    systemctl reload nginx.service
  else
    systemctl start nginx.service
  fi
}

# --------------------------------------------------------------------- ufw

ufw_active() {
  local DSMAYAINS_status
  command -v ufw >/dev/null 2>&1 || return 1
  DSMAYAINS_status=$(ufw status 2>/dev/null) || return 1
  grep -q '^Status: active$' <<<"$DSMAYAINS_status"
}

# Print the ufw rules needed for the web server: PORT, or PORT@INTERFACE when the
# interfaces are restricted.  Maya itself listens on 127.0.0.1 only.
ufw_wanted_rules() {
  local DSMAYAINS_ifc DSMAYAINS_p=${DSMAYAINS_VAL[WEB_PORT]}
  if [[ ${DSMAYAINS_VAL[INTERFACES]} == all ]]; then
    echo "$DSMAYAINS_p"
  else
    for DSMAYAINS_ifc in ${DSMAYAINS_VAL[INTERFACES]//,/ }; do echo "$DSMAYAINS_p@$DSMAYAINS_ifc"; done
  fi
}

# Print the wanted rules that ufw does not allow yet (a rule for all interfaces covers
# every interface).
ufw_closed_ports() {
  local DSMAYAINS_status DSMAYAINS_r DSMAYAINS_p DSMAYAINS_ifc
  DSMAYAINS_status=$(ufw status 2>/dev/null || true)
  while read -r DSMAYAINS_r; do
    [[ -n $DSMAYAINS_r ]] || continue
    DSMAYAINS_p=${DSMAYAINS_r%%@*}
    grep -Eq "^$DSMAYAINS_p(/tcp)?[[:space:]]+ALLOW" <<<"$DSMAYAINS_status" && continue
    if [[ $DSMAYAINS_r == *@* ]]; then
      DSMAYAINS_ifc=${DSMAYAINS_r#*@}
      grep -Eq "^$DSMAYAINS_p(/tcp)? on ${DSMAYAINS_ifc//./\\.}[[:space:]]+ALLOW" <<<"$DSMAYAINS_status" && continue
    fi
    echo "$DSMAYAINS_r"
  done <<<"$(ufw_wanted_rules)"
}

# Human-readable form of rules: "58080/tcp, 58080/tcp on bond0".
ufw_rules_text() {
  local DSMAYAINS_r DSMAYAINS_text=""
  for DSMAYAINS_r in "$@"; do
    if [[ $DSMAYAINS_r == *@* ]]; then DSMAYAINS_text+="${DSMAYAINS_text:+, }${DSMAYAINS_r%%@*}/tcp on ${DSMAYAINS_r#*@}"
    else DSMAYAINS_text+="${DSMAYAINS_text:+, }$DSMAYAINS_r/tcp"; fi
  done
  echo "$DSMAYAINS_text"
}

# ufw arguments for a rule (used with "ufw" and "ufw delete").
ufw_rule_args() {
  if [[ $1 == *@* ]]; then
    echo "allow in on ${1#*@} to any port ${1%%@*} proto tcp"
  else
    echo "allow ${1}/tcp"
  fi
}

# Ask about ufw together with the other questions.  configure_ufw asks again only if
# this was not answered (e.g. ufw was enabled after the questions).
prompt_ufw() {
  local DSMAYAINS_ports
  [[ -z $DSMAYAINS_OPEN_PORTS && $DSMAYAINS_INTERACTIVE == yes && $DSMAYAINS_ASSUME_YES != yes ]] || return 0
  ufw_active || return 0
  DSMAYAINS_ports=$(ufw_closed_ports | paste -sd' ' -)
  [[ -n $DSMAYAINS_ports ]] || return 0
  # shellcheck disable=SC2086
  if confirm "ufw is active. Allow incoming $(ufw_rules_text $DSMAYAINS_ports)?"; then
    DSMAYAINS_OPEN_PORTS=yes
  else
    DSMAYAINS_OPEN_PORTS=no
  fi
}

ufw_label() {
  local DSMAYAINS_ports
  if ! ufw_active; then echo "no (ufw is not active)"; return 0; fi
  DSMAYAINS_ports=$(ufw_closed_ports | paste -sd' ' -)
  # shellcheck disable=SC2086
  DSMAYAINS_ports=$(ufw_rules_text $DSMAYAINS_ports)
  if [[ -z $DSMAYAINS_ports ]]; then echo "no (already allowed)"
  elif [[ $DSMAYAINS_OPEN_PORTS == yes || ( -z $DSMAYAINS_OPEN_PORTS && $DSMAYAINS_ASSUME_YES == yes ) ]]; then echo "yes ($DSMAYAINS_ports)"
  elif [[ $DSMAYAINS_OPEN_PORTS == no ]]; then echo "no ($DSMAYAINS_ports stay closed)"
  else echo "ask later ($DSMAYAINS_ports)"
  fi
}

configure_ufw() {
  local DSMAYAINS_ports DSMAYAINS_p DSMAYAINS_wanted DSMAYAINS_kept=""
  DSMAYAINS_UFW_RULES=${DSMAYAINS_SAVED[UFW_RULES]:-}
  ufw_active || return 0
  # Remove rules this installer added earlier that are no longer wanted (another port,
  # or a rule for all interfaces after restricting the interfaces).
  DSMAYAINS_wanted=" $(ufw_wanted_rules | paste -sd' ' -) "
  for DSMAYAINS_p in $DSMAYAINS_UFW_RULES; do
    if [[ $DSMAYAINS_wanted == *" $DSMAYAINS_p "* ]]; then
      DSMAYAINS_kept+="${DSMAYAINS_kept:+ }$DSMAYAINS_p"
    else
      # shellcheck disable=SC2046
      ufw delete $(ufw_rule_args "$DSMAYAINS_p") >/dev/null 2>&1 || true
      info "Removed the ufw rule for $(ufw_rules_text "$DSMAYAINS_p") added by a previous installation"
    fi
  done
  DSMAYAINS_UFW_RULES=$DSMAYAINS_kept
  DSMAYAINS_ports=$(ufw_closed_ports | paste -sd' ' -)
  if [[ -z $DSMAYAINS_ports ]]; then
    info "ufw already allows the required port(s)"
    return 0
  fi
  # shellcheck disable=SC2086
  if [[ $DSMAYAINS_OPEN_PORTS == yes ]] ||
     { [[ -z $DSMAYAINS_OPEN_PORTS ]] && confirm "ufw is active. Allow incoming $(ufw_rules_text $DSMAYAINS_ports)?"; }; then
    for DSMAYAINS_p in $DSMAYAINS_ports; do
      # shellcheck disable=SC2046
      ufw $(ufw_rule_args "$DSMAYAINS_p") comment "$DSMAYAINS_APP_NAME" >/dev/null
      [[ " $DSMAYAINS_UFW_RULES " == *" $DSMAYAINS_p "* ]] || DSMAYAINS_UFW_RULES=${DSMAYAINS_UFW_RULES:+$DSMAYAINS_UFW_RULES }$DSMAYAINS_p
    done
    # shellcheck disable=SC2086
    info "Allowed $(ufw_rules_text $DSMAYAINS_ports) in ufw"
  else
    # shellcheck disable=SC2086
    warn "ufw is active and $(ufw_rules_text $DSMAYAINS_ports) were not allowed; other hosts cannot connect"
  fi
}

save_config() {
  local DSMAYAINS_key
  install -d -m 0755 "$DSMAYAINS_CONF_DIR"
  {
    echo "# Written by install-deepseek-maya.sh; used as defaults on re-run and by --uninstall."
    for DSMAYAINS_key in $DSMAYAINS_KEYS; do printf "%s='%s'\n" "$DSMAYAINS_key" "${DSMAYAINS_VAL[$DSMAYAINS_key]}"; done
    printf "UFW_RULES='%s'\n" "$DSMAYAINS_UFW_RULES"
  } > "$DSMAYAINS_CONF_FILE.tmp"
  chmod 0644 "$DSMAYAINS_CONF_FILE.tmp"
  mv -f "$DSMAYAINS_CONF_FILE.tmp" "$DSMAYAINS_CONF_FILE"
}

# -------------------------------------------------------------------- tests

# http_code URL [curl options...]: print the HTTP status of a GET.
http_code() {
  local DSMAYAINS_url=$1
  shift
  curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$@" "$DSMAYAINS_url" || true
}

# Maya's server opens its port only after the engine is ready; /health then says
# "status": "ok" and "unloaded": false.
wait_health() {
  local DSMAYAINS_url="http://127.0.0.1:${DSMAYAINS_VAL[MAYA_PORT]}/health" DSMAYAINS_start DSMAYAINS_body="" DSMAYAINS_effort
  info "Waiting for Maya to load the model (up to ${DSMAYAINS_HEALTH_TIMEOUT}s; a start takes minutes)"
  DSMAYAINS_start=$SECONDS
  while :; do
    DSMAYAINS_body=$(curl -s --fail --max-time 5 "$DSMAYAINS_url" 2>/dev/null || true)
    if [[ -n $DSMAYAINS_body && $(json_get - status <<<"$DSMAYAINS_body") == ok && $(json_get - unloaded <<<"$DSMAYAINS_body") == false ]]; then
      break
    fi
    # Restart=on-failure would hide a crash; any restart or inactive state is a failure.
    if [[ $(systemctl show -p ActiveState --value "$DSMAYAINS_UNIT") != active ||
          $(systemctl show -p NRestarts --value "$DSMAYAINS_UNIT") != 0 ]]; then
      journalctl -u "$DSMAYAINS_UNIT" -n 40 --no-pager >&2 || true
      die "Maya is not running (see journalctl -u $DSMAYAINS_UNIT and $(maya_log))"
    fi
    if ((SECONDS - DSMAYAINS_start > DSMAYAINS_HEALTH_TIMEOUT)); then
      journalctl -u "$DSMAYAINS_UNIT" -n 40 --no-pager >&2 || true
      die "Maya did not become ready within ${DSMAYAINS_HEALTH_TIMEOUT}s"
    fi
    sleep 5
  done
  DSMAYAINS_MODEL_ID=$(json_get - model <<<"$DSMAYAINS_body")
  DSMAYAINS_N_CTX=$(json_get - max_context <<<"$DSMAYAINS_body")
  DSMAYAINS_effort=$(json_get - defaults reasoning_effort <<<"$DSMAYAINS_body")
  info "Maya is ready ($((SECONDS - DSMAYAINS_start))s): model ${DSMAYAINS_MODEL_ID:-unknown}, context ${DSMAYAINS_N_CTX:-unknown}, thinking ${DSMAYAINS_effort:-unknown} (set: $(thinking_label))"
}

# expect_code DESCRIPTION EXPECTED URL [curl options...]
expect_code() {
  local DSMAYAINS_what=$1 DSMAYAINS_want=$2 DSMAYAINS_got
  shift 2
  DSMAYAINS_got=$(http_code "$@")
  [[ $DSMAYAINS_got == "$DSMAYAINS_want" ]] || die "test failed: $DSMAYAINS_what: HTTP ${DSMAYAINS_got:-none}, expected $DSMAYAINS_want"
  info "Test passed: $DSMAYAINS_what (HTTP $DSMAYAINS_got)"
}

# The thinking level a request gets when it names none is the configuration's (shown by
# /health), unless a holder of the API key saved one for all users in the settings of the
# web page: Maya keeps that beside the configuration (maya-<name>.shared-settings.json), lets it
# take the place of the configuration's, and reports it in GET /settings ("defaults"), not
# in /health.  It was saved on purpose and the file holds other settings too, so it is left
# alone and only reported.  Maya stores a word (none, auto, low, ... max), never a number;
# for DeepSeek medium is the same level as high, and xhigh the same as max.
thinking_word() {
  case ${1,,} in
    medium) echo high ;;
    xhigh) echo max ;;
    *) echo "${1,,}" ;;
  esac
}

check_thinking() {  # check_thinking BASE-URL AUTH-HEADER
  local DSMAYAINS_out DSMAYAINS_shared
  DSMAYAINS_out=$(curl -s --fail --max-time 20 -H "$2" "$1/settings" 2>/dev/null || true)
  if [[ -z $DSMAYAINS_out ]]; then
    warn "cannot read $1/settings: not checked whether a thinking level saved in the settings of the web page takes the place of --thinking ${DSMAYAINS_VAL[THINKING]}"
    return 0
  fi
  DSMAYAINS_shared=$(json_get - defaults reasoning_effort <<<"$DSMAYAINS_out")
  if [[ -n $DSMAYAINS_shared && $(thinking_word "$DSMAYAINS_shared") != "$(thinking_word "${DSMAYAINS_VAL[THINKING]}")" ]]; then
    warn "the thinking level '$DSMAYAINS_shared' was saved in the settings of the web page and takes the place of --thinking ${DSMAYAINS_VAL[THINKING]} for requests that name none; clear it in the page's settings (with the API key), or delete $(maya_tree)/$(maya_name).shared-settings.json and restart $DSMAYAINS_UNIT"
  fi
}

smoke_test() {
  local DSMAYAINS_base="http://127.0.0.1:${DSMAYAINS_VAL[WEB_PORT]}" DSMAYAINS_auth DSMAYAINS_out DSMAYAINS_code DSMAYAINS_ctx
  wait_health
  DSMAYAINS_auth="Authorization: Bearer $DSMAYAINS_API_KEY"
  info "Testing through the web server (port ${DSMAYAINS_VAL[WEB_PORT]})"
  expect_code "/health" 200 "$DSMAYAINS_base/health"
  expect_code "web page" 200 "$DSMAYAINS_base/"
  expect_code "management path /status without the API key is refused" 401 "$DSMAYAINS_base/status"
  expect_code "management path /status with the API key" 200 "$DSMAYAINS_base/status" -H "$DSMAYAINS_auth"
  expect_code "/metrics (web page) without the API key is refused" 401 "$DSMAYAINS_base/metrics"
  expect_code "/v1/models (agents) without the API key is refused" 401 "$DSMAYAINS_base/v1/models"
  expect_code "/v1/chat/completions without the API key is refused" 401 "$DSMAYAINS_base/v1/chat/completions" \
    -H 'Content-Type: application/json' -d '{}'
  # The body names no port: should the request reach Maya after all, Maya refuses it (400).
  expect_code "a change of Maya's port is refused by the web server, also with the API key" 403 "$DSMAYAINS_base/api/port" \
    -H "$DSMAYAINS_auth" -H 'Content-Type: application/json' -d '{}'
  DSMAYAINS_out=$(curl -s --fail --max-time 20 -H "$DSMAYAINS_auth" "$DSMAYAINS_base/v1/models") || die "test failed: /v1/models with the API key"
  DSMAYAINS_ctx=$(json_get - data 0 context_length <<<"$DSMAYAINS_out")
  [[ $DSMAYAINS_ctx == "${DSMAYAINS_VAL[CTX_SIZE]}" ]] \
    || die "test failed: /v1/models reports the context size ${DSMAYAINS_ctx:-none}, expected ${DSMAYAINS_VAL[CTX_SIZE]}"
  info "Test passed: /v1/models reports the context size $DSMAYAINS_ctx"
  info "Requesting a short chat completion with the API key"
  DSMAYAINS_out=$(curl -s -w '\n%{http_code}' --max-time 900 -H 'Content-Type: application/json' -H "$DSMAYAINS_auth" \
    -d "{\"model\": \"${DSMAYAINS_MODEL_ID:-$DSMAYAINS_MODEL_NAME}\", \"messages\": [{\"role\": \"user\", \"content\": \"Say hello.\"}], \"max_tokens\": 32}" \
    "$DSMAYAINS_base/v1/chat/completions") || die "cannot connect to the web server on port ${DSMAYAINS_VAL[WEB_PORT]}"
  DSMAYAINS_code=${DSMAYAINS_out##*$'\n'}; DSMAYAINS_out=${DSMAYAINS_out%$'\n'*}
  [[ $DSMAYAINS_code == 200 ]] || die "chat completion test failed (HTTP $DSMAYAINS_code): ${DSMAYAINS_out:0:500}"
  info "Test passed: chat completion (HTTP 200)"
  check_thinking "$DSMAYAINS_base" "$DSMAYAINS_auth"
}

# Offer to delete the model files of other quantizations: only their own folders,
# models/DeepSeek-V4.1-Flash-1214-Maya-GGUF/<Maya's> and
# models/DeepSeek-V4.1-Flash-1214-GGUF/<Unsloth's>.  What the quantizations share (dspark/,
# vision/, Engram-Q6_K/ beside those folders, refusal-directions/) is kept; shared files are
# hard links, so deleting one folder does not break another.  A folder that a symbolic link
# elsewhere under models/ points into is kept.  Asked only interactively: --yes does not
# delete downloads.
cleanup_old_models() {
  local DSMAYAINS_base="${DSMAYAINS_VAL[DESTDIR]}/models" DSMAYAINS_q DSMAYAINS_dir
  [[ $DSMAYAINS_INTERACTIVE == yes ]] || return 0
  for DSMAYAINS_q in $DSMAYAINS_QUANTS; do
    [[ $DSMAYAINS_q != "${DSMAYAINS_VAL[QUANT]}" ]] || continue
    DSMAYAINS_dir="$DSMAYAINS_base/$(quant_field 3 "$DSMAYAINS_q")"
    [[ -d $DSMAYAINS_dir && ! -L $DSMAYAINS_dir ]] || continue
    if [[ -n $(find "$DSMAYAINS_base" -path "$DSMAYAINS_dir" -prune -o -type l -lname "$DSMAYAINS_dir/*" -print -quit 2>/dev/null) ]]; then
      warn "the model files of $DSMAYAINS_q in $DSMAYAINS_dir are used by another folder through symbolic links; not offered for deletion"
      continue
    fi
    if ask_yn "Delete the unused model files of $DSMAYAINS_q ($(du -sh "$DSMAYAINS_dir" 2>/dev/null | cut -f1))?" n; then
      rm -rf --one-file-system "${DSMAYAINS_dir:?}"
      info "Deleted the model files of $DSMAYAINS_q"
    fi
  done
}

finish() {
  local DSMAYAINS_ip DSMAYAINS_host DSMAYAINS_tp DSMAYAINS_layout=""
  # What the configuration says now: the tuning may have changed the grouping of the GPUs.
  if [[ $(gpu_count) != 1 ]]; then
    DSMAYAINS_tp=$(config_arg "$(maya_config)" --tp)
    if [[ ${DSMAYAINS_tp:-1} == 1 ]]; then DSMAYAINS_layout=" (layer split)"; else DSMAYAINS_layout=" (tensor parallel, --tp $DSMAYAINS_tp)"; fi
  fi
  DSMAYAINS_ip=$(listen_addresses | sed -n '1p')
  [[ -n $DSMAYAINS_ip ]] || DSMAYAINS_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  [[ $DSMAYAINS_ip != *:* ]] || DSMAYAINS_ip="[$DSMAYAINS_ip]"
  DSMAYAINS_host="${DSMAYAINS_ip:-<this host>}:${DSMAYAINS_VAL[WEB_PORT]}"
  cat <<EOF

$DSMAYAINS_MODEL (${DSMAYAINS_VAL[QUANT]}) with Project Maya $DSMAYAINS_MAYA_VERSION is installed.
  Web chat        : http://$DSMAYAINS_host/
  OpenAI API      : http://$DSMAYAINS_host/v1     (/v1/chat/completions, /v1/responses, /v1/models)
  Anthropic API   : http://$DSMAYAINS_host        (/v1/messages)
  Model name      : ${DSMAYAINS_MODEL_ID:-see /v1/models}
  GPUs            : $(gpu_label)$DSMAYAINS_layout
  Context         : ${DSMAYAINS_N_CTX:-${DSMAYAINS_VAL[CTX_SIZE]}} tokens
  Thinking        : $(thinking_label) (when a request names no level)
  Services        : $DSMAYAINS_UNIT, nginx.service
  Logs            : journalctl -u $DSMAYAINS_UNIT
                    $(maya_log)
  Settings        : $DSMAYAINS_CONF_FILE
  API key         : required for the web chat page, coding agents and management
                    sudo sed -n 's/^MAYA_API_KEY=//p' $DSMAYAINS_ENV_FILE
                    (web page: enter it under Settings > Connect your tools, once
                    in each browser; coding agents: give it as their API key)
EOF
  echo
}

do_install() {
  load_saved_config
  resolve_values
  require_gpu
  prompt_values
  validate
  prompt_gpus
  prompt_multi_gpu
  prompt_interfaces
  prompt_ufw
  show_summary
  preflight
  install_packages
  ensure_user
  prepare_destdir
  stop_service
  disable_exclusive_units
  gpu_busy_check
  install_maya
  write_key_files
  setup_maya
  set_gpu_layout
  calibrate_maya
  set_thinking
  remove_other_configs
  write_unit
  write_logrotate
  write_nginx
  [[ -n ${DSMAYAINS_SAVED[DESTDIR]:-} && ${DSMAYAINS_SAVED[DESTDIR]} != "${DSMAYAINS_VAL[DESTDIR]}" ]] \
    && warn "the previous installation directory ${DSMAYAINS_SAVED[DESTDIR]} is no longer used; remove it manually if not needed"
  start_services
  configure_ufw
  save_config
  smoke_test
  cleanup_old_models
  finish
}

# -------------------------------------------------------------- uninstall

do_uninstall() {
  local DSMAYAINS_destdir DSMAYAINS_user DSMAYAINS_p DSMAYAINS_rules DSMAYAINS_x DSMAYAINS_n=0
  load_saved_config
  DSMAYAINS_destdir=${DSMAYAINS_ARG[DESTDIR]:-${DSMAYA_DESTDIR:-${DSMAYAINS_SAVED[DESTDIR]:-${DSMAYAINS_DEFAULT[DESTDIR]}}}}
  DSMAYAINS_destdir=${DSMAYAINS_destdir%/}
  DSMAYAINS_user=${DSMAYAINS_ARG[USER]:-${DSMAYA_USER:-${DSMAYAINS_SAVED[USER]:-${DSMAYAINS_DEFAULT[USER]}}}}
  cat <<EOF
This will stop and remove the $DSMAYAINS_MODEL / Project Maya service and delete:
  $DSMAYAINS_UNIT_DIR/$DSMAYAINS_UNIT
  $DSMAYAINS_NGINX_SITE (and the link in sites-enabled)
  $DSMAYAINS_LOGROTATE_FILE
  $DSMAYAINS_CONF_DIR (including the API key)
  $DSMAYAINS_destdir (Maya, its engine and all downloaded model files)
EOF
  confirm "Uninstall $DSMAYAINS_MODEL / Project Maya?" || die "aborted (use --yes to uninstall non-interactively)"

  info "Stopping the service"
  if service_exists "$DSMAYAINS_UNIT"; then
    systemctl disable --now "$DSMAYAINS_UNIT" 2>/dev/null || true
    rm -f "${DSMAYAINS_UNIT_DIR:?}/$DSMAYAINS_UNIT"
  fi
  systemctl daemon-reload
  systemctl reset-failed "$DSMAYAINS_UNIT" 2>/dev/null || true

  info "Removing nginx site"
  rm -f "$DSMAYAINS_NGINX_LINK" "$DSMAYAINS_NGINX_SITE"
  if command -v nginx >/dev/null && systemctl is-active --quiet nginx.service; then
    if nginx -t >/dev/null 2>&1; then
      systemctl reload nginx.service
    else
      warn "nginx configuration test failed; nginx was not reloaded"
    fi
  fi
  rm -f "$DSMAYAINS_LOGROTATE_FILE"

  DSMAYAINS_rules=${DSMAYAINS_SAVED[UFW_RULES]:-}
  if [[ -n $DSMAYAINS_rules ]] && command -v ufw >/dev/null; then
    for DSMAYAINS_p in $DSMAYAINS_rules; do
      # shellcheck disable=SC2046
      if ufw delete $(ufw_rule_args "$DSMAYAINS_p") >/dev/null 2>&1; then
        info "Removed the ufw rule for $(ufw_rules_text "$DSMAYAINS_p")"
      fi
    done
  fi

  if [[ -d $DSMAYAINS_destdir ]]; then
    if [[ -e $DSMAYAINS_destdir/$DSMAYAINS_MARKER ]]; then
      info "Removing $DSMAYAINS_destdir"
      rm -rf --one-file-system "${DSMAYAINS_destdir:?}"
    else
      warn "$DSMAYAINS_destdir does not look like a $DSMAYAINS_APP_NAME installation; not removed"
    fi
  fi
  rm -rf "${DSMAYAINS_CONF_DIR:?}"

  cat <<EOF

$DSMAYAINS_MODEL / Project Maya was uninstalled.
The apt packages (cuda-toolkit-13, nginx-full, ...) and the service user $DSMAYAINS_user were kept.
Remove them manually if they are no longer needed, e.g.:
  sudo userdel $DSMAYAINS_user
EOF
  for DSMAYAINS_x in $DSMAYAINS_EXCLUSIVE_UNITS; do
    service_exists "$DSMAYAINS_x" || continue
    if systemctl is-enabled --quiet "$DSMAYAINS_x" 2>/dev/null; then continue; fi
    DSMAYAINS_n=$((DSMAYAINS_n + 1))
    cat <<EOF
$DSMAYAINS_x is installed but not enabled (installing $DSMAYAINS_APP_NAME stops and disables it).  To use it again:
  sudo systemctl enable --now ${DSMAYAINS_x%.service}
EOF
  done
  ((DSMAYAINS_n < 2)) || echo "Enable only one of them: they do not run at the same time."
}

main() {
  parse_args "$@"
  check_platform
  trap cleanup_tmp EXIT
  if [[ $DSMAYAINS_ACTION == uninstall ]]; then
    do_uninstall
  else
    do_install
  fi
}

# Not run when the file is sourced (for tests).
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
