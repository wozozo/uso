ENGINE := .uso/engine
REV := 2eb502377e1b4fcb04fdd3fa20f801dca2b86772
NATIVE := .uso/native
CLI := .build/release/uso

.PHONY: setup build benchmark
setup: checkout
	$(MAKE) native
	bash scripts/models.sh
	$(MAKE) nagamochi

.PHONY: checkout native
checkout:
	@for tool in swift cargo cmake git curl shasum; do command -v $$tool >/dev/null || { echo "Missing $$tool"; exit 1; }; done
	@test -d $(ENGINE)/.git || git clone --no-checkout https://github.com/sizumita/mitsume-engine $(ENGINE)
	@test "$$(git -C $(ENGINE) rev-parse HEAD)" = $(REV) || git -C $(ENGINE) fetch origin $(REV)
	git -C $(ENGINE) checkout --detach $(REV)
	git -C $(ENGINE) submodule update --init --recursive --depth 1

native: $(NATIVE)/target/release/libmitsume_ggml.a

$(NATIVE)/.revision-$(REV):
	@test "$$(git -C $(ENGINE) rev-parse HEAD)" = $(REV) || { echo 'Run make setup'; exit 1; }
	# Never reuse Cargo or CMake outputs across engine revisions.
	rm -rf .uso/native/crates .uso/native/target .uso/native/.revision-*
	mkdir -p $(NATIVE)
	touch $@

$(NATIVE)/target/release/libmitsume_ggml.a: Sources/CMitsume/uso.rs Makefile $(NATIVE)/.revision-$(REV)
	@test "$$(git -C $(ENGINE) rev-parse HEAD)" = $(REV) || { echo 'Run make setup'; exit 1; }
	git -C $(ENGINE) archive $(REV) Cargo.toml Cargo.lock crates | tar -xf - -C $(NATIVE)
	ln -sfn ../engine/third_party $(NATIVE)/third_party
	cp Sources/CMitsume/uso.rs $(NATIVE)/crates/mitsume-ggml/src/
	echo 'mod uso;' >> $(NATIVE)/crates/mitsume-ggml/src/lib.rs
	cd $(NATIVE) && MACOSX_DEPLOYMENT_TARGET=14.0 MITSUME_GGML_METAL=0 cargo build --release --locked --lib -p mitsume-ggml --target-dir target

build: native
	swift build -c release

benchmark: build
	$(CLI) benchmark --engine mitsume-nano
	$(CLI) benchmark --engine mitsume-medium

APP := .build/Uso.app
CONTENTS := $(APP)/Contents
DEST := $(HOME)/Library/Input Methods/Uso.app

.PHONY: test bundle install
test: native
	swift test -c release

NAGA := .uso/nagamochi

.PHONY: nagamochi
nagamochi:
	bash scripts/nagamochi.sh

bundle: build nagamochi
	rm -rf .build/Uso.app
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources/nano
	cp Info.plist $(CONTENTS)/
	plutil -lint Resources/*.lproj/InfoPlist.strings
	cp -R Resources/*.lproj $(CONTENTS)/Resources/
	cp Resources/Uso*.tiff $(CONTENTS)/Resources/
	cp .build/release/UsoIME $(CONTENTS)/MacOS/
	mkdir -p $(CONTENTS)/Helpers
	cp $(NAGA)/UsoNagamochi $(CONTENTS)/Helpers/
	codesign --force --sign - $(CONTENTS)/Helpers/UsoNagamochi
	cp $(NAGA)/stage2.gguf $(CONTENTS)/Resources/
	cp $(NAGA)/LICENSE $(CONTENTS)/Resources/Nagamochi-LICENSE
	cp $(NAGA)/llama/LICENSE $(CONTENTS)/Resources/llama.cpp-LICENSE
	cp Resources/terms.tsv $(ENGINE)/crates/mitsume-core/data/{romaji.tsv,single_kanji.tsv,signs.tsv,single_kanji.LICENSE,signs.LICENSE} $(CONTENTS)/Resources/
	cp $(ENGINE)/LICENSE $(CONTENTS)/Resources/Mitsume-LICENSE
	cp .uso/models/nano/{config.json,vocab.json,english.dat,lexicon.dict,model.safetensors,LICENSE} $(CONTENTS)/Resources/nano/
	plutil -lint $(CONTENTS)/Info.plist
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

install: bundle
	@set -e; dest="$(DEST)"; mkdir -p "$$(dirname "$$dest")"; \
	stage=$$(mktemp -d "$$dest.stage.XXXXXX"); \
	trap 'if [ ! -e "$$stage/old" ]; then rm -rf "$$stage"; fi' EXIT; \
	ditto $(APP) "$$stage/Uso.app"; \
	codesign --verify --strict "$$stage/Uso.app"; \
	if [ -e "$$dest" ]; then mv "$$dest" "$$stage/old"; fi; \
	mv "$$stage/Uso.app" "$$dest" || { mv "$$stage/old" "$$dest"; exit 1; }; \
	trap - EXIT; rm -rf "$$stage"

.PHONY: evaluate
evaluate: bundle
	swiftc -O -swift-version 6 -package-name uso -D EVALUATION -I .build/release \
		-Xcc -fmodule-map-file="$(CURDIR)/Sources/CMitsume/module.modulemap" \
		Tests/InputEvaluation/main.swift $(filter-out Sources/UsoIME/main.swift,$(wildcard Sources/UsoIME/*.swift)) \
		.build/release/UsoCore.o $(NATIVE)/target/release/libmitsume_ggml.a -lc++ -framework Accelerate -o .build/input-evaluation
	.build/input-evaluation $(ARGS)
