# Raccourcis du projet. "make help" liste les commandes.
#
# Deux endroits d'où lancer les commandes :
#  - ton poste : crée/éteint les VMs (provider) et prépare le poste de pilotage (une fois)
#  - le poste de pilotage (vm-ansible) : lance tous les déploiements Ansible (make ssh)
# Venv du dépôt (ton poste) ou celui du poste de pilotage (~/.venv, créé par le rôle ansible_controller)
VENV      ?= $(if $(wildcard .venv/bin/ansible-playbook),.venv,$(HOME)/.venv)
BIN       := $(VENV)/bin
UF_ROLE   := ansible/roles/splunk_universalforwarder
SSH_KEY   ?= $(HOME)/.ssh/devsecops_lab
# Provider d'infrastructure : azure, proxmox, esxi, aws (voir providers/)
PROVIDER  ?= azure
LAB       := providers/$(PROVIDER)/lab.sh
# Inventaire généré par le provider, utilisé seulement depuis ton poste (IP publique + rebond)
INV_PROV  := inventories/$(PROVIDER)/hosts.yml
# Secrets propres à chaque lab (Azure garde son fichier historique) ; copiés sur vm-ansible sous lab.secrets.yml
SECRETS   := .secrets/$(if $(filter azure,$(PROVIDER)),lab,$(PROVIDER)).secrets.yml
ANSIBLE_IP = $$($(BIN)/ansible-inventory -i $(INV_PROV) --host vm-ansible | jq -r .ansible_host)
GITLAB_IP  = $$($(BIN)/ansible-inventory -i $(INV_PROV) --list | jq -r '.gitlab.hosts[0] as $$h | ._meta.hostvars[$$h].ansible_host')
GH_REPO   ?= chawky13090/devsecops-ydays

export PATH := $(abspath $(BIN)):$(PATH)

.PHONY: help venv lint test lab-plan lab-up lab-stop lab-start lab-status lab-down lab-myip controller secrets gitlab-remote ssh deploy tunnel tunnel-semaphore

help: ## Liste les commandes
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-11s %s\n", $$1, $$2}'

venv: ## (poste ou contrôleur) Installe Ansible et les linters dans .venv
	python3 -m venv $(VENV)
	$(BIN)/pip install -q -r requirements-controleur.txt
	$(BIN)/ansible-galaxy collection install -r requirements.yml

lint: ## yamllint + ansible-lint
	$(BIN)/yamllint .
	$(BIN)/ansible-lint

test: ## (sur vm-molecule) Test Molecule du rôle UF avec Podman rootless
	cd $(UF_ROLE) && $(HOME)/.venv-molecule/bin/molecule test -s podman

lab-plan: ## Affiche le profil de tailles (LAB_PROFILE=etudiant|complet) et le quota de la région, sans rien créer
	$(LAB) plan

lab-up: ## Crée l'infrastructure chez le provider (PROVIDER=azure par défaut)
	$(LAB) up

lab-stop: ## Éteint les VMs (stoppe le coût de calcul)
	$(LAB) stop

lab-start: ## Redémarre les VMs
	$(LAB) start

lab-status: ## Affiche les VMs
	$(LAB) status

lab-myip: ## Autorise ta nouvelle IP publique en SSH
	$(LAB) myip

lab-down: ## Supprime toute l'infrastructure
	$(LAB) down

controller: ## (une fois, depuis ton poste) Prépare le poste de pilotage vm-ansible
	$(BIN)/ansible-playbook -i $(INV_PROV) playbooks/ansible_controller_deploy_playbook.yml --tags controller_key
	scripts/register_deploy_key.sh $(INV_PROV) $(GH_REPO) $(PROVIDER)
	$(BIN)/ansible-playbook -i $(INV_PROV) playbooks/ansible_controller_deploy_playbook.yml

secrets: ## (ton poste) Génère les secrets s'ils n'existent pas, puis les copie sur vm-ansible
	scripts/generate_secrets.sh $(SECRETS)
	ssh -i $(SSH_KEY) ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' $(INV_PROV)) 'mkdir -p -m 700 devsecops/.secrets'
	scp -i $(SSH_KEY) $(SECRETS) ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' $(INV_PROV)):devsecops/.secrets/lab.secrets.yml

gitlab-remote: ## (ton poste) Clé SSH + remote "gitlab" pour pousser vers le GitLab du lab
	scripts/setup_gitlab_remote.sh

ssh: ## Te connecte au poste de pilotage (vm-ansible)
	ssh -i $(SSH_KEY) -t ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' $(INV_PROV)) 'cd devsecops && exec bash -l'

deploy: ## (sur vm-ansible) Déploie tout : socle, Molecule/Podman, K3s, GitLab, Runner, Renovate
	@test -f .secrets/lab.secrets.yml || { echo "Secrets absents : lance 'make secrets' depuis ton poste"; exit 1; }
	$(BIN)/ansible-playbook playbooks/site_playbook.yml -e @.secrets/lab.secrets.yml

lab-all: ## (ton poste) TOUT en une commande : infra, poste de pilotage, secrets, déploiement Ansible
	$(MAKE) lab-up
	$(MAKE) inventory-check
	$(MAKE) controller
	$(MAKE) secrets
	$(MAKE) deploy-remote
	@echo "Lab prêt. Semaphore : make tunnel-semaphore PROVIDER=$(PROVIDER) ; GitLab : make tunnel PROVIDER=$(PROVIDER)"

inventory-check: ## (ton poste) Vérifie que l'inventaire du poste de pilotage est commité et poussé (vm-ansible clone GitHub)
	@f=inventories/$(PROVIDER)_lab/hosts.yml; [ "$(PROVIDER)" = azure ] && f=inventories/lab/hosts.yml; \
	git ls-files --error-unmatch $$f >/dev/null 2>&1 && git diff --quiet HEAD -- $$f && git diff --quiet @{u} -- $$f \
	  || { echo "$$f (généré par Terraform) n'est pas commité et poussé : vm-ansible ne le verrait pas."; \
	       echo "  git add $$f && git commit -m 'Inventaire du lab' && git push   puis relance la commande"; exit 1; }

deploy-remote: ## (ton poste) Met à jour le dépôt sur vm-ansible et y lance "make deploy"
	ssh -i $(SSH_KEY) ansible-user@$(ANSIBLE_IP) 'export LC_ALL=C.UTF-8 LANG=C.UTF-8; cd devsecops && git pull --ff-only -q && make deploy'

tunnel-semaphore: ## Tunnel SSH vers Semaphore (vm-ansible) : http://localhost:3000
	ssh -i $(SSH_KEY) -N -L 3000:127.0.0.1:3000 ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' $(INV_PROV))

tunnel: ## Tunnel SSH vers vm-k3s-ci : https://localhost:8443
	ssh -i $(SSH_KEY) -N -L 8443:$(GITLAB_IP):443 ansible-user@$$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' $(INV_PROV))
