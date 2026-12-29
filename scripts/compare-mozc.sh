#!/bin/bash
# Requires the installed macOS org.mozc MozcConverter session service.
set -euo pipefail
d=.uso/compare
mkdir -p "$d"
make evaluate ARGS=--compare > "$d/uso.log"
clang -O2 -dynamiclib Tests/InputEvaluation/mozc.c -o "$d/mozc.dylib"
# Isolate the experimental external-candidate API from Uso's native library.
cp -R .uso/native/{Cargo.toml,Cargo.lock,crates} "$d/"
ln -sfn ../engine/third_party "$d/third_party"
src=$d/crates/mitsume-ggml/src
cp Tests/InputEvaluation/score.rs "$src/"
echo 'pub mod score;' >> "$src/lib.rs"
echo 'fn main() { mitsume_ggml::score::run() }' > "$src/bin/score.rs"
(cd "$d" && MACOSX_DEPLOYMENT_TARGET=14.0 MITSUME_GGML_METAL=0 cargo build \
    --offline --locked --release -p mitsume-ggml --bin score --target-dir target)
for n in 8 32; do
    python3 Tests/InputEvaluation/compare.py "$n" | tee "$d/result-$n.log"
done
