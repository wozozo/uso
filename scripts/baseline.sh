#!/bin/bash
# Run after make evaluate. Use the same native archive and bundled Nano resources.
set -eu
tmp=$(mktemp -d .build/baseline.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
git archive e3d3c58 Sources/UsoCore Sources/UsoIME | tar -xf - -C "$tmp"
ime="$tmp/Sources/UsoIME"
# Expose the same observation points, without displaying a panel.
sed -i '' '/private var pending: Task/a\
    var previewTask: Task<Void, Never>? { pending }\
    var choices: [String] { state.candidates }\
    var correctionShown: Bool { state.corrected }
' "$ime/InputController.swift"
sed -i '' '/NSApp.unhideWithoutActivation()/d; /window.orderFrontRegardless()/d' "$ime/CandidatePanel.swift"
flags=(-O -swift-version 6 -package-name uso -Xcc "-fmodule-map-file=$PWD/Sources/CMitsume/module.modulemap")
swiftc "${flags[@]}" -whole-module-optimization -parse-as-library -emit-module -module-name UsoCore \
    -emit-module-path "$tmp/UsoCore.swiftmodule" -emit-object "$tmp"/Sources/UsoCore/*.swift -o "$tmp/UsoCore.o"
swiftc "${flags[@]}" -D BASELINE -I "$tmp" Tests/InputEvaluation/main.swift \
    "$ime"/{InputController,Settings,Converter,CandidatePanel}.swift "$tmp/UsoCore.o" \
    .uso/native/target/release/libmitsume_ggml.a -lc++ -framework Accelerate -o "$tmp/input-evaluation"
"$tmp/input-evaluation" "$@"
