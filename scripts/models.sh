#!/bin/bash
set -euo pipefail

download() {
    local model=$1 revision=$2 weights=$3 config=$4 dir=.uso/models/$1
    mkdir -p "$dir"
    for file in config.json vocab.json english.dat LICENSE lexicon.dict model.safetensors; do
        local path="$dir/$file" hash=
        case $file in
            config.json) hash=$config ;;
            vocab.json) hash=14cc2904402d95ee037070133d0964663d34145d189dbc9997950d4d8c577bb7 ;;
            english.dat) hash=53247a324f0baeb0da71999aabc991f364fc407209b1587fc9ab28263114e7e3 ;;
            LICENSE) hash=cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 ;;
            lexicon.dict) hash=d4bc2913c05dc6ef3133aea5f803853003175331b14c408ed58cc01d8feec583 ;;
            model.safetensors) hash=$weights ;;
        esac
        if ! echo "$hash  $path" | shasum -a 256 -c - 2>/dev/null; then
            echo "Downloading $model/$file"
            curl -fsSL --retry 3 "https://huggingface.co/sizumita/mitsume-v1-$model/resolve/$revision/$file" -o "$path.tmp"
            echo "$hash  $path.tmp" | shasum -a 256 -c -
            mv "$path.tmp" "$path"
        fi
    done
}

download nano 439969321d08f1a198bb0ce77cb933d98b35bd3f 1033a6026f485999dbfff62eac9aed7956bcdbcb2ab6f8a6eace09eb7d6f9a79 4eb058ebef9c0089b3802c73b163e7cd06eeaf9b7590e7e19475766f7349f2ca
download medium 45bda2ec1a10bc71b407940744a03b692f7b5fe8 672ab473614efece38238f03e98df313440d09c7c424b7c693aba9372316f85b f01c1af6daf9289586228464d5ac788912e57901ae71af11856d1b3ec7d75aec
