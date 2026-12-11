# Dashy — common tasks. Swift needs network for the first package resolve (SwiftTerm).
# The default swiftbuild backend fails with only CommandLineTools installed, so everything uses native.

SWIFT_BUILD := swift build --build-system native
SCENES := overview settings-health settings-health-problem widgets widgets-open widgets-gallery notes notes-strip notes-search notes-go notes-preview narrow bookmarks board schedules newschedule scheduleedit focus summary shell queued afterfree retry compaction question plan newagent newagent-message newlink review review-multi review-fold review-find review-cursor files files-peek filepopup filepopup-expanded filepopup-share terminal menubar menubar-compose menubar-search menubar-more empty nomatch grouped-project grouped-status grouped-folded archived-empty archived palette-filter pendingedit longcommand urlrequest review-status icons chatcode inline-widget btw btw-past btw-ask settings-remote settings-shortcuts settings-chat chatrail settings-providers providers-overview providers-sheet model-picker model-picker-search effort-capsule effort-capsule-off
SHOTS := build/shots

.PHONY: iroh help build cli app debug-app debug-open dev link open test snapshot snapshots e2e adapter mermaid clean

help:
	@echo "make build        debug build of everything (app, dashy-cli, DashyCore)"
	@echo "make iroh        build the dashy-iroh sidecar (cargo)"
	@echo "make app          release build/Dashy.app"
	@echo "make debug-open   build and start a separate Dashy Debug next to the running one"
	@echo "make dev          watch Sources/, rebuild and relaunch Dashy Debug on every change"
	@echo "make open         build and open build/Dashy.app"
	@echo "make link         build the bundle, link it into /Applications and dashy, dashy-cli into ~/.local/bin"
	@echo "make test         unit tests (swift-testing via CommandLineTools)"
	@echo "make snapshot SCENE=overview   render one scene to $(SHOTS)/<scene>.png"
	@echo "make snapshots    render every scene"
	@echo "make e2e          real-agent end-to-end check through AgentStore (costs a few cents, haiku)"
	@echo "make adapter      install the pinned claude-agent-acp"
	@echo "make mermaid      install the pinned mermaid.js for the Android build (the Mac app renders diagrams with the bundled pele)"
	@echo "make clean        remove .build and build/"

build:
	$(SWIFT_BUILD)

cli:
	$(SWIFT_BUILD) --product dashy-cli

app:
	./scripts/bundle.sh release

# A debug-config "Dashy Debug" app: own bundle id, own data folder, faintly warm window.
debug-app:
	APP_NAME="Dashy Debug" BUNDLE_ID=dev.meain.dashy.debug URL_SCHEME=dashy-debug ./scripts/bundle.sh debug

# Build it and start it detached, next to the running Dashy (never quits anything, never takes focus).
debug-open: debug-app
	@(nohup "build/Dashy Debug.app/Contents/MacOS/dashy" >/dev/null 2>&1 &)
	@sleep 2
	@pid=$$(pgrep -f 'Dashy Debug.app/Contents/MacOS/dashy' | head -1); \
	  [ -n "$$pid" ] || { echo "Dashy Debug did not start"; exit 1; }; \
	  echo "Dashy Debug running (pid $$pid), behind your windows"

# Watch Sources/, rebuild and relaunch Dashy Debug on every change (needs entr).
dev:
	./scripts/dev.sh

open: app
	open build/Dashy.app

# Link the release bundle into /Applications and the CLI/app binaries into ~/.local/bin.
# The links point into build/Dashy.app, so `make app` updates what they run.
link: app
	ln -sfn "$(CURDIR)/build/Dashy.app" /Applications/Dashy.app
	mkdir -p $(HOME)/.local/bin
	ln -sfn "$(CURDIR)/build/Dashy.app/Contents/MacOS/dashy-cli" $(HOME)/.local/bin/dashy-cli
	ln -sfn "$(CURDIR)/build/Dashy.app/Contents/MacOS/dashy" $(HOME)/.local/bin/dashy
	@ls -l /Applications/Dashy.app $(HOME)/.local/bin/dashy $(HOME)/.local/bin/dashy-cli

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
	.build/debug/dashy-cli parallel
	.build/debug/dashy-cli summarize
	.build/debug/dashy-cli compactcheck
	.build/debug/dashy-cli control

adapter:
	./scripts/install-adapter.sh

mermaid:
	./scripts/install-mermaid.sh

clean:
	rm -rf .build build

# The iroh sidecar only (release); `make app` builds and bundles it too.
iroh:
	cd iroh && cargo build --release
