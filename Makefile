.PHONY: all app deps bootstrap gen build run try test e2e perf clean
DERIVED := build/DerivedData
CONFIG ?= Debug
APP := $(DERIVED)/Build/Products/$(CONFIG)/Dew.app

# Clean checkout → runnable app: `make` (installs missing xcodegen/cmake/ninja via Homebrew, fetches CEF, builds).
all: app

app: deps bootstrap build

deps:
	@command -v xcodegen >/dev/null || brew install xcodegen
	@command -v node >/dev/null || echo "note: Node.js is only needed for the E2E fixture server (brew install node)"

bootstrap:
	scripts/bootstrap-cef.sh

gen:
ifeq ($(PUBLIC),1)
	@mkdir -p build && sed '/# private-begin/,/# private-end/d' project.yml > build/project-public.yml
	xcodegen generate --quiet --spec build/project-public.yml --project-root . --project .
else
	xcodegen generate --quiet
endif

build: gen
	xcodebuild -project Dew.xcodeproj -scheme Dew -configuration $(CONFIG) -derivedDataPath $(DERIVED) -quiet build

# Default profile (~/Library/Application Support/Dew).
run: build
	open -n "$(APP)" --args --use-mock-keychain

# Throwaway profile in /tmp (delete the folder, or add --reset-state, to start over).
try: build
	open -n "$(APP)" --args --use-mock-keychain --user-data-dir=/tmp/dew-try

test: gen
	xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet test

e2e: build
	scripts/run-e2e.sh

perf:
	CONFIG=Release scripts/run-perf.sh

clean:
	rm -rf build Dew.xcodeproj
