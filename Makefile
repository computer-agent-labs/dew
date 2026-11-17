.PHONY: all app deps bootstrap gen build run try test e2e perf clean
CONFIG ?= Debug
# `GLASS=max`: the "max glass" twin (our own glass in place of Liquid Glass; MaxGlass.swift), built beside today's app
# in build/DerivedData-maxglass. Same commit, same engine; scripts/dev-app.sh --max-glass opens it. It is the lab:
# `DEW_MAX_GLASS` and `DEW_MAX_GLASS_LAB` (the switches, keys, toasts, strict and proof).
# `GLASS=own`: the product build of our glass, `DEW_MAX_GLASS` alone (our glass, desktop picture, colour c3, fixed; no
# lab), in build/DerivedData-ownglass; scripts/dev-app.sh --own-glass opens it.
GLASS ?=
DERIVED := build/DerivedData$(if $(filter max,$(GLASS)),-maxglass)$(if $(filter own,$(GLASS)),-ownglass)
GLASS_FLAGS := $(if $(filter max,$(GLASS)),DEW_GLASS_CONDITION='DEW_MAX_GLASS DEW_MAX_GLASS_LAB')$(if $(filter own,$(GLASS)),DEW_GLASS_CONDITION=DEW_MAX_GLASS)
# Extra xcodebuild options for build and test, for example a cap on parallel compile jobs on a shared Mac:
# `make build XCODEBUILD_FLAGS='-jobs 3'`. Empty by default.
XCODEBUILD_FLAGS ?=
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
	xcodebuild -project Dew.xcodeproj -scheme Dew -configuration $(CONFIG) -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) build

# The build's default profile, on the real backend: ~/Library/Application Support/Dew (com.dewbrowser.macos.dev) for a
# Debug build, or "Dew (<bundle id>)" for the id Config/identity.local.xcconfig gives it; a Release build opens the
# installed app's, ~/Library/Application Support/Dew.
run: build
	open -n "$(APP)" --args --use-mock-keychain

# This checkout's own instance: its profile in /tmp, a mock backend, signed in to a demo account (scripts/dev-app.sh).
try: build
	scripts/dev-app.sh $(if $(filter Release,$(CONFIG)),--release) $(if $(filter max,$(GLASS)),--max-glass)$(if $(filter own,$(GLASS)),--own-glass)

test: gen
	xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) test

e2e: build
	scripts/run-e2e.sh

perf:
	CONFIG=Release scripts/run-perf.sh

clean:
	scripts/dev-app.sh stop --all
	rm -rf build Dew.xcodeproj
