# xOne Node

Run an **xOne (xOneGo)** node, XDC's native Go client, on the Apothem testnet with one script, and turn it into a masternode.

The node runs inside an `ubuntu:24.04` Docker container with automatic restart and a 5-minute clean-stop window. The binary, chain data and keys stay in this folder. RPC and the Engine API listen on `127.0.0.1` only.

## Requirements

- Linux x86_64 with Docker, curl and jq (`setup` offers to install missing ones)
- 100 GB+ free disk
- Port `30303` TCP + UDP open for peers

## Setup

```bash
git clone <this-repo-url> xone-node
cd xone-node
chmod +x xone.sh tools/compare.sh
./xone.sh setup             # downloads xOne + key tool, creates config.env
nano config.env             # set NODE_NAME, e.g. rushabh-xone-01
ufw allow 30303/tcp && ufw allow 30303/udp
./xone.sh start
./xone.sh status
```

Do not run `xone version` directly: it starts a mainnet node with RPC open to the internet.

## Becoming a masternode

```bash
./xone.sh account create    # node address + data/.password; prints the xdc... address
./xone.sh account backup    # copy the backup off the server
```

1. Wait until `./xone.sh status` shows **Sync: synced**.
2. Propose the `xdc...` address on the masternode page with 10,000,000 TXDC.
3. Turn on block production:

```bash
./xone.sh validator on      # adds -mine -miner.keystore/-password/-etherbase, restarts
./xone.sh status            # Validator: ACTIVE masternode, or standby/candidate
```

## Commands

| Command | What it does |
|---|---|
| `./xone.sh setup` | Check requirements, download binaries, create `config.env` |
| `./xone.sh start` / `stop` / `restart` | Start, stop cleanly, restart |
| `./xone.sh status` | Client, chain ID, block, peers, sync %, disk, validator state |
| `./xone.sh logs [N]` | Follow the live log |
| `./xone.sh logs --errors` | Recent warnings and errors |
| `./xone.sh logs --save` | Save the full log to `logs/` |
| `./xone.sh attach` | JavaScript console on the node (`exit` to leave) |
| `./xone.sh attach "eth.blockNumber"` | Run one console command |
| `./xone.sh rpc <method> [params]` | Raw JSON-RPC call |
| `./xone.sh account create\|show\|backup` | Manage the node's coinbase key |
| `./xone.sh validator on\|off` | Produce blocks when elected |
| `./xone.sh speed [secs]` | Sync speed in blocks/s |
| `./xone.sh compare [N]` | Compare N random blocks with rpc.apothem.network |
| `./xone.sh reset` | Delete chain data (keeps the key) and resync |

## Sync modes

`SYNC_MODE=snap` (default) is the fast option: on a fresh datadir the script fetches a recent epoch checkpoint (block number + hash) from `SEED_RPC` and starts xOne with `-anchor NUM:HASH -anchor.seedrpc URL`, so it downloads recent state instead of replaying every block. `SYNC_MODE=full` replays every block from genesis.

To switch an existing node: `./xone.sh reset`, change `SYNC_MODE` in `config.env`, then `./xone.sh start`.

## Peers

The node dials the official Apothem bootnodes in `bootnodes/apothem.list` (from XinFinOrg/XinFin-Node `testnet/bootnodes.list`) and advertises the server's public IP with `-nat extip:<ip>`. Override with `BOOTNODES` and `EXTERNAL_IP` in `config.env`. To add your own node, for example a GP5 node, append its `enode://...@<public-ip>:30303` to the list.

## Changing settings

Edit `config.env`, then `./xone.sh restart`. To run next to a GP5 node on the same server, change `P2P_PORT`, `RPC_PORT` and `AUTHRPC_PORT` (e.g. 30304 / 8546 / 8552).

When the mirror publishes a new xOne release, `setup --force` stops with a sha256 mismatch. Check the new hash on the download page, put it in `XONE_SHA256`, and run `./xone.sh setup --force` again.

## Folder layout

```
xone-node/
├── xone.sh              main script
├── config.env.example   template (committed)
├── config.env           your settings (not committed)
├── tools/compare.sh     block/receipt comparison
├── bootnodes/           Apothem bootnode list
├── bin/                 xone, key tool (not committed)
├── data/                chain data, keystore, .password (not committed)
├── logs/                saved logs (not committed)
└── backups/             key backups (not committed)
```
