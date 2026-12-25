APP := build/Lid Bloom.app
INSTALL_DIR ?= /Applications

# Only ask this user's copy to quit. A graceful shutdown restores the display mapping.
QUIT_APP = if pgrep -x -U "$$(id -u)" "Lid Bloom" >/dev/null; then pkill -TERM -x -U "$$(id -u)" "Lid Bloom"; for i in $$(seq 30); do pgrep -x -U "$$(id -u)" "Lid Bloom" >/dev/null || break; sleep 0.1; done; if pgrep -x -U "$$(id -u)" "Lid Bloom" >/dev/null; then echo 'Quit Lid Bloom and retry.'; exit 1; fi; fi

.PHONY: build test app dist run install uninstall clean

## build: compile everything (debug)
build:
	swift build

## test: run the test suite
test:
	swift run LidBloomTests

## app: build build/Lid Bloom.app
app:
	scripts/build-app.sh

## dist: build, sign, notarize and zip into dist/ (needs SIGN_IDENTITY and NOTARY_PROFILE)
dist:
	@test -n "$(SIGN_IDENTITY)" || { echo "Set SIGN_IDENTITY to your Developer ID Application identity"; exit 1; }
	scripts/build-app.sh
	scripts/notarize.sh

## run: build and open the app
run: app
	$(QUIT_APP)
	open "$(APP)"

## install: copy the app to /Applications (override with INSTALL_DIR=...)
install: app
	$(QUIT_APP)
	rm -rf "$(INSTALL_DIR)/Lid Bloom.app"
	cp -R "$(APP)" "$(INSTALL_DIR)/"
	open "$(INSTALL_DIR)/Lid Bloom.app"

## uninstall: remove the installed app
uninstall:
	$(QUIT_APP)
	rm -rf "$(INSTALL_DIR)/Lid Bloom.app"

clean:
	rm -rf .build build
