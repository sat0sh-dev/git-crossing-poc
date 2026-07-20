.PHONY: init preflight setup status scenario down bundle-images load-images

init:
	./scripts/init-config.sh

preflight: init
	./scripts/preflight.sh

setup: preflight
	./scripts/setup.sh

status:
	./scripts/status.sh

scenario:
	./scripts/run-scenario.sh

down:
	./scripts/down.sh

bundle-images: init
	./scripts/bundle-images.sh

load-images: init
	./scripts/load-images.sh
