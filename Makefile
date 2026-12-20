.PHONY: all app deps bootstrap gen build run try lint check-configs test test-changed e2e perf clean
CONFIG ?= Debug
# Dew's glass is our own in every build (MaxGlass.swift): plain `make build` is the product.
# `GLASS=lab` (its old name `GLASS=max` still works): the developer-only lab build, `DEW_MAX_GLASS_LAB` (the switches,
# keys, toasts, strict, proof and an Apple's-glass arm for benchmarks; never a build people get), beside the product in
# build/DerivedData-maxglass. Same commit, same engine; scripts/dev-app.sh --glass-lab opens it.
GLASS ?=
ifneq ($(filter-out lab max,$(GLASS)),)
$(error GLASS=$(GLASS): only GLASS=lab (or its old name max) is left; plain `make build` is Dew's own glass)
endif
GLASS_LAB := $(filter lab max,$(GLASS))
# `E2E=off`: Debug as Release ships it, without the test harness (no DEW_E2E, Sources/DewApp/Testing left out of the
# app, and the DewHarness bundle compiles nothing, so embed-cef.sh copies none), in build/DerivedData-shipped. The
# incremental check that product code names nothing of the harness; Release proves the same in a whole-module build.
E2E ?=
ifneq ($(filter-out off,$(E2E)),)
$(error E2E=$(E2E): only E2E=off (a build without the test harness))
endif
# `PUBLIC=1`: the app as the public repository builds it, from the same checkout: project.yml's `# private-begin` …
# `# private-end` stanzas (the private repository's own Private/ folder) left out, in build/DerivedData-public. A tree
# without Private/ (the public repository) builds the same with plain `make build`. docs/public-repo.md.
PUBLIC ?=
ifneq ($(filter-out 1,$(PUBLIC)),)
$(error PUBLIC=$(PUBLIC): only PUBLIC=1 (the build the public repository makes))
endif
# `ARCH=x86_64` (Intel Macs) or `ARCH=universal` (both, as releases ship): the app for those Macs, against that arch's
# engine (`make bootstrap ARCH=…` fetches it as ThirdParty/cef/current-<arch>), in a DerivedData of its own so it never
# replaces the arm64 build. arm64, the default, is today's build. Only from the command line: an ARCH in the
# environment (some shells and tools set one) never changes what `make` builds.
ARCH := $(if $(filter command line,$(origin ARCH)),$(ARCH),arm64)
ifneq ($(filter-out arm64 x86_64 universal,$(ARCH)),)
$(error ARCH=$(ARCH): arm64 (the default), x86_64 or universal)
endif
ARCH_NON_DEFAULT := $(filter-out arm64,$(ARCH))
CEF_LINK := ThirdParty/cef/current$(if $(ARCH_NON_DEFAULT),-$(ARCH))
DERIVED := build/DerivedData$(if $(GLASS_LAB),-maxglass)$(if $(E2E),-shipped)$(if $(PUBLIC),-public)$(if $(ARCH_NON_DEFAULT),-$(ARCH))
# A public build from this checkout names no server and no usage stats project (only one in the build's environment), as
# the public repository's doesn't (Config/Backend.xcconfig would read Private/Config/Server.xcconfig here).
GLASS_FLAGS := $(if $(GLASS_LAB),DEW_GLASS_CONDITION=DEW_MAX_GLASS_LAB) \
  $(if $(PUBLIC),DEW_SERVER_URL= DEW_APPLE_SERVICES_ID= DEW_APPLE_REDIRECT_URL= DEW_APPLE_BROWSER_RETURN_URL= DEW_PRIVATE_EXPECTED= \
    DEW_POSTHOG_KEY=$(DEW_POSTHOG_KEY)) \
  $(if $(E2E),DEW_E2E_CONDITION_$(CONFIG)= 'DEW_HARNESS_EXCLUDES_$(CONFIG)=$$(DEW_HARNESS_EXCLUDES_Release)' \
    'DEW_HARNESS_SOURCES_$(CONFIG)=*') \
  $(if $(ARCH_NON_DEFAULT),DEW_ARCH=$(ARCH) 'ARCHS=$(if $(filter universal,$(ARCH)),arm64 x86_64,$(ARCH))' ONLY_ACTIVE_ARCH=NO)
# Extra xcodebuild options for build and test, for example a cap on parallel compile jobs on a shared Mac:
# `make build XCODEBUILD_FLAGS='-jobs 3'`. Empty by default.
XCODEBUILD_FLAGS ?=
APP := $(DERIVED)/Build/Products/$(CONFIG)/Dew.app

# Clean checkout → runnable app: `make` (installs missing xcodegen/cmake/ninja via Homebrew, fetches CEF, builds).
all: app

app: deps bootstrap build

deps:
	@command -v xcodegen >/dev/null || brew install xcodegen
	@command -v node >/dev/null || echo "note: Node.js runs the mock backend (scripts/dev-app.sh, make try) and the E2E fixture server (brew install node)"

bootstrap:
	scripts/bootstrap-cef.sh --arch $(ARCH)

gen:
ifeq ($(PUBLIC),1)
	@mkdir -p build && sed '/# private-begin/,/# private-end/d' project.yml > build/project-public.yml
	xcodegen generate --quiet --spec build/project-public.yml --project-root . --project .
else
	xcodegen generate --quiet
endif

# Dew's UI is AppKit only: after the build, scripts/check-no-swiftui.sh fails it when any Mach-O in the app links or
# imports SwiftUI, SwiftUICore or AttributeGraph (the source side is `make lint`'s no-SwiftUI rule).
build: gen
	@test -e "$(CEF_LINK)/include/cef_app.h" || { echo "No engine for ARCH=$(ARCH) at $(CEF_LINK): run make bootstrap$(if $(ARCH_NON_DEFAULT), ARCH=$(ARCH)) first." >&2; exit 2; }
	xcodebuild -project Dew.xcodeproj -scheme Dew -configuration $(CONFIG) -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) build
	scripts/check-no-swiftui.sh "$(APP)"

# The build's default profile, on the real backend: ~/Library/Application Support/Dew (com.dewbrowser.macos.dev) for a
# Debug build, or "Dew (<bundle id>)" for the id Config/identity.local.xcconfig gives it; a Release build opens the
# installed app's, ~/Library/Application Support/Dew.
run: build
	open -n "$(APP)" --args --use-mock-keychain

# This checkout's own instance: its profile in /tmp, a mock backend, signed in to a demo account (scripts/dev-app.sh).
# Debug, or CONFIG=Release (what ships); any other CONFIG stops before building.
ifneq ($(filter-out Debug Release,$(CONFIG)),)
try:
	@echo "make try: CONFIG=$(CONFIG) isn't one it runs: Debug, or Release (what ships)"; exit 2
else
try: build
	scripts/dev-app.sh --this-desktop $(if $(filter Release,$(CONFIG)),--release) $(if $(GLASS_LAB),--glass-lab) $(if $(ARCH_NON_DEFAULT),--app "$(APP)")
endif

# `make test` runs the unit test classes the change can break (scripts/unit-tests-for-change.py; HACKING.md, "Unit
# tests"), and everything when unsure. The change is the base to the working tree, plus every file a commit since
# the base touched. The base is UNIT_BASE=<commit>, else the last head whose run of its pick passed, when HEAD descends
# from it on the same PR base, else the merge-base of HEAD with origin/main (main without an origin); a run of a clean
# checkout with no UNIT_BASE is remembered for the next (the picker's "The last head that passed"). It runs everything
# when HEAD is on main or has the main branch out (an empty change never runs nothing), when there's no such ref, or in
# a copy whose origin is a folder (UNIT_BASE gives it a base). Private/, as a checkout of its own, counts from its own
# base (its merge-base with its main): with HEAD on main, a change in Private/ alone (commits since that base, or
# uncommitted or untracked files) is picked from, but Private/ with its main branch out and commits ahead runs
# everything (they are its main's). UNIT_ALL=1 runs everything by hand, and wins over UNIT_BASE: it is the explicit ask
# for the full run (UNIT_ALL=0 is ignored).
# UNIT_HEAD=<commit> is a guard: it must be the commit the checkout has out, or the run is ALL. All three count only
# from the command line, never from the environment. The first line says which mode ran and why. Every full run, and
# a selective one whose change touches project.yml or Config/, first runs the configurations check
# (`make check-configs`).
UNIT_BASE := $(if $(filter command line,$(origin UNIT_BASE)),$(UNIT_BASE))
UNIT_HEAD := $(if $(filter command line,$(origin UNIT_HEAD)),$(UNIT_HEAD))
UNIT_FULL := $(if $(filter command line,$(origin UNIT_ALL)),$(filter-out 0,$(UNIT_ALL)))
# The tests find their fixtures in this checkout (Tests/DewCoreTests/TestCheckout.swift): xcodebuild hands TEST_RUNNER_
# variables to them without the prefix.
UNIT_TEST = TEST_RUNNER_DEW_TEST_CHECKOUT='$(CURDIR)' xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) test
CHECK_CONFIGS = python3 scripts/check-release-e2e.py
PICKER = python3 scripts/unit-tests-for-change.py
UNIT_BUILD = xcodebuild -project Dew.xcodeproj -scheme Dew -configuration Debug -derivedDataPath $(DERIVED) -quiet $(GLASS_FLAGS) $(XCODEBUILD_FLAGS) build-for-testing

# The rules that need the source text alone (scripts/lint.py: no system tooltips, every pointer handler's
# `// Pointer action:` mark). Python 3, no build: runs on Linux too. `make test` runs it first, the selective run too.
lint:
	python3 scripts/lint.py

test: lint gen
ifneq ($(ARCH_NON_DEFAULT),)
	@echo "make test runs the unit tests for this Mac's chip (arm64): leave ARCH out" >&2; exit 2
endif
ifneq ($(strip $(UNIT_FULL)),)
	@echo "unit tests: full run (UNIT_ALL=$(UNIT_FULL))"; $(CHECK_CONFIGS) || exit $$?; \
	heads="$$($(PICKER) --tested-heads 2>/dev/null)"; mkdir -p $(DERIVED) && touch $(DERIVED)/.unit-changed-start; \
	echo "$(UNIT_TEST)"; $(UNIT_TEST); rc=$$?; \
	[ -z "$$heads" ] || $(PICKER) --record-run --tested "$$heads" --exit $$rc --derived $(DERIVED) --label "make test" \
	  $(XCODEBUILD_FLAGS); exit $$rc
else
	@base='$(strip $(UNIT_BASE))'; heads=; \
	if [ -n "$$base" ] || [ -n '$(strip $(UNIT_HEAD))' ]; then \
	  if [ -n "$$base" ]; then echo "unit tests: selective, base $$base (UNIT_BASE); UNIT_ALL=1 runs everything"; \
	  else base="$$($(PICKER) --default-base)" || { base=ALL; echo "unit tests: full run (the base choice failed)"; }; fi; \
	  if [ "$$base" = ALL ]; then sel=ALL; \
	  else sel="$$($(PICKER) --xcodebuild "$$base" $(UNIT_HEAD))" || exit 1; fi; \
	  if [ "$$sel" = ALL ] || ! git diff --quiet "$$base" -- project.yml Config || \
	     [ -n "$$(git ls-files --others --exclude-standard -- project.yml Config)" ]; then $(CHECK_CONFIGS) || exit $$?; fi; \
	else \
	  heads="$$($(PICKER) --tested-heads 2>/dev/null)"; \
	  sel="$$($(PICKER) --xcodebuild)" || { sel=ALL; echo "unit tests: full run (the pick failed)"; }; \
	  [ "$$sel" != ALL ] || { $(CHECK_CONFIGS) || exit $$?; }; \
	fi; \
	case "$$sel" in \
	  NONE) echo "$(UNIT_BUILD)"; $(UNIT_BUILD) || exit $$?; \
	        echo "unit tests: no unit tests apply to this change (the scheme built; selective, not the full run)"; exit 0 ;; \
	esac; \
	mkdir -p $(DERIVED) && touch $(DERIVED)/.unit-changed-start; \
	if [ "$$sel" = ALL ]; then echo "$(UNIT_TEST)"; $(UNIT_TEST); rc=$$?; only=; \
	else echo "$(UNIT_TEST) $$sel"; $(UNIT_TEST) $$sel; rc=$$?; only="$$sel"; \
	  $(PICKER) --check-run $(DERIVED) $(XCODEBUILD_FLAGS) $$sel || { [ $$rc -ne 0 ] || rc=1; }; fi; \
	[ -z "$$heads" ] || $(PICKER) --record-run --tested "$$heads" --exit $$rc --derived $(DERIVED) --label "make test" \
	  $(XCODEBUILD_FLAGS) $$only; \
	[ -z "$$only" ] || echo "unit tests: selective run, exit $$rc (green = the FAIL lines; the full run is make test UNIT_ALL=1)"; \
	exit $$rc
endif

# The selective run from a base of your choice: `make test-changed BASE=<commit>` (HEAD=<commit> optional, as UNIT_HEAD).
BASE := $(if $(filter command line,$(origin BASE)),$(BASE))
HEAD := $(if $(filter command line,$(origin HEAD)),$(HEAD))
test-changed:
	@test -n "$(BASE)" || { echo "usage: make test-changed BASE=<commit> [HEAD=<commit>]"; exit 2; }
	@$(MAKE) --no-print-directory test UNIT_BASE=$(BASE) UNIT_HEAD=$(HEAD)

ifeq ($(E2E),off)
e2e:
	@echo 'make e2e needs the test harness. Remove E2E=off.' >&2; exit 2
else ifneq ($(filter $(CONFIG),Debug ReleaseE2E),$(CONFIG))
e2e:
	@echo 'make e2e needs CONFIG=Debug or CONFIG=ReleaseE2E.' >&2; exit 2
else
e2e: build
	scripts/run-e2e.sh --app "$(APP)"
endif

# Perf builds ReleaseE2E, Release with the test harness compiled in (project.yml, `configs:`).
perf:
	scripts/run-perf.sh

# ReleaseE2E differs from Release (what ships) only by the test harness's DEW_E2E condition (also in `make test`).
check-configs: gen
	$(CHECK_CONFIGS)

clean:
	scripts/dev-app.sh stop --all
	rm -rf build Dew.xcodeproj

# Dew's own checkouts add more targets from Private/; a tree without it has none.
-include Private/private.mk
