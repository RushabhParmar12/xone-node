#!/usr/bin/env bash
# xone.sh - run an XDC xOne (xOneGo) node on Apothem in Docker
# Run ./xone.sh help for usage.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$ROOT/config.env"
BIN="$ROOT/bin/xone"
KEYTOOL="$ROOT/bin/geth-keytool"
FLAGS_CACHE="$ROOT/bin/.xone-help"
DATA="$ROOT/data"
LOGS="$ROOT/logs"

# ---------- output helpers ----------
if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else G='' R='' Y='' B='' N=''; fi
info() { echo "${B}==>${N} $*"; }
ok()   { echo "  ${G}OK${N}   $*"; }
warn() { echo "  ${Y}WARN${N} $*"; }
die()  { echo "  ${R}ERROR${N} $*" >&2; exit 1; }
confirm() {
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  read -r -p "$1 [y/N] " a; [[ "$a" =~ ^[Yy]$ ]]
}

# ---------- config ----------
load_config() {
  [ -f "$CONFIG" ] || die "config.env not found. Run: ./xone.sh setup"
  # shellcheck disable=SC1090
  source "$CONFIG"
  : "${NODE_NAME:?set NODE_NAME in config.env}"
  NETWORK="${NETWORK:-apothem}"; SYNC_MODE="${SYNC_MODE:-snap}"
  P2P_PORT="${P2P_PORT:-30303}"; RPC_PORT="${RPC_PORT:-8545}"; AUTHRPC_PORT="${AUTHRPC_PORT:-8551}"
  RPC_APIS="${RPC_APIS:-eth,net,web3,txpool,XDPoS}"
  STOP_TIMEOUT="${STOP_TIMEOUT:-300}"; RUNTIME_IMAGE="${RUNTIME_IMAGE:-ubuntu:24.04}"
  ETHSTATS="${ETHSTATS:-}"; EXTRA_FLAGS="${EXTRA_FLAGS:-}"
  VALIDATOR="${VALIDATOR:-false}"; COINBASE="${COINBASE:-}"
  SEED_RPC="${SEED_RPC:-https://rpc.apothem.network}"
  BOOTNODES="${BOOTNODES:-}"; EXTERNAL_IP="${EXTERNAL_IP:-}"; STATIC_PEERS="${STATIC_PEERS:-}"
  [ "$NETWORK" = apothem ] || die "this script supports NETWORK=apothem only (got '$NETWORK')"
  CONTAINER="xone-${NETWORK}"; CHAIN_ID=0x33
  RPC_URL="http://127.0.0.1:${RPC_PORT}"
}

is_running() { docker ps --format '{{.Names}}' | grep -qx "$CONTAINER"; }
exists()     { docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER"; }
rpc_at() { # rpc_at URL method [params]
  curl -s -m 15 -X POST -H 'Content-Type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"method\":\"$2\",\"params\":${3:-[]},\"id\":1}" "$1"
}
rpc() { rpc_at "$RPC_URL" "$@"; }
hex2dec() { [ -n "$1" ] && [ "$1" != null ] && printf '%d' "$1" || echo "-"; }
set_config() {
  if grep -q "^$1=" "$CONFIG"; then sed -i "s|^$1=.*|$1=$2|" "$CONFIG"
  else printf '%s=%s\n' "$1" "$2" >> "$CONFIG"; fi
}
keystore_addr() { local f; f=$(ls "$DATA/keystore"/UTC--* 2>/dev/null | head -1); [ -n "$f" ] && echo "0x${f##*--}"; }
chain_mb() { du -smc "$DATA"/chaindata* "$DATA"/chainstate* 2>/dev/null | tail -1 | cut -f1; }
to_xdc() { echo "xdc${1#0x}"; }
in_image() { docker run --rm -v "$BIN:/usr/local/bin/xone:ro" -v "$KEYTOOL:/usr/local/bin/geth:ro" -v "$DATA:/data" "$RUNTIME_IMAGE" "$@"; }
# supports FLAG -> true if 'xone --help' mentions it (help text cached at setup)
supports() { [ -s "$FLAGS_CACHE" ] && grep -q -- "$1" "$FLAGS_CACHE"; }
port_busy() { ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1\$"; }

download() { # download URL DEST SHA256 LABEL
  if [ -f "$2" ] && [ "${FORCE:-0}" != 1 ]; then ok "$4 already present (setup --force to re-download)"
  else
    curl -fL --progress-bar -o "$2.tmp" "$1" || die "download failed: $1"
    mv "$2.tmp" "$2"; chmod +x "$2"
  fi
  local sum; sum=$(sha256sum "$2" | cut -d' ' -f1)
  if [ -n "$3" ]; then [ "$sum" = "$3" ] && ok "$4 sha256 matches" || die "$4 sha256 mismatch: got $sum expected $3 (new release on the mirror? update the hash in config.env)"
  else warn "$4: no sha256 pinned; downloaded sha256 = $sum"; fi
}

# ---------- commands ----------
cmd_setup() {
  info "Checking requirements"
  [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] || die "Linux x86_64 only"
  for t in curl jq; do
    if command -v "$t" >/dev/null; then ok "$t"; else
      warn "$t missing"; confirm "Install $t with apt?" && { apt-get update -qq && apt-get install -y -qq "$t"; } || die "$t is required"
    fi
  done
  if command -v docker >/dev/null; then ok "docker"; else
    warn "docker missing"; confirm "Install docker.io with apt?" && { apt-get update -qq && apt-get install -y -qq docker.io && systemctl enable --now docker; } || die "docker is required"
  fi
  docker info >/dev/null 2>&1 || die "docker is installed but not usable"

  info "Preparing folders"
  mkdir -p "$ROOT/bin" "$DATA" "$LOGS"; chmod 700 "$DATA"
  if [ ! -f "$CONFIG" ]; then
    cp "$ROOT/config.env.example" "$CONFIG"
    warn "Created config.env - set NODE_NAME before starting:  nano $CONFIG"
  else ok "config.env exists"; fi
  load_config

  info "Downloading xOne"
  download "$XONE_URL" "$BIN" "${XONE_SHA256:-}" "xone"
  info "Downloading key tool (creates the node account; also the attach console)"
  download "$KEYTOOL_URL" "$KEYTOOL" "${KEYTOOL_SHA256:-}" "key tool"

  info "Reading xone's supported flags"
  # 'xone version' starts a node, so only --help is used, with a timeout
  timeout 20 docker run --rm -v "$BIN:/usr/local/bin/xone:ro" "$RUNTIME_IMAGE" xone --help > "$FLAGS_CACHE" 2>&1 || true
  if grep -q -- "-datadir\|--datadir" "$FLAGS_CACHE"; then ok "flag list saved"
  else warn "could not read xone --help; using the known flag set only"; : > "$FLAGS_CACHE"; fi
  local ver; ver=$(grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+[^ "]*' "$FLAGS_CACHE" | head -1)
  [ -n "$ver" ] && ok "xone version: $ver"

  local free; free=$(df -BG --output=avail "$DATA" | tail -1 | tr -dc 0-9)
  [ "$free" -lt 100 ] && warn "only ${free}G free disk" || ok "${free}G free disk"
  echo; info "Setup done. Next:  nano config.env  (set NODE_NAME), then  ./xone.sh start"
}

cmd_start() {
  load_config
  [ -x "$BIN" ] || die "binary missing. Run: ./xone.sh setup"
  [ "$NODE_NAME" = my-xone-node ] && warn "NODE_NAME is still the default - edit config.env"
  is_running && { ok "$CONTAINER is already running"; return; }
  exists && docker rm "$CONTAINER" >/dev/null
  for p in "$P2P_PORT" "$RPC_PORT" "$AUTHRPC_PORT"; do
    port_busy "$p" && die "port $p is already in use (another node?). Change the ports in config.env"
  done

  local args=(xone --network apothem --chaindata.pebble
    -datadir /data -syncmode "$SYNC_MODE"
    -port "$P2P_PORT" -discovery.port "$P2P_PORT"
    -http -http.addr 127.0.0.1 -http.port "$RPC_PORT" -http.api "$RPC_APIS"
    -authrpc.port "$AUTHRPC_PORT")
  supports "authrpc.addr" && args+=(-authrpc.addr 127.0.0.1)

  # Peers: bootnodes (config, else bundled list) + advertised public IP
  local bn="$BOOTNODES"
  [ -z "$bn" ] && [ -f "$ROOT/bootnodes/apothem.list" ] && bn=$(grep -E '^enode://' "$ROOT/bootnodes/apothem.list" | paste -sd, -)
  if [ -n "$bn" ]; then args+=(-bootnodes "$bn"); info "Using $(echo "$bn" | tr ',' '\n' | grep -c enode) bootnodes"
  else warn "no bootnodes - the node may not find peers"; fi
  if [ -n "$STATIC_PEERS" ]; then args+=(-staticnodes "$STATIC_PEERS"); info "Static peers: $(echo "$STATIC_PEERS" | tr ',' '\n' | grep -c enode)"; fi
  local ip="$EXTERNAL_IP"
  [ -z "$ip" ] && ip=$(curl -s -m 5 https://api.ipify.org 2>/dev/null || true)
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then args+=(-nat "extip:$ip"); info "Advertising public IP $ip"
  else warn "could not detect the public IP - set EXTERNAL_IP in config.env"; fi
  supports "identity" && args+=(-identity "$NODE_NAME")
  if [ -n "$ETHSTATS" ]; then args+=(-ethstats "${NODE_NAME}:${ETHSTATS}"); fi

  # Snap sync: anchor at a recent epoch checkpoint from the seed RPC. Applied on
  # every start until the chain has really started (chain data < 200 MB), so a
  # first start without peers doesn't silently turn into a full sync later.
  local anchor_file="$DATA/.snap-anchor"
  if [ "$SYNC_MODE" = snap ]; then
    if [ "$(chain_mb)" -ge 200 ] 2>/dev/null; then
      info "Snap sync: chain already started ($(chain_mb) MB), no anchor needed"
    elif [ -s "$FLAGS_CACHE" ] && ! supports "anchor"; then
      warn "xone --help does not list -anchor; starting snap sync without an anchor"
    else
      local n="" hash="" head
      if [ -s "$anchor_file" ]; then
        read -r n hash < "$anchor_file"
      else
        head=$(rpc_at "$SEED_RPC" eth_blockNumber | jq -r '.result // empty')
        if [ -n "$head" ]; then
          n=$(( ( $(printf '%d' "$head") / 900 - 2 ) * 900 ))
          hash=$(rpc_at "$SEED_RPC" eth_getBlockByNumber "[\"$(printf '0x%x' "$n")\",false]" | jq -r '.result.hash // empty')
          [ -n "$hash" ] && echo "$n $hash" > "$anchor_file"
        fi
      fi
      if [ -n "$hash" ]; then
        args+=(-anchor "$n:$hash" -anchor.seedrpc "$SEED_RPC")
        info "Snap sync anchored at checkpoint block $n (${hash:0:10}...)"
      else warn "could not reach $SEED_RPC for a snap anchor; starting without one"; fi
    fi
  fi

  if [ "$VALIDATOR" = true ]; then
    [ -n "$COINBASE" ] || die "VALIDATOR=true but COINBASE is empty. Run: ./xone.sh account create"
    local lc; lc=$(echo "${COINBASE#0x}" | tr 'A-F' 'a-f')
    compgen -G "$DATA/keystore/UTC--*--$lc" >/dev/null || die "no keystore file for $COINBASE in data/keystore"
    [ -s "$DATA/.password" ] || die "data/.password missing"
    args+=(-mine -miner.keystore /data/keystore -miner.password /data/.password -miner.etherbase "$COINBASE")
  fi
  # shellcheck disable=SC2206
  [ -n "$EXTRA_FLAGS" ] && args+=($EXTRA_FLAGS)

  info "Starting $CONTAINER (apothem, $SYNC_MODE sync) as '$NODE_NAME'$([ "$VALIDATOR" = true ] && echo ", validator $(to_xdc "$COINBASE")")"
  docker run -d --name "$CONTAINER" --network host --restart unless-stopped \
    --stop-timeout "$STOP_TIMEOUT" \
    -v "$BIN:/usr/local/bin/xone:ro" -v "$DATA:/data" \
    "$RUNTIME_IMAGE" "${args[@]}" >/dev/null || die "docker run failed"
  sleep 5
  if ! is_running; then
    docker logs --tail 20 "$CONTAINER" 2>&1
    die "xone exited right after start - see the log above"
  fi
  docker logs "$CONTAINER" 2>&1 | grep -qi "network=mainnet" && warn "log says network=mainnet - check the flags!"
  ok "started. Check progress with: ./xone.sh status"
}

cmd_stop() {
  load_config
  exists || { ok "$CONTAINER is not running"; return; }
  info "Stopping $CONTAINER cleanly (up to ${STOP_TIMEOUT}s so state is saved)"
  docker stop -t "$STOP_TIMEOUT" "$CONTAINER" >/dev/null && docker rm "$CONTAINER" >/dev/null && ok "stopped"
}

cmd_status() {
  load_config
  echo "${B}Node:${N}      $NODE_NAME  (apothem, container $CONTAINER)"
  if ! is_running; then echo "${B}State:${N}     ${R}not running${N}  (./xone.sh start)"; return 1; fi
  echo "${B}State:${N}     ${G}running${N}  $(docker ps --filter "name=^${CONTAINER}$" --format '{{.Status}}')"
  local ver; ver=$(rpc web3_clientVersion | jq -r '.result // empty')
  if [ -z "$ver" ]; then echo "${B}RPC:${N}       not answering yet (node may still be starting)"; return 0; fi
  local cid blk peers sync
  cid=$(rpc eth_chainId | jq -r .result)
  blk=$(hex2dec "$(rpc eth_blockNumber | jq -r .result)")
  peers=$(hex2dec "$(rpc net_peerCount | jq -r .result)")
  sync=$(rpc eth_syncing | jq -c .result)
  echo "${B}Client:${N}    $ver"
  echo "${B}Chain ID:${N}  $cid $([ "$cid" = "$CHAIN_ID" ] && echo "${G}(correct)${N}" || echo "${R}(expected $CHAIN_ID)${N}")"
  echo "${B}Block:${N}     $blk"
  echo "${B}Peers:${N}     $peers"
  # xone's eth_syncing can say false while far behind, so compare with the seed RPC
  local tip; tip=$(hex2dec "$(rpc_at "$SEED_RPC" eth_blockNumber | jq -r '.result // empty')")
  if [ "$peers" = 0 ] || [ "$peers" = - ]; then
    echo "${B}Sync:${N}      ${Y}waiting for peers${N}"
  elif [ "$tip" != - ] && [ "$blk" != - ] && [ $(( tip - blk )) -gt 50 ]; then
    echo "${B}Sync:${N}      $blk / $tip ($(awk "BEGIN{printf \"%.2f\", $blk*100/$tip}")%) - $(( tip - blk )) blocks behind"
  elif [ "$tip" != - ]; then echo "${B}Sync:${N}      ${G}synced${N} (network tip $tip)"
  elif [ "$sync" = false ]; then echo "${B}Sync:${N}      synced (could not reach $SEED_RPC to confirm)"
  else echo "${B}Sync:${N}      syncing"; fi
  echo "${B}Disk:${N}      $(du -sh "$DATA" 2>/dev/null | cut -f1)"
  if [ "$VALIDATOR" != true ]; then echo "${B}Validator:${N} off"
  else
    local mn role="not elected (standby/candidate)"
    mn=$(rpc XDPoS_getMasternodesByNumber '["latest"]')
    if echo "$mn" | grep -qi "${COINBASE#0x}"; then role="${G}ACTIVE masternode${N}"
    elif echo "$mn" | jq -e .error >/dev/null 2>&1; then role="unknown (check the masternode page)"; fi
    echo "${B}Validator:${N} $(to_xdc "$COINBASE") - $role"
    docker logs --since 1h "$CONTAINER" 2>&1 | grep -i "penalt" | grep -qi "${COINBASE#0x}" \
      && echo "           ${R}PENALTY logged for this coinbase in the last hour - check ./xone.sh logs --errors${N}"
  fi
}

cmd_logs() {
  load_config; exists || die "$CONTAINER does not exist"
  case "${1:-}" in
    --save) local f; f="$LOGS/${CONTAINER}-$(date +%Y%m%d-%H%M%S).log"; docker logs "$CONTAINER" > "$f" 2>&1 && ok "saved to $f" ;;
    --errors) docker logs "$CONTAINER" 2>&1 | grep -E "level=(WARN|ERROR|CRIT)|WARN|ERROR|panic|penalt" | tail -50 ;;
    *) docker logs -f --tail "${1:-50}" "$CONTAINER" ;;
  esac
}

cmd_attach() {
  load_config; is_running || die "$CONTAINER is not running"
  [ -x "$KEYTOOL" ] || die "console tool missing. Run: ./xone.sh setup"
  if [ $# -gt 0 ]; then
    docker run --rm --network host -v "$KEYTOOL:/usr/local/bin/geth:ro" "$RUNTIME_IMAGE" geth attach --exec "$*" "$RPC_URL"
  else
    docker run --rm -it --network host -v "$KEYTOOL:/usr/local/bin/geth:ro" "$RUNTIME_IMAGE" geth attach "$RPC_URL"
  fi
}

cmd_rpc() {
  load_config; [ $# -ge 1 ] || die "usage: ./xone.sh rpc <method> [params-json]"
  rpc "$1" "${2:-[]}" | jq .
}

cmd_speed() {
  load_config; is_running || die "$CONTAINER is not running"
  local s=${1:-60} a b
  a=$(hex2dec "$(rpc eth_blockNumber | jq -r .result)"); info "Measuring for ${s}s from block $a..."
  sleep "$s"; b=$(hex2dec "$(rpc eth_blockNumber | jq -r .result)")
  echo "block $b   $(( (b - a) / s )) blocks/s"
}

cmd_compare() { load_config; "$ROOT/tools/compare.sh" "${1:-30}" "$RPC_URL"; }

cmd_account() {
  load_config
  case "${1:-show}" in
    create)
      [ -x "$KEYTOOL" ] || die "key tool missing. Run: ./xone.sh setup"
      local existing; existing=$(keystore_addr)
      if [ -n "$existing" ]; then
        warn "an account already exists: $existing ($(to_xdc "$existing"))"
        set_config COINBASE "$existing"; ok "COINBASE set to it in config.env"; return
      fi
      mkdir -p "$DATA"; chmod 700 "$DATA"
      if [ ! -s "$DATA/.password" ]; then
        (umask 077; head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$DATA/.password"; echo >> "$DATA/.password")
        ok "generated data/.password"
      fi
      info "Creating the node account (does not affect a running node)"
      in_image geth account new --datadir /data --password /data/.password >/dev/null 2>&1 || die "account creation failed"
      local addr; addr=$(keystore_addr); [ -n "$addr" ] || die "no keystore file was written"
      set_config COINBASE "$addr"
      ok "address: $addr"
      ok "XDC format (use on the masternode page): $(to_xdc "$addr")"
      echo "  Back it up now:  ./xone.sh account backup"
      echo "  After sync, propose it on the masternode page, then:  ./xone.sh validator on" ;;
    show)
      local a; a=$(keystore_addr)
      [ -n "$a" ] || { echo "No account yet. Create one with: ./xone.sh account create"; return; }
      echo "${B}Address:${N}   $a"; echo "${B}XDC:${N}       $(to_xdc "$a")"
      echo "${B}Password:${N}  $([ -s "$DATA/.password" ] && echo "data/.password present" || echo "${R}data/.password missing${N}")"
      echo "${B}COINBASE:${N}  ${COINBASE:-not set in config.env}" ;;
    backup)
      [ -n "$(keystore_addr)" ] || die "no account to back up"
      mkdir -p "$ROOT/backups"
      local f; f="$ROOT/backups/xone-key-$(date +%Y%m%d-%H%M%S).tar.gz"
      (umask 077; tar czf "$f" -C "$DATA" keystore .password) && ok "saved $f"
      echo "  Copy it off this server:  scp root@<server-ip>:$f ." ;;
    *) die "usage: ./xone.sh account [create|show|backup]" ;;
  esac
}

cmd_validator() {
  load_config
  case "${1:-}" in
    on)
      [ -n "$COINBASE" ] || COINBASE=$(keystore_addr)
      [ -n "$COINBASE" ] || die "no account yet. Run: ./xone.sh account create"
      set_config COINBASE "$COINBASE"; set_config VALIDATOR true
      ok "validator enabled for $(to_xdc "$COINBASE")"
      is_running && { info "Restarting to apply"; cmd_stop; load_config; cmd_start; } ;;
    off)
      set_config VALIDATOR false; ok "validator disabled"
      is_running && { info "Restarting to apply"; cmd_stop; load_config; cmd_start; } ;;
    *) die "usage: ./xone.sh validator on|off" ;;
  esac
}

cmd_reset() {
  load_config
  echo "${R}This deletes all chain data in $DATA.${N} The keystore, password and node key are kept,"
  echo "so the node's address and enode stay the same."
  confirm "Are you sure?" || return
  cmd_stop
  local keep; keep=$(mktemp -d)
  # keep the P2P identity (nodekey) wherever xone stores it
  (cd "$DATA" && find . -path ./keystore -prune -o -type f \( -iname '*nodekey*' -o -iname '*node.key*' -o -iname 'p2p*key*' \) -print0 | while IFS= read -r -d '' f; do
     mkdir -p "$keep/$(dirname "$f")"; cp -p "$f" "$keep/$f"; done)
  find "$DATA" -mindepth 1 -maxdepth 1 ! -name keystore ! -name .password -exec rm -rf {} +
  cp -rp "$keep/." "$DATA/" && rm -rf "$keep"
  ok "chain data deleted (node key kept: $(cd "$DATA" && find . -path ./keystore -prune -o -type f \( -iname '*nodekey*' -o -iname '*node.key*' -o -iname 'p2p*key*' \) -print | wc -l) file(s)). Start again with ./xone.sh start"
}

cmd_help() { cat <<EOF
${B}xone.sh${N} - run an XDC xOne (xOneGo) node on Apothem

${B}First time${N}
  ./xone.sh setup             check requirements, create config.env, download xOne
  nano config.env             set NODE_NAME
  ./xone.sh start             start syncing

${B}Daily use${N}
  ./xone.sh status            block, peers, sync %, disk, validator state
  ./xone.sh logs [N]          follow the live log
  ./xone.sh logs --errors     recent warnings/errors
  ./xone.sh logs --save       save the full log to logs/
  ./xone.sh attach            open a JavaScript console on the node (type exit to leave)
  ./xone.sh attach "eth.blockNumber"   run one console command
  ./xone.sh rpc eth_blockNumber   raw JSON-RPC call
  ./xone.sh stop | restart    clean stop (saves state) / restart

${B}Masternode${N}
  ./xone.sh account create    create the node's coinbase address (+ password file)
  ./xone.sh account show      show the address in 0x and xdc format
  ./xone.sh account backup    save keystore + password to backups/
  ./xone.sh validator on|off  produce blocks when elected (restarts the node)

${B}Testing${N}
  ./xone.sh speed [secs]      measure sync speed (blocks/s)
  ./xone.sh compare [N]       compare N random blocks with the public RPC

${B}Maintenance${N}
  ./xone.sh setup --force     re-download the binaries
  ./xone.sh reset             delete chain data (keeps keys + enode) and resync

Add -y to skip confirmation prompts.
EOF
}

# ---------- main ----------
ASSUME_YES=0; FORCE=0; ARGS=()
for a in "$@"; do
  case "$a" in -y|--yes) ASSUME_YES=1 ;; --force) FORCE=1 ;; *) ARGS+=("$a") ;; esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"
CMD="${1:-help}"; shift || true
case "$CMD" in
  setup) cmd_setup ;;
  start) cmd_start ;;
  stop) cmd_stop ;;
  restart) cmd_stop; cmd_start ;;
  status) cmd_status ;;
  logs) cmd_logs "$@" ;;
  attach) cmd_attach "$@" ;;
  rpc) cmd_rpc "$@" ;;
  speed) cmd_speed "$@" ;;
  compare) cmd_compare "$@" ;;
  account) cmd_account "$@" ;;
  validator) cmd_validator "$@" ;;
  reset) cmd_reset ;;
  help|-h|--help) cmd_help ;;
  *) echo "Unknown command: $CMD"; echo; cmd_help; exit 1 ;;
esac
