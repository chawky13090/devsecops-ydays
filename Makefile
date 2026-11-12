# Raccourcis du projet. "make help" liste les commandes.
VENV      ?= .venv
BIN       := $(VENV)/bin
UF_ROLE   := ansible/roles/splunk_universalforwarder
SSH_KEY   ?= $(HOME)/.ssh/devsecops_lab

export PATH := $(abspath $(BIN)):$(PATH)

.PHONY: help venv lint test lab-up lab-stop lab-start lab-status lab-down lab-myip deploy tunnel

help: ## Liste les commandes
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-11s %s\n", $$1, $$2}'

venv: ## Installe Ansible, Molecule et les linters dans .venv
	python3 -m venv $(VENV)
	$(BIN)/pip install -q -r $(UF_ROLE)/requirements.txt
	$(BIN)/ansible-galaxy collection install -r requirements.yml

lint: ## yamllint + ansible-lint
	$(BIN)/yamllint .
	$(BIN)/ansible-lint

test: ## Test Molecule du rôle UF (Docker en local)
	cd $(UF_ROLE) && molecule test

lab-up: ## Crée le lab Azure (4 VMs) et l'inventaire
	scripts/azure_lab.sh up

lab-stop: ## Désalloue les VMs (stoppe le coût de calcul)
	scripts/azure_lab.sh stop

lab-start: ## Redémarre les VMs
	scripts/azure_lab.sh start

lab-status: ## Affiche les VMs
	scripts/azure_lab.sh status

lab-myip: ## Autorise ta nouvelle IP publique en SSH
	scripts/azure_lab.sh myip

lab-down: ## Supprime tout le lab Azure
	scripts/azure_lab.sh down

deploy: ## Déploie tout (socle, Molecule/Podman, K3s)
	$(BIN)/ansible-playbook playbooks/site_playbook.yml

tunnel: ## Tunnel SSH vers vm-k3s-ci : https://localhost:8443
	ssh -i $(SSH_KEY) -N -L 8443:10.104.1.30:443 ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' inventories/azure/hosts.yml)
