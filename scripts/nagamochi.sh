#!/bin/bash
set -euo pipefail

dir=.uso/nagamochi
mkdir -p "$dir"
export TMPDIR="$PWD/$dir"
cd "$dir"

fetch() {
    local path=$1 url=$2 hash=$3
    if ! echo "$hash  $path" | shasum -a 256 -c - 2>/dev/null; then
        curl -fsSL --retry 3 "$url" -o "$path.tmp"
        echo "$hash  $path.tmp" | shasum -a 256 -c -
        mv "$path.tmp" "$path"
    fi
}

model=https://huggingface.co/Miwa-Keita/nagamochi-v1-stage2-gguf/resolve/f8c94fb3efe4915b21dddf8bdeafd3a27682d8d4
fetch stage2.gguf "$model/model-Q5_K_M.gguf" bac5d6a0e9dd3a110c51b242eb9239f278e1bf8a5747a8611de8b0af9743c05c
fetch LICENSE "$model/LICENSE" c72f0661053e2584bc6a29ff3c911be558dc630706986756eeead012a74da40c
rev=620d2225cc436ab0b001e3200e590e3b286ef9ab
if [[ ! -f llama/.git-revision-$rev ]]; then
    source_dir=$(mktemp -d "$TMPDIR/llama.XXXXXX")
    trap 'rm -rf "$source_dir"' EXIT
    git init -q "$source_dir"
    git -C "$source_dir" fetch --depth 1 https://github.com/ggml-org/llama.cpp.git "$rev"
    test "$(git -C "$source_dir" rev-parse FETCH_HEAD)" = "$rev"
    git -C "$source_dir" checkout -q --detach "$rev"
    rm -rf llama build
    mv "$source_dir" llama
    trap - EXIT
    # The embedded Japanese character tokenizer uses the GPT-2 pre-tokenizer.
    sed -i '' '/tokenizer_pre == "jina-v2-de"/a\
                    tokenizer_pre == "gpt2-small-japanese-char" ||
' llama/src/llama-vocab.cpp
    echo "3a65249edbcaf4a21742e44f89a2be810a75e53c892bb5905e1a5dc71227184d  llama/src/llama-vocab.cpp" | shasum -a 256 -c -
    touch "llama/.git-revision-$rev"
fi

if [[ -x UsoNagamochi && UsoNagamochi -nt ../../Sources/Nagamochi/main.cpp &&
      UsoNagamochi -nt ../../scripts/nagamochi.sh && UsoNagamochi -nt llama/.git-revision-$rev ]]; then
    exit 0
fi

cmake -S llama -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DGGML_NATIVE=OFF -DGGML_BLAS=ON -DGGML_CCACHE=OFF -DGGML_OPENMP=OFF \
    -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF
cmake --build build --target llama -j 8
clang++ -std=c++17 -O3 -mmacosx-version-min=14.0 -Illama/include -Illama/ggml/include \
    ../../Sources/Nagamochi/main.cpp build/src/libllama.a build/ggml/src/*.a \
    build/ggml/src/ggml-blas/libggml-blas.a -framework Accelerate -o UsoNagamochi
