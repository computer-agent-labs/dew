.PHONY: all app deps bootstrap gen build run try lint test test-changed e2e perf clean twin twin-gen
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

# `make test` runs the unit test classes the change can break (scripts/unit-tests-for-change.py; README.md, "Unit tests
# for a change"), and everything when unsure. The change is the base to the working tree, plus every file a commit since
# the base touched. The base is UNIT_BASE=<commit>, else the merge-base of HEAD with origin/main (main without an
# origin). It runs everything when HEAD is on main or has the main branch out (an empty change never runs nothing), when there's no such ref, or in a copy whose origin is a folder
# (UNIT_BASE gives it a base). UNIT_ALL=1 runs everything by hand, and wins over
# UNIT_BASE: it is the explicit ask for the full run (UNIT_ALL=0 is ignored). UNIT_HEAD=<commit> is a guard: it must
# be the commit the checkout has out, or the run is ALL. All three count only from the command line, never from the
# environment. The first line says which mode ran and why.
UNIT_BASE := $(if $(filter command line,$(origin UNIT_BASE)),$(UNIT_BASE))
UNIT_HEAD := $(if $(filter command line,$(origin UNIT_HEAD)),$(UNIT_HEAD))
UNIT_FULL := $(if $(filter command line,$(origin UNIT_ALL)),$(filter-out 0,$(UNIT_ALL)))
UNIT_TEST = xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) test
UNIT_BUILD = xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) build-for-testing

# The rules that need the source text alone (scripts/lint.py: no system tooltips, every pointer handler's
# `// Pointer action:` mark). Python 3, no build: runs on Linux too. `make test` runs it first, the selective run too.
lint:
	python3 scripts/lint.py

test: lint gen
ifneq ($(strip $(UNIT_FULL)),)
	@echo "unit tests: full run (UNIT_ALL=$(UNIT_FULL))"
	$(UNIT_TEST)
else
	@base='$(strip $(UNIT_BASE))'; \
	if [ -n "$$base" ]; then echo "unit tests: selective, base $$base (UNIT_BASE); UNIT_ALL=1 runs everything"; \
	else base="$$(python3 scripts/unit-tests-for-change.py --default-base)" || \
	  { base=ALL; echo "unit tests: full run (the base choice failed)"; }; fi; \
	if [ "$$base" = ALL ]; then echo "$(UNIT_TEST)"; exec $(UNIT_TEST); fi; \
	sel="$$(python3 scripts/unit-tests-for-change.py --xcodebuild "$$base" $(UNIT_HEAD))" || exit 1; \
	case "$$sel" in \
	  NONE) echo "$(UNIT_BUILD)"; $(UNIT_BUILD) || exit $$?; \
	        echo "unit tests: no unit tests apply to this change (the scheme built; selective, not the full run)"; exit 0 ;; \
	  ALL) echo "$(UNIT_TEST)"; exec $(UNIT_TEST) ;; \
	esac; \
	mkdir -p $(DERIVED) && touch $(DERIVED)/.unit-changed-start; \
	echo "$(UNIT_TEST) $$sel"; $(UNIT_TEST) $$sel; rc=$$?; \
	python3 scripts/unit-tests-for-change.py --check-run $(DERIVED) $$sel || { [ $$rc -ne 0 ] || rc=1; }; \
	echo "unit tests: selective run, exit $$rc (green = the FAIL lines; the full run is make test UNIT_ALL=1)"; exit $$rc
endif

# The selective run from a base of your choice: `make test-changed BASE=<commit>` (HEAD=<commit> optional, as UNIT_HEAD).
BASE := $(if $(filter command line,$(origin BASE)),$(BASE))
HEAD := $(if $(filter command line,$(origin HEAD)),$(HEAD))
test-changed:
	@test -n "$(BASE)" || { echo "usage: make test-changed BASE=<commit> [HEAD=<commit>]"; exit 2; }
	@$(MAKE) --no-print-directory test UNIT_BASE=$(BASE) UNIT_HEAD=$(HEAD)

e2e: build
	scripts/run-e2e.sh

perf:
	CONFIG=Release scripts/run-perf.sh

# The AppKit twin: the same app with no SwiftUI, from twin.yml, into its own DerivedData. Its app
# is $(TWIN_APP). TWIN_BUNDLE_ID=com.dewbrowser.macos for a build the measuring rig compares with today's app.
# `make twin GLASS=max`: the AppKit twin with our own glass in place of Liquid Glass, the lab (the same DEW_MAX_GLASS and
# DEW_MAX_GLASS_LAB conditions and launch arms as today's max-glass build); `make twin GLASS=own`: the product build of
# our glass (DEW_MAX_GLASS alone, as today's GLASS=own). Each into its own DerivedData.
TWIN_DERIVED := build/TwinDerivedData$(if $(filter max,$(GLASS)),-maxglass)$(if $(filter own,$(GLASS)),-ownglass)
TWIN_APP := $(TWIN_DERIVED)/Build/Products/$(CONFIG)/Dew.app

# A build checks sources and the ledger; the merge guard (--merges) runs before each share or push of the twin branch,
# not in a build, so a shallow build clone without the merges' history still builds (TWIN_CHECK_FLAGS= runs it all).
TWIN_CHECK_FLAGS ?= --no-merges

twin-gen:
	python3 scripts/twin-sources.py --check $(TWIN_CHECK_FLAGS)
	xcodegen generate --quiet --spec twin.yml

twin: twin-gen
	xcodebuild -project DewTwin.xcodeproj -scheme Dew -configuration $(CONFIG) -derivedDataPath $(TWIN_DERIVED) -quiet \
	  $(if $(TWIN_BUNDLE_ID),DEW_BUNDLE_ID=$(TWIN_BUNDLE_ID)) $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) build
	scripts/twin-no-swiftui.sh "$(TWIN_APP)"

clean:
	scripts/dev-app.sh stop --all
	rm -rf build Dew.xcodeproj DewTwin.xcodeproj
