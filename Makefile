.PHONY: build frontend app-version bump-version generate-api combat-theater-calibrations sprites check check-all run dev editor logs

PRODUCTION ?= false
ELM_BUILD_FLAGS = $(if $(filter true,$(PRODUCTION)),--optimize)
RUST_TEST_ARGS ?=

build: PRODUCTION = true
build: frontend
	cargo build --locked --release

generate-api:
	cargo run --locked -p fightlines-server -- --export-schema > schema.json.tmp
	mv schema.json.tmp schema.json
	npm run generate-api

sprites:
	npm run build-sprites
	node tools/build-army-truck-atlases.cjs

combat-theater-calibrations:
	node tools/build-combat-theater-calibrations.cjs

app-version:
	node tools/app-version.cjs

bump-version:
	node tools/app-version.cjs --bump

frontend: app-version generate-api combat-theater-calibrations
	node tools/build-config.cjs $(PRODUCTION)
	elm make src/Fightlines.elm $(ELM_BUILD_FLAGS) --output=public/elm.js
	elm make src/Admin.elm $(ELM_BUILD_FLAGS) --output=public/elm-admin.js
	cp tools/admin/index.html public/admin.html
	cp tools/admin/main.js public/admin.js
	node tools/build-dev-tools.cjs $(PRODUCTION)

check-all: RUST_TEST_ARGS = --include-ignored
check-all: check
	$(MAKE) check-visual

check: app-version combat-theater-calibrations
	cargo fmt --all -- --check
	cargo clippy --locked --all-targets -- -D warnings
	cargo test --locked -- $(RUST_TEST_ARGS)
	elm-format src --validate
	node --test tools/check-app-version.cjs
	node --test tools/check-combat-theater-calibrations.cjs
	node --test tools/deployment/check-package.cjs
	node tools/check-movement.cjs
	node tools/check-shoreline.cjs
	node tools/check-roads.cjs
	node tools/check-turns.cjs
	node tools/check-orders.cjs
	node tools/check-lifecycle.cjs
	node tools/check-replay.cjs
	node tools/check-deployment.cjs
	node tools/check-admin.cjs
	node tools/check-chat.cjs
	node tools/check-combat-chart.cjs
	node tools/check-planning.cjs
	node tools/check-pointer.cjs
	node tools/check-local-storage.cjs
	node tools/check-audio.cjs
	node --test tools/check-assets.cjs
	node tools/check-home.cjs
	node tools/check-mobile-battlefield.cjs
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
	npm run test:visual

update-visual:
	npm run test:visual:update
