# The front door. Everything real is a script in Tools; this is the index, so
# that "what can I run here" has an answer at the root without the root holding
# five shell scripts.
#
# Nothing is wrapped that would be worse for being wrapped. Every target below
# is the no-argument case, which is the one worth a short name. Anything that
# takes an argument (a test filter, a ref, a tag) is run directly:
#
#   ./Tools/test-core.sh DiffParser
#   ./Tools/master.sh v0.3.0
#   ./Tools/release.sh --tag v1.4.0
#
# Make is not doing any dependency tracking here and is not meant to. Swift
# Package Manager already knows what needs rebuilding, and a Makefile that
# tried to second-guess it would be wrong the first time a file moved.

.DEFAULT_GOAL := help
.PHONY: help build test test-browser app run lint swiftlint master dev dev-fast dev-db preview preview-clean settings-probe subagents release dmg

help: ## Show this list
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  make %-10s %s\n", $$1, $$2}'
	@echo
	@echo "  Anything that takes an argument is run directly. See the head of this file."

build: ## Compile every target, app included, the way CI does
	swift build

test: ## Run the Core suite without building the app target
	./Tools/test-core.sh

test-browser: ## Run the browser scripts in a real page, offscreen
	./Tools/test-browser-scripts.sh

app: ## Assemble a debug UplinkDev.app
	./Tools/build.sh

run: ## Assemble a release UplinkDev.app and launch it
	./Tools/build.sh -r --run

lint: ## Check the house rules no off the shelf linter knows
	./Tools/house-rules.sh

swiftlint: ## Check the rules SwiftLint knows, against .swiftlint.yml
	./Tools/swiftlint.sh

master: ## Build HEAD and install it to ~/Applications/UplinkDev.app
	./Tools/master.sh

dev: ## Build HEAD as UplinkDev (Dev), a second app that cannot reach the real data
	./Tools/dev-build.sh

dev-fast: ## Build current edits as UplinkDev (Dev) with an incremental debug build
	./Tools/dev-build.sh --fast

dev-db: ## Copy the real database into UplinkDev (Dev)'s own container
	./Tools/dev-db.sh

preview: ## Build this worktree's own preview app into .build/preview
	./Tools/dev-build.sh --preview

preview-clean: ## Remove this worktree's preview app, its data and its build cache
	./Tools/preview-clean.sh

settings-probe: ## Open every settings page in the invisible preview, narrowest and wide, and fail on overflow
	./Tools/dev-build.sh --preview
	./Tools/settings-layout-probe.sh

subagents: ## Build HEAD as UplinkDev Subagents, a third app for trying the subagent work out
	./Tools/subagents-build.sh

release: ## Build, sign, notarise and staple a zip and a disk image you can send
	./Tools/release.sh

dmg: ## Wrap the newest built UplinkDev.app in the disk image
	./Tools/dmg/build.sh
