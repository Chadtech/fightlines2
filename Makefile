.PHONY: build frontend app-version bump-version generate-api combat-theater-calibrations sprites check check-all run dev editor logs

PRODUCTION ?= false
ELM_BUILD_FLAGS = $(if $(filter true,$(PRODUCTION)),--optimize)
RUST_TEST_ARGS ?=

NODE_BIN_DIR := $(shell sh tools/find-node-bin.sh)
ifeq ($(NODE_BIN_DIR),)
$(error Could not select the FightLines Node.js runtime)
endif
NODE := $(NODE_BIN_DIR)/node
ifneq ($(NODE),$(shell command -v node))
export PATH := $(NODE_BIN_DIR):$(PATH)
endif
# Resolve npm using the recipe PATH, including with the macOS system make.
NPM := env npm

build: PRODUCTION = true
build: frontend
	cargo build --locked --release

generate-api:
	cargo run --locked -p fightlines-server -- --export-schema > schema.json.tmp
	mv schema.json.tmp schema.json
	$(NPM) run generate-api

sprites:
	$(NPM) run build-sprites
	"$(NODE)" tools/build-army-truck-atlases.cjs

combat-theater-calibrations:
	"$(NODE)" tools/build-combat-theater-calibrations.cjs

app-version:
	"$(NODE)" tools/app-version.cjs

bump-version:
	"$(NODE)" tools/app-version.cjs --bump

frontend: app-version generate-api combat-theater-calibrations
	"$(NODE)" tools/build-config.cjs $(PRODUCTION)
	elm make src/Fightlines.elm $(ELM_BUILD_FLAGS) --output=public/elm.js
	elm make src/Admin.elm $(ELM_BUILD_FLAGS) --output=public/elm-admin.js
	cp tools/admin/index.html public/admin.html
	cp tools/admin/main.js public/admin.js
	"$(NODE)" tools/build-dev-tools.cjs $(PRODUCTION)

check-all: RUST_TEST_ARGS = --include-ignored
check-all: check
	$(MAKE) check-visual

check: app-version combat-theater-calibrations
	cargo fmt --all -- --check
	cargo clippy --locked --all-targets -- -D warnings
	cargo test --locked -- $(RUST_TEST_ARGS)
	elm-format src --validate
	"$(NODE)" --test tools/check-app-version.cjs
	"$(NODE)" --test tools/check-combat-theater-calibrations.cjs
	"$(NODE)" --test tools/deployment/check-package.cjs
	"$(NODE)" tools/check-movement.cjs
	"$(NODE)" tools/check-shoreline.cjs
	"$(NODE)" tools/check-roads.cjs
	"$(NODE)" tools/check-turns.cjs
	"$(NODE)" tools/check-orders.cjs
	"$(NODE)" tools/check-lifecycle.cjs
	"$(NODE)" tools/check-replay.cjs
	"$(NODE)" tools/check-deployment.cjs
	"$(NODE)" tools/check-admin.cjs
	"$(NODE)" tools/check-chat.cjs
	"$(NODE)" tools/check-combat-chart.cjs
	"$(NODE)" tools/check-planning.cjs
	"$(NODE)" tools/check-pointer.cjs
	"$(NODE)" tools/check-local-storage.cjs
	"$(NODE)" tools/check-audio.cjs
	"$(NODE)" --test tools/check-assets.cjs
	"$(NODE)" tools/check-home.cjs
	"$(NODE)" tools/check-mobile-battlefield.cjs
	$(MAKE) frontend
	elm make src/DevTools.elm src/Style.elm src/View/*.elm src/Fightlines/View/*.elm src/Game/View/*.elm --output=/dev/null

dev editor logs: PRODUCTION = false

run: frontend
	cargo run --locked -p fightlines-server

dev: frontend
	cargo run --locked -p fightlines-server -- --dev-game --map-editor --game-logs

editor: frontend
	cargo run --locked -p fightlines-server -- --map-editor

logs: frontend
	cargo run --locked -p fightlines-server -- --game-logs


.PHONY: rehearse-deployment
rehearse-deployment: frontend
	cargo build --locked
	python3 -B tools/deployment/rehearse.py $(if $(CADDY),--caddy $(CADDY))

.PHONY: check-visual update-visual
check-visual:
	$(NPM) run test:visual

update-visual:
	$(NPM) run test:visual:update
