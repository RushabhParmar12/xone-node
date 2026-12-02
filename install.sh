#!/usr/bin/env bash
# One-command installer for xone-node
#
#   curl -fsSL https://raw.githubusercontent.com/<OWNER>/xone-node/main/install.sh | bash -s -- \
#     --name my-node --port 30303 --rpcport 8545 --mode snap start
#
# Options (all optional):
#   --name NAME            node name (default: <hostname>-xone)
#   --port N               P2P port (default 30303)
#   --rpcport N            JSON-RPC port, bound to 127.0.0.1 (default 8545)
#   --authrpc-port N       Engine API port, bound to 127.0.0.1 (default 8551)
#   --mode full|snap       sync mode (default snap)
#   --dir PATH             install folder (default /root/xone-node)
#   --branch NAME          git branch (default main)
#   --static-peers ENODES  comma-separated enode:// URLs to always connect to
#   --repo URL             git URL to clone (default: DEFAULT_REPO_URL below)
# Command (last argument):
#   start                  setup + start the node (default)
#   setup                  setup only, don't start
set -euo pipefail

# Git URL of this repo. Set it once before publishing (or pass --repo URL).
DEFAULT_REPO_URL="https://github.com/<OWNER>/xone-node.git"

main() {
  local REPO_URL="$DEFAULT_REPO_URL"
  local SCRIPT="xone.sh"
  local DIR="/root/xone-node" BRANCH="main" CMD="start"
  local NAME="" PORT="" RPCPORT="" AUTHRPC="" MODE="" STATIC=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --name) NAME="$2"; shift 2 ;;
      --port) PORT="$2"; shift 2 ;;
      --rpcport) RPCPORT="$2"; shift 2 ;;
      --authrpc-port) AUTHRPC="$2"; shift 2 ;;
      --wsport) echo "note: --wsport is not used (WebSocket is off)"; shift 2 ;;
      --mode) MODE="$2"; shift 2 ;;
      --dir) DIR="$2"; shift 2 ;;
      --branch) BRANCH="$2"; shift 2 ;;
      --static-peers) STATIC="$2"; shift 2 ;;
      --repo) REPO_URL="$2"; shift 2 ;;
      start|setup) CMD="$1"; shift ;;
      -h|--help) echo "Usage: install.sh [--name N] [--port N] [--rpcport N] [--mode full|snap] [--dir PATH] [start|setup]"; return 0 ;;
      *) echo "Unknown option: $1"; return 1 ;;
    esac
  done

  for p in "$PORT" "$RPCPORT" "$AUTHRPC"; do
    [ -z "$p" ] || [[ "$p" =~ ^[0-9]+$ ]] || { echo "Invalid port: $p"; return 1; }
  done
  [ -z "$MODE" ] || [[ "$MODE" =~ ^(full|snap)$ ]] || { echo "--mode must be full or snap"; return 1; }
  [ -z "$NAME" ] || [[ "$NAME" =~ ^[A-Za-z0-9_-]{3,50}$ ]] || { echo "--name: 3-50 letters, digits, - or _"; return 1; }
  [[ "$REPO_URL" == *"<OWNER>"* ]] && { echo "Set DEFAULT_REPO_URL in install.sh (or pass --repo URL)"; return 1; }
  [ -n "$NAME" ] || NAME="$(hostname -s)-xone"

  echo "==> Installing xone-node into $DIR"
  if ! command -v git >/dev/null; then apt-get update -qq && apt-get install -y -qq git; fi
  if [ -d "$DIR/.git" ]; then
    git -C "$DIR" pull --ff-only
  else
    git clone -q -b "$BRANCH" "$REPO_URL" "$DIR"
  fi
  cd "$DIR"
  git config core.fileMode false   # local chmod must not block future git pull
  chmod +x "$SCRIPT" tools/*.sh 2>/dev/null || true
  sed -i 's/\r$//' "$SCRIPT" config.env.example tools/*.sh 2>/dev/null || true

  ./"$SCRIPT" setup -y

  set_cfg() { [ -z "$2" ] && return 0
    if grep -q "^$1=" config.env; then sed -i "s|^$1=.*|$1=$2|" config.env; else echo "$1=$2" >> config.env; fi; }
  set_cfg NODE_NAME "$NAME"
  set_cfg P2P_PORT "$PORT"
  set_cfg RPC_PORT "$RPCPORT"
  set_cfg AUTHRPC_PORT "$AUTHRPC"
  set_cfg SYNC_MODE "$MODE"
  set_cfg STATIC_PEERS "$STATIC"
  echo "==> config.env:"; grep -E '^(NODE_NAME|SYNC_MODE|P2P_PORT|RPC_PORT|AUTHRPC_PORT|STATIC_PEERS)=' config.env | sed 's/^/    /'

  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    local p2p; p2p=$(grep -E '^P2P_PORT=' config.env | cut -d= -f2); p2p=${p2p:-30303}
    ufw allow "$p2p"/tcp >/dev/null && ufw allow "$p2p"/udp >/dev/null && echo "==> Opened P2P port $p2p in ufw"
  fi

  if [ "$CMD" = start ]; then
    ./"$SCRIPT" start
    echo
    echo "Done. Useful commands (run in $DIR):"
  else
    echo
    echo "Setup done. Start with:  cd $DIR && ./$SCRIPT start"
  fi
  echo "  ./$SCRIPT status            sync progress"
  echo "  ./$SCRIPT logs              live log"
  echo "  ./$SCRIPT attach            console"
  echo "  ./$SCRIPT account create    node address for a masternode"
}

main "$@"
