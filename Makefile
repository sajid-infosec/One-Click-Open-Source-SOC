SHELL := /bin/bash
.DEFAULT_GOAL := help

COMPOSE := docker compose --env-file ../.env
DOCKER_DIR := docker

.PHONY: help install install-core status start stop restart logs ps pull \
        lint validate clean uninstall sync-intel link-intelowl connect-wazuh

help: ## Show this help
	@echo "One Click Open Source SOC"
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo ""

install: ## Run the installer for this OS
	@case "$$(uname -s)" in \
	  Linux)  sudo ./install.sh ;; \
	  Darwin) ./install-macos.sh ;; \
	  *) echo "On Windows run: .\\install-windows.ps1"; exit 1 ;; \
	esac

install-core: ## Install the lighter core profile
	@case "$$(uname -s)" in \
	  Linux)  sudo ./install.sh --profile core ;; \
	  Darwin) ./install-macos.sh --profile core ;; \
	  *) echo "On Windows run: .\\install-windows.ps1 -Profile core"; exit 1 ;; \
	esac

status: ## What is running, and on which port
	@./scripts/status.sh

start: ## Start the lab
	@./scripts/start.sh

stop: ## Stop the lab, keep data
	@./scripts/stop.sh

restart: stop start ## Stop then start

logs: ## Follow logs (make logs S=iris-app, or S=intelowl)
	@./scripts/logs.sh $(S)

ps: ## docker compose ps
	@cd $(DOCKER_DIR) && $(COMPOSE) --profile full ps

pull: ## Pull the latest pinned images
	@cd $(DOCKER_DIR) && $(COMPOSE) --profile full pull

sync-intel: ## Refresh Wazuh CDB lists from MISP
	@./scripts/sync-misp-to-wazuh.sh

link-intelowl: ## Wire IntelOwl into DFIR-IRIS
	@./scripts/link-iris-intelowl.sh

connect-wazuh: ## Forward Wazuh alerts into DFIR-IRIS
	@./scripts/connect-wazuh-iris.sh

lint: ## shellcheck every shell script
	@shellcheck -x -S warning install.sh install-macos.sh lib/*.sh linux/*.sh scripts/*.sh \
		&& echo "shellcheck: clean"

validate: ## Validate the compose file renders
	@cd $(DOCKER_DIR) && $(COMPOSE) --profile full config -q && echo "compose: valid"

clean: ## Remove generated local artefacts (keeps .env)
	@rm -f install.log
	@rm -rf $(DOCKER_DIR)/config/wazuh_indexer_ssl_certs
	@rm -f $(DOCKER_DIR)/config/wazuh_indexer/internal_users.yml
	@rm -f $(DOCKER_DIR)/config/keycloak/soc-realm.json
	@echo "cleaned"

uninstall: ## Tear the lab down
	@./scripts/uninstall.sh
