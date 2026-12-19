#!/bin/bash
# Prepares a fresh machine for the stage 0 and stage 1 scripts beside this file.
# It needs root: it adds swap, since naming std takes 17 GB (rattle/reference/stage0/README.md).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

# The toolchain that antt/rust-toolchain.toml names, with the musl target that the bootstrap builds for.
(cd "$root/antt" && rustup toolchain install nightly-2026-08-15 --profile minimal --target x86_64-unknown-linux-musl)

# Swap, unless the machine already has 24 GiB of memory and swap together.
total_kb=$(awk '/^(MemTotal|SwapTotal)/ { sum += $2 } END { print sum }' /proc/meminfo)
if [ "$total_kb" -lt 25000000 ]; then
  swap=${SWAP_FILE:-$HOME/.swap/swapfile}
  mkdir -p "$(dirname "$swap")"
  [ -e "$swap" ] || { fallocate -l "${SWAP_SIZE:-24G}" "$swap"; chmod 600 "$swap"; mkswap "$swap"; }
  swapon "$swap" || echo "note: swapon $swap failed; it may already be on" >&2
fi
free -g
