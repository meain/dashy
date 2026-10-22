# Dashy — common tasks. Swift needs network for the first package resolve (SwiftTerm).
# The default swiftbuild backend fails with only CommandLineTools installed, so everything uses native.

SWIFT_BUILD := swift build --build-system native
SCENES := overview focus question plan newagent review history terminal menubar menubar-compose menubar-search empty
SHOTS := build/shots

.PHONY: help build cli app debug-app restart open quit test snapshot snapshots e2e adapter clean

help:
	@echo "make build        debug build of everything (app, dashy-cli, DashyCore)"
	@echo "make app          release build/Dashy.app"
	@echo "make restart      release bundle, quit the running Dashy, open the new one"
	@echo "make test         unit tests (swift-testing via CommandLineTools)"
	@echo "make snapshot SCENE=overview   render one scene to $(SHOTS)/<scene>.png"
	@echo "make snapshots    render every scene"
	@echo "make e2e          real-agent end-to-end check through AgentStore (costs a few cents, haiku)"
	@echo "make adapter      install the pinned claude-agent-acp"
	@echo "make clean        remove .build and build/"

build:
	$(SWIFT_BUILD)

cli:
	$(SWIFT_BUILD) --product dashy-cli

app:
	./scripts/bundle.sh release

debug-app:
	./scripts/bundle.sh debug

quit:
	-osascript -e 'quit app "Dashy"' >/dev/null 2>&1
	@sleep 1

open:
	open build/Dashy.app

restart: app quit open
	@sleep 2
	@pgrep -fl 'Dashy.app/Contents/MacOS/dashy' || (echo "Dashy did not start"; exit 1)

test:
	./scripts/test.sh

snapshot: build
	@mkdir -p $(SHOTS)
	.build/debug/dashy --snapshot $(or $(SCENE),overview) $(SHOTS)/$(or $(SCENE),overview).png

snapshots: build
	@mkdir -p $(SHOTS)
	@for s in $(SCENES); do \
		timeout 60 .build/debug/dashy --snapshot $$s $(SHOTS)/$$s.png >/dev/null 2>&1 && echo "ok   $$s" || echo "FAIL $$s"; \
	done

e2e: cli
	.build/debug/dashy-cli store
	.build/debug/dashy-cli shared
	.build/debug/dashy-cli rewind
	.build/debug/dashy-cli control

adapter:
	./scripts/install-adapter.sh

clean:
	rm -rf .build build
