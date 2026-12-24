SHELL := /bin/bash

.PHONY: all up update down logs restart check-env get-root-hints tune-host

all: up

check-env:
	@if [ ! -f .env ]; then \
		echo "ERROR: .env file not found. Please create it from .env-example."; \
		exit 1; \
	fi
	@umask 077; mkdir -p adguard/conf wireguard/conf

get-root-hints:
	@if [ -s ./unbound/root.hints ]; then \
		echo "Keeping existing root.hints."; \
	elif [ -s /usr/share/dns/root.hints ]; then \
		cp /usr/share/dns/root.hints ./unbound/root.hints; \
	else \
		wget https://www.internic.net/domain/named.root -O ./unbound/root.hints.tmp && \
		test -s ./unbound/root.hints.tmp && \
		mv ./unbound/root.hints.tmp ./unbound/root.hints; \
	fi
	@chmod 644 ./unbound/root.hints

up: check-env get-root-hints
	docker compose up -d --remove-orphans

update: check-env get-root-hints
	docker compose pull
	docker compose up -d

down:
	docker compose down

logs:
	docker compose logs -f

restart:
	docker compose restart

# Optional host administration only. No stack operation depends on this.
tune-host:
	@echo "Applying host system tuning for Unbound..."
	sysctl -w net.core.rmem_max=4194304
	sysctl -w net.core.wmem_max=4194304
