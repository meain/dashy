# Dashy — common tasks. Swift needs network for the first package resolve (SwiftTerm).
# The default swiftbuild backend fails with only CommandLineTools installed, so everything uses native.

SWIFT_BUILD := swift build --build-system native
SCENES := overview narrow bookmarks schedules newschedule scheduleedit focus summary question plan newagent newagent-message review history files terminal menubar menubar-compose menubar-search empty
SHOTS := build/shots

.PHONY: help build cli app debug-app debug-open link restart open quit test snapshot snapshots e2e adapter clean

help:
	@echo "make build        debug build of everything (app, dashy-cli, DashyCore)"
	@echo "make app          release build/Dashy.app"
	@echo "make debug-open   build and start a separate Dashy Debug next to the running one"
	@echo "make restart      release bundle, quit the running Dashy, open the new one"
	@echo "make link         build the bundle, link it into /Applications and dashy, dashy-cli into ~/.local/bin"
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

# A debug-config "Dashy Debug" app: own bundle id and a faintly warm window, same data as the primary.
debug-app:
	APP_NAME="Dashy Debug" BUNDLE_ID=dev.meain.dashy.debug ./scripts/bundle.sh debug

# Build it and start it detached, next to the running Dashy (never quits anything).
debug-open: debug-app
	@(nohup "build/Dashy Debug.app/Contents/MacOS/dashy" >/dev/null 2>&1 &)
	@sleep 2
	@pid=$$(pgrep -f 'Dashy Debug.app/Contents/MacOS/dashy' | head -1); \
	  [ -n "$$pid" ] || { echo "Dashy Debug did not start"; exit 1; }; \
	  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $$pid) to true"; \
	  echo "Dashy Debug running (pid $$pid)"

quit:
	-osascript -e 'quit app "Dashy"' >/dev/null 2>&1
	@sleep 1

open:
	open build/Dashy.app

restart: app quit open
	@sleep 2
	@pgrep -fl 'Dashy.app/Contents/MacOS/dashy' || (echo "Dashy did not start"; exit 1)

# Link the release bundle into /Applications and the CLI/app binaries into ~/.local/bin (like monica).
# The links point into build/Dashy.app, so `make app` / `make restart` update what they run.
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
	.build/debug/dashy-cli summarize
	.build/debug/dashy-cli control

adapter:
	./scripts/install-adapter.sh

clean:
	rm -rf .build build
