.PHONY: init preflight setup status actions-status actions-verify scenario down bundle-images load-images

init:
	./scripts/init-config.sh

preflight: init
	./scripts/preflight.sh

setup: preflight
	./scripts/setup.sh

status:
	./scripts/status.sh

actions-status:
	./scripts/actions-status.sh

actions-verify:
	./scripts/verify-actions.sh

scenario:
	./scripts/run-scenario.sh

down:
	./scripts/down.sh

bundle-images: init
	./scripts/bundle-images.sh

load-images: init
	./scripts/load-images.sh
