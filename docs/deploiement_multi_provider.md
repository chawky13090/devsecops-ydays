# Déployer le projet chez n'importe quel provider

Le projet est séparé en deux couches. Seule la première dépend du provider.

```text
 Couche 1 : INFRASTRUCTURE (propre au provider)       Couche 2 : CONFIGURATION (identique partout)
 providers/<provider>/lab.sh                           playbooks/ + ansible/roles/ + inventories/lab/
 crée 4 VMs, un réseau privé, un pare-feu     ───►     Ansible, depuis vm-ansible, en SSH
 Azure · Proxmox · ESXi · AWS · autre                  base_debian · podman_molecule · k3s ...
```

Les rôles Ansible ne contiennent **rien** de spécifique à un provider : ils ne connaissent que
des hôtes Debian 13 joignables en SSH. Changer de provider, c'est donc changer la couche 1 seulement.

## 1. Le contrat : ce que tout provider doit fournir

| Exigence | Détail |
|---|---|
| 4 VMs **Debian 13** x86_64 | `vm-ansible`, `vm-molecule`, `vm-k3s-ci`, `vm-k3s-prod` |
| Ressources minimales | `vm-ansible` 2 vCPU / 4 Go · `vm-molecule` 1 / 2 · `vm-k3s-ci` 2 / 4 · `vm-k3s-prod` 1 / 2 · disque 30 Go |
| Réseau privé commun | Par défaut `10.104.1.0/24`, IP fixes `.10 .20 .30 .40` |
| Accès depuis l'extérieur | **Seulement** SSH (22) vers `vm-ansible`, depuis les IP de l'équipe |
| Utilisateur | `ansible-user`, clé SSH publique installée, `sudo` sans mot de passe |
| Logiciel | `python3` installé (présent sur les images cloud Debian) |
| Sortie internet | Pour télécharger paquets, K3s, images de conteneurs |

### Matrice des flux (à reproduire dans le pare-feu du provider)

| Source | Destination | Port | Usage |
|---|---|---|---|
| IP de l'équipe | `vm-ansible` | 22 | Administration |
| `vm-ansible` | 3 autres VMs | 22 | Déploiement Ansible |
| `vm-ansible`, `vm-k3s-ci` | les 2 K3s | 6443 | API Kubernetes |
| `vm-ansible`, K3s | K3s | 80, 443 | Web interne |
| tout le reste entre VMs | | | **Interdit** |

Si ton réseau n'est pas en `10.104.1.0/24`, change les IP dans `inventories/lab/hosts.yml`
(et dans `providers/<provider>/lab.sh`). Aucun autre fichier n'est à modifier.

## 2. Interface d'un provider

Chaque dossier `providers/<provider>/` fournit `lab.sh` avec les mêmes commandes :
`up`, `inventory`, `stop`, `start`, `status`, `down`, `myip`. Le `Makefile` choisit le provider
avec la variable `PROVIDER` :

```bash
make lab-up                    # Azure (par défaut)
make lab-up PROVIDER=proxmox   # Proxmox
```

`inventory` doit écrire `inventories/<provider>/hosts.yml` : l'inventaire utilisé **depuis ton
poste** pour préparer `vm-ansible` (IP publique d'entrée + rebond SSH pour les autres VMs).
Le modèle est `inventories/azure/hosts.yml` généré par `providers/azure/lab.sh`.

## 3. État par provider

| Provider | État | Comment créer les 4 VMs |
|---|---|---|
| **Azure** | Implémenté et testé | `providers/azure/lab.sh up` (Azure CLI) |
| **Proxmox** | Implémenté et testé, branche `proxmox` ([guide](deploiement_proxmox.md)) | Terraform (`bpg/proxmox`) : 6 VMs, deux clusters K3s, pare-feu ; `make lab-all PROVIDER=proxmox` |
| **ESXi / vSphere** | À écrire (`providers/esxi/README.md`) | Image OVA Debian cloud + `govc` |
| **AWS** | À écrire (`providers/aws/README.md`) | `aws ec2 run-instances`, VPC, groupes de sécurité |
| **Autre / à la main** | Possible | Créer les VMs selon le contrat, puis copier `inventories/lab/hosts.yml` |

Azure et Proxmox sont testés : les autres sont décrits, pas vérifiés. Chaque README de provider
liste les commandes prévues et ce qu'il faut valider avant de s'y fier.

## 4. Sécurité qui ne dépend pas du provider

- **SSH par clé uniquement**, root interdit, mises à jour automatiques : rôle `base_debian`.
- **Clés privées jamais copiées** : elles restent sur `vm-ansible` (rôle `ansible_controller`).
- **Binaires vérifiés par checksum** (K3s, paquets Splunk) et secrets Kubernetes chiffrés.
- **Aucun secret dans git** : `.gitignore` exclut `.secrets/` et les inventaires générés.

Point à améliorer : le filtrage réseau repose aujourd'hui sur le pare-feu du provider (NSG sur
Azure). Pour ne pas en dépendre, une prochaine étape consiste à ajouter un pare-feu `nftables`
sur chaque VM (rôle dédié), appliquant la même matrice de flux.
