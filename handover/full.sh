#!/bin/bash
# 完全版のコンパイラ rattle（証明器と `interpret`・`theorem` などのステップ付き）を、すでにある
# bootstrap コンパイラで作る。rattle/bootstrap.sh のステージ 2 に当たる。
#
#   handover/full.sh GIVEN
#
# GIVEN は rattle/build/dumppaths/bootstrap の写しなど。210 クレートを rattle/build/dumppaths に
# コンパイルし（rebuild.sh と同じく、入力が変わらないステップは飛ばす）、antt を含むイメージを Cargo で
# 作って、rattle/build/dumppaths/rattle にリンクする。最適化はしないので、ステージ 2 と同じ速さになる。
# IMAGE=no でイメージを作り直さない（antt とコンパイラの外部関数の名前が変わっていないとき）。

set -euo pipefail

given=$(realpath "$1")
here=$(cd "$(dirname "$0")" && pwd)
JOBS=${JOBS:-3} "$here/rebuild.sh" "$given" compiler/cli/rattle

cd "$here/../rattle"
source bootstrap/steps.sh
folder=build/dumppaths

# The folder also holds the bootstrap program, which is no part of this one.
objects=()
for crate in $(crates compiler/cli/rattle); do
  objects+=("$folder/$(name "$crate").object")
done

source_step "$given" "$folder" compiler/antt shims
step "$given" "$folder" rattle imports "${objects[@]}"

# As build_image, which reads build/stage2.
if [ "${IMAGE:-yes}" = yes ] || [ ! -e "$image" ]; then
  [ -x build/cargo/release/antt ] || { echo "error: build antt first (handover/stage0.sh)" >&2; exit 1; }
  lay_out_image
  require_plain_files "$folder"/{antt.shims,rattle.imports}
  cp "$folder"/{antt.shims,rattle.imports} $workspace
  env -i -C ../antt PATH="$PATH" HOME="$HOME" ${CARGO_HOME:+"CARGO_HOME=$CARGO_HOME"} ${RUSTUP_HOME:+"RUSTUP_HOME=$RUSTUP_HOME"} \
    RUSTFLAGS="$RUSTFLAGS" RUSTC_WRAPPER="$RUSTC_WRAPPER" \
    cargo rustc --release --offline --target $musl --target-dir "$CARGO_TARGET_DIR" \
    --manifest-path "$PWD/$workspace/Cargo.toml" --bin image -- -Lnative=. -Clink-arg=--build-id=sha1
  require_same_crates $workspace/Cargo.lock
fi

step "$given" "$folder" rattle link --unproved --image $image "${objects[@]}"
require_plain_files "$folder/rattle.link"
mv --no-target-directory "$folder/rattle.link" "$folder/rattle"
chmod +x "$folder/rattle"
echo "built $PWD/$folder/rattle"
