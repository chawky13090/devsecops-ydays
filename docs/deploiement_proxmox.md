# Déployer le lab DevSecOps sur Proxmox

**Auteur : Chaouki Boussayri**

Ce guide est fait pour les membres de l'équipe qui veulent recréer le lab sur **leur propre Proxmox**.
Tout est décrit en code : **Terraform** (ou OpenTofu) crée l'infrastructure, **Ansible** configure les VMs.
Une seule commande enchaîne les deux.

> Branche git : **`proxmox`**. La branche `main` contient la version Azure ; les deux ne se mélangent pas.

## 1. Ce que l'on obtient

![Architecture du lab : 6 VMs, deux clusters K3s séparés, flux autorisés et refusés](images/proxmox/architecture.svg)

Le même schéma en texte :

```text
                         Réseau existant du Proxmox (bridge vmbr0), IP statiques
 ┌──────────────┐   SSH    ┌──────────────┐
 │  Ton poste   │ ───────► │  vm-ansible  │  Ansible + Semaphore : seule porte d'entrée
 └──────────────┘          └──────┬───────┘
                                  │ SSH (déploiement)
        ┌──────────────┬──────────┴──────┬─────────────────────┬─────────────────────┐
        ▼              ▼                 ▼                     ▼                     ▼
 ┌─────────────┐ ┌──────────────────┐ ┌───────────┐ ┌────────────────────┐ ┌─────────────┐
 │ vm-molecule │ │ vm-k3s-server-ci │ │ vm-k3s-ci │ │ vm-k3s-server-prod │ │ vm-k3s-prod │
 │ Molecule,   │ │ plan de contrôle │ │ agent CI  │ │ plan de contrôle   │ │ agent prod  │
 │ GitLab      │ │ cluster « ci »   │ │ GitLab CE │ │ cluster « prod »   │ │ applications│
 │ Runner      │ └──────────────────┘ └───────────┘ └────────────────────┘ └─────────────┘
 └─────────────┘   ◄── cluster K3s ci ──►              ◄── cluster K3s prod ──►
```

| VM | Rôle | vCPU / RAM / disque (par défaut) |
|---|---|---|
| `vm-ansible` | Poste de pilotage : Ansible, Semaphore | 2 / 2 Go / 20 Go |
| `vm-molecule` | Tests Molecule (Podman rootless), GitLab Runner | 2 / 3 Go / 30 Go |
| `vm-k3s-server-ci` | Serveur K3s du cluster CI (plan de contrôle seul) | 2 / 2 Go / 20 Go |
| `vm-k3s-ci` | Agent K3s du cluster CI + GitLab CE | 4 / 6 Go / 40 Go |
| `vm-k3s-server-prod` | Serveur K3s du cluster prod (plan de contrôle seul) | 2 / 2 Go / 20 Go |
| `vm-k3s-prod` | Agent K3s du cluster prod (applications) | 2 / 2 Go / 20 Go |

**Total : 14 vCPU, 17 Go de RAM, 150 Go de disque**, sur un seul nœud Proxmox.

## 2. Sécurité en place

| Couche | Protection |
|---|---|
| Réseau (pare-feu Proxmox, Terraform) | Tout est refusé en entrée sauf les flux du tableau ci-dessous. Anti-usurpation d'IP et de MAC. |
| Accès | SSH par clé uniquement, root interdit. Seule `vm-ansible` est joignable depuis l'extérieur. |
| K3s : deux clusters | CI et prod ne partagent ni API, ni base, ni Secrets, ni jeton, ni autorité de certification. |
| K3s : serveurs | Plan de contrôle seul (taint `CriticalAddonsOnly`), Secrets chiffrés, journal d'audit de l'API, réglages noyau CIS. |
| K3s : namespaces `ci` / `prod` | Pod Security « restricted » (pas de root ni de privilèges), réseau fermé par défaut (NetworkPolicies), compte `deployer` limité à son namespace et sans lecture des Secrets, quotas. |
| K3s : placement | Label `node-restriction.kubernetes.io/role` : un agent compromis ne peut pas se faire passer pour un autre. |
| Secrets | Générés localement, propres à chaque lab, jamais dans git. |

### Flux autorisés (tout le reste est refusé)

| Depuis | Vers | Port | Usage |
|---|---|---|---|
| `admin_sources` (ton poste, ton VPN) | `vm-ansible` | 22/tcp | Administration |
| `vm-ansible` | toutes les VMs | 22/tcp, ICMP | Déploiement Ansible |
| `vm-ansible` + agents du cluster | serveur K3s du cluster | 6443/tcp | API Kubernetes |
| membres d'un même cluster | membres du même cluster | 10250/tcp, 8472/udp | kubelet, réseau des pods (flannel) |
| `vm-ansible`, `vm-molecule` | `vm-k3s-ci` | 80, 443/tcp | GitLab |

La sortie vers Internet reste ouverte (paquets, images, Renovate).

### Vérifié sur le lab déployé

Chaque protection a été essayée réellement, pas seulement configurée.

**Pare-feu** : connexions TCP tentées depuis chaque machine. Seul ce qui est prévu passe.

![Tests du pare-feu](images/proxmox/09_parefeu_tests.png)

**Deux clusters séparés**, chacun avec son serveur dédié (taint `CriticalAddonsOnly`) et son namespace « restricted » :

![Les deux clusters K3s](images/proxmox/08_k3s_clusters.png)

**Isolation dans un cluster** : pod privilégié refusé, compte `deployer` limité, réseau fermé par défaut.

![Isolation dans le cluster ci](images/proxmox/10_isolation.png)

**Agent compromis** : il ne peut ni se faire passer pour un nœud de prod, ni joindre le cluster prod.

![Agent compromis](images/proxmox/11_agent_compromis.png)

## 3. Prérequis

### Sur le Proxmox
- Proxmox VE **8.4 ou plus récent** (testé sur 9.1). L'image cloud est importée par l'API (`import-from`).
- Un compte avec les droits de créer des VMs (testé avec un compte du realm `pve`).
- **SSH root** vers le nœud qui héberge les VMs, avec ta clé : il sert uniquement à déposer le fichier
  cloud-init (l'API Proxmox ne sait pas le faire).
- Sur le stockage `local` (ou celui de `files_datastore`), les contenus **`import`** et **`snippets`** activés :
  *Datacenter → Stockage → local → Contenu*.
- **Libres** : 6 VMID (par défaut 9101 à 9106) et 6 adresses IP sur le réseau du bridge.
- Un accès Internet sortant pour les VMs.

### Sur ton poste (Linux)
- **Terraform ≥ 1.6** ou **OpenTofu ≥ 1.6** (le script prend celui qui est installé).
- `make`, `jq`, `curl`, `ssh`, `python3`.
- **GitHub CLI** (`gh`) connecté (`gh auth login`) avec un accès **admin** au dépôt : `make controller`
  y déclare la clé de déploiement (lecture seule) du poste de pilotage.
- Le venv du projet : `make venv` (Ansible et les linters).
- Une clé SSH dédiée au lab : `ssh-keygen -t ed25519 -f ~/.ssh/devsecops_lab -C devsecops-lab`

### Ton propre dépôt
Le poste de pilotage clone le dépôt **depuis GitHub**. Travaille sur ton fork (ou ta copie) et indique-le :
`make ... GH_REPO=<compte>/<dépôt>`, et dans `playbooks/ansible_controller_deploy_playbook.yml` et
`ansible/roles/semaphore_config/defaults/main.yml` (URL du dépôt).

## 4. Paramètres

### `providers/proxmox/terraform/terraform.tfvars`
Copie le modèle et adapte-le **à ton Proxmox** :

```bash
cp providers/proxmox/terraform/terraform.tfvars.example providers/proxmox/terraform/terraform.tfvars
```

| Paramètre | Exemple | À vérifier |
|---|---|---|
| `pve_endpoint` | `https://192.168.1.33:8006/` | URL de l'API |
| `pve_username` | `admin@pve` | compte et realm |
| `pve_node` / `pve_node_ip` | `KOIOS2` / `192.168.1.15` | nœud qui héberge les VMs et son IP SSH |
| `vm_datastore` | `local-lvm` | stockage des disques |
| `files_datastore` | `local` | contenus `import` + `snippets` activés |
| `bridge`, `gateway`, `prefix` | `vmbr0`, `192.168.1.254`, `24` | réseau **existant** (le lab ne le modifie pas) |
| `vms` | VMID, IP, tailles | **VMID et IP libres chez toi** |
| `admin_sources` | `["192.168.1.4/32"]` | **ton IP** vue par les VMs (poste, VPN, routeur Tailscale). Sinon SSH refusé. |
| `enable_datacenter_firewall` | `false` | voir § 6 |
| `pve_cluster_nodes` | `["KOIOS", "KOIOS2"]` | **tous** les nœuds du cluster |

Ce fichier est ignoré par git (il décrit ton Proxmox).

### `.secrets/proxmox.env` (jamais commité)
```bash
mkdir -p -m 700 .secrets
cat > .secrets/proxmox.env <<'EOF'
PVE_USER=admin@pve
PVE_PASSWORD=ton-mot-de-passe
EOF
chmod 600 .secrets/proxmox.env
```

Les mots de passe des outils (GitLab, Semaphore...) sont générés automatiquement dans
`.secrets/proxmox.secrets.yml` au premier lancement.

## 5. Déployer : une seule commande

```bash
git switch proxmox
make lab-all PROVIDER=proxmox
```

![Les cinq étapes de make lab-all](images/proxmox/deploiement.svg)

Elle enchaîne :

| Étape | Cible | Ce qui se passe |
|---|---|---|
| 1 | `lab-up` | Terraform crée les VMs, le pare-feu et les inventaires, puis attend que les VMs répondent en SSH |
| 2 | `inventory-check` | Vérifie que l'inventaire du poste de pilotage est commité et poussé (voir ci-dessous) |
| 3 | `controller` | Prépare `vm-ansible` (Ansible, clés) et déclare sa clé de déploiement sur GitHub |
| 4 | `secrets` | Génère les secrets du lab s'ils manquent et les copie sur `vm-ansible` |
| 5 | `deploy-remote` | Sur `vm-ansible` : récupère la branche et lance `make deploy` (tout le lab) |

Compter **environ 22 minutes** de zéro (mesuré : 3 min de Terraform, 18 min 25 de déploiement Ansible ;
GitLab est le plus long). La commande se relance sans risque : ce qui existe déjà n'est pas recréé.

### Ce que l'on voit à chaque étape (sorties réelles)

**Étape 1, `lab-up`** : Terraform crée les 31 ressources et affiche les VMs avec leur IP.

![Étape 1 : Terraform](images/proxmox/01_terraform_apply.png)

Relancé ensuite, Terraform ne trouve rien à changer :

![Plan Terraform vide](images/proxmox/02_terraform_plan_vide.png)

**Étape 2, `inventory-check`** : au premier lancement, il s'arrête et donne la commande à lancer (voir plus bas).

![Étape 2 : inventory-check](images/proxmox/03_inventory_check.png)

**Étapes 3 et 4, `controller` et `secrets`** : le poste de pilotage est prêt, sa clé de déploiement est
renouvelée sur GitHub, et les secrets du lab sont générés (seuls leurs **noms** s'affichent, jamais leurs valeurs).

![Étapes 3 et 4](images/proxmox/04_controller_secrets.png)

**Étape 5, `deploy-remote`** : le déploiement Ansible complet se termine avec **`failed=0` sur les 6 VMs**.

![Étape 5 : déploiement](images/proxmox/05_deploy_recap.png)

Relancé une seconde fois, il ne change plus rien : **`changed=0` partout** (le déploiement est idempotent).

![Second passage : idempotence](images/proxmox/06_idempotence.png)

**Au premier lancement**, l'étape 2 s'arrête volontairement : Terraform vient de générer
`inventories/proxmox_lab/hosts.yml` avec **tes** IP, et `vm-ansible` le lit depuis GitHub. Commite-le :

```bash
git add inventories/proxmox_lab/hosts.yml && git commit -m "Inventaire du lab" && git push
make lab-all PROVIDER=proxmox
```

### Accéder aux interfaces
```bash
make tunnel-semaphore PROVIDER=proxmox   # puis http://localhost:3000  (admin)
make tunnel PROVIDER=proxmox             # puis https://localhost:8443 (GitLab, root)
make ssh PROVIDER=proxmox                # shell sur vm-ansible
```
Mots de passe : `.secrets/proxmox.secrets.yml`.

## 6. Le pare-feu du datacenter (à lire avant de l'activer)

Les règles des VMs ne s'appliquent que si le **pare-feu du datacenter** est actif. C'est un réglage
**global au cluster** : il est donc désactivé par défaut (`enable_datacenter_firewall = false`).
Les règles sont créées, mais n'ont pas d'effet.

Avec `enable_datacenter_firewall = true`, Terraform :
1. **désactive le pare-feu des nœuds** listés dans `pve_cluster_nodes` (l'interface 8006 et SSH des
   nœuds ne sont jamais filtrés) ;
2. puis active le datacenter avec des politiques **ACCEPT** : le reste du cluster n'est pas filtré.

Les autres VMs ne sont filtrées que si elles ont **elles-mêmes** un pare-feu activé (option de la VM).
Vérifie-le avant : *VM → Pare-feu → Options*.

> À n'activer qu'avec l'accord de l'administrateur du cluster, et de préférence avec un accès console
> (iDRAC, IPMI) au cas où.

## 7. Ce que l'on voit dans Proxmox

Captures prises sur le lab déployé (les autres VMs du cluster, le compte connecté et l'IPv6 publique sont masqués).

**Les 6 VMs du lab**, toutes avec le tag `devsecops-lab` : c'est ce tag qui limite l'action des scripts.

![Résumé d'une VM du lab](images/proxmox/pve_01_vm_resume.jpg)

**Matériel** : disque importé depuis l'image Debian 13, carte réseau avec MAC fixe et `firewall=1`, console série.

![Matériel de la VM](images/proxmox/pve_02_vm_materiel.jpg)

**Cloud-Init** : utilisateur `ansible-user`, **aucun mot de passe**, uniquement la clé SSH du lab, IP statique.

![Cloud-Init de la VM](images/proxmox/pve_03_vm_cloudinit.jpg)

**Pare-feu de la VM** (ici `vm-k3s-ci`, l'agent CI qui porte GitLab) : uniquement les flux prévus.

![Règles du pare-feu de vm-k3s-ci](images/proxmox/pve_04_vm_parefeu_regles.jpg)

**Options du pare-feu** : entrée refusée par défaut (`DROP`), filtres MAC et IP actifs.

![Options du pare-feu de la VM](images/proxmox/pve_05_vm_parefeu_options.jpg)

**Anti-usurpation** : l'ipset `ipfilter-net0` contient la seule IP que la VM a le droit d'utiliser.

![IPSet ipfilter-net0](images/proxmox/pve_06_vm_ipset.jpg)

**Serveur K3s prod** : son API (6443) n'accepte que `vm-ansible` et l'agent prod (`.85`), jamais le cluster CI.

![Pare-feu du serveur K3s prod](images/proxmox/pve_07_server_prod_parefeu.jpg)

**Datacenter** : pare-feu actif avec les trois politiques en `ACCEPT`, ce qui ne filtre rien d'autre que les VMs du lab (voir § 6).

![Options du pare-feu du datacenter](images/proxmox/pve_08_datacenter_parefeu.jpg)

## 8. Exploitation

![make lab-status](images/proxmox/07_lab_status.png)

| Commande | Effet |
|---|---|
| `make lab-status PROVIDER=proxmox` | État des VMs du lab |
| `make lab-stop PROVIDER=proxmox` / `lab-start` | Éteint / démarre les VMs du lab |
| `providers/proxmox/lab.sh plan` | Ce que Terraform changerait (ne fait rien) |
| `make deploy-remote PROVIDER=proxmox` | Redéploie la configuration Ansible |
| `make lab-down PROVIDER=proxmox` | Supprime le lab (demande `oui`) |

Les scripts n'agissent que sur les VMs portant le tag **`devsecops-lab`**.
`lab-down` remet d'abord le pare-feu du datacenter dans son état d'origine (désactivé), puis
supprime les VMs, leurs règles et le snippet. Il ne touche à rien d'autre.

## 9. Problèmes connus

| Symptôme | Cause | Solution |
|---|---|---|
| `make controller` : *Permission denied* ou délai SSH | `admin_sources` ne contient pas ton IP | Mettre l'IP sous laquelle les VMs te voient (`echo $SSH_CLIENT` sur une VM), puis `make lab-up` |
| Les VMs n'ont pas Internet | Pare-feu actif sans ipset d'anti-usurpation | Déjà géré par Terraform (`ipfilter-net0`) : ne pas le retirer |
| *REMOTE HOST IDENTIFICATION HAS CHANGED* | VMs recréées hors de `lab-down` | `ssh-keygen -R <ip>` pour chaque IP du lab |
| *unsupported locale setting* sur `vm-ansible` | Ton poste transmet sa langue par SSH | `deploy-remote` force `C.UTF-8` ; en SSH manuel : `export LC_ALL=C.UTF-8` |
| *volume ... snippets ... does not exist* | Contenu `snippets` non activé, ou mauvais `pve_node_ip` | Activer `snippets` sur `files_datastore` ; `pve_node_ip` = IP du nœud qui héberge les VMs |
| Ansible ne trouve aucun hôte sur `vm-ansible` | Inventaire du poste de pilotage absent de GitHub | `inventory-check` le signale : commiter et pousser `inventories/proxmox_lab/hosts.yml` |
