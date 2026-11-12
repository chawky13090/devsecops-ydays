# Environnement Azure : architecture, réseau, sécurité, coûts

Ce document décrit l'environnement de déploiement du projet, tel que montré sur le schéma
« Environnement de déploiement » (séance 2), et comment il est construit sur Azure.

## 1. Vue d'ensemble

```text
 Internet
    │  SSH 22, uniquement depuis TON IP publique
    ▼
┌─────────────┐  SSH 22 (clé)   ┌─────────────┐
│ vm-ansible  │────────────────►│ vm-molecule │  Podman rootless + Molecule
│ 10.104.1.10 │                 │ 10.104.1.20 │
│ Ansible     │  SSH 22 (clé)   ├─────────────┤
│ (rebond)    │────────────────►│ vm-k3s-ci   │  K3s : GitLab CE, Runner, OpenBao...
└─────────────┘                 │ 10.104.1.30 │
                                ├─────────────┤
                  API K3s 6443  │ vm-k3s-prod │  K3s : déploiement test/prod
                                │ 10.104.1.40 │
                                └─────────────┘
        Réseau privé Azure 10.104.0.0/16, sous-réseau 10.104.1.0/24
```

| VM | Rôle dans le projet | Taille Azure | vCPU / RAM |
|---|---|---|---|
| `vm-ansible` | **Poste de pilotage** : Ansible, Semaphore, point d'entrée SSH | `Standard_B2als_v2` | 2 / 4 Go |
| `vm-molecule` | Tests des rôles (Molecule + Podman rootless) | `Standard_B1ms` | 1 / 2 Go |
| `vm-k3s-ci` | K3s de la CI/CD (GitLab CE, Runner, OpenBao, DefectDojo) | `Standard_B2als_v2` | 2 / 4 Go |
| `vm-k3s-prod` | K3s de déploiement test/prod | `Standard_B1ms` | 1 / 2 Go |

Total : 6 vCPU, soit exactement le quota étudiant (aucune marge). Région : `denmarkeast`.

Pourquoi ces choix :

- **Région** : `swedencentral` était saturée (erreur `AllocationFailed`), `spaincentral` n'offre
  aucune petite VM à l'abonnement étudiant. Seules 5 régions sont autorisées par la politique Azure
  de l'abonnement (francecentral, swedencentral, denmarkeast, spaincentral, switzerlandnorth).
- **Tailles** : les plus petites qui tiennent la charge. Seule `vm-k3s-ci` a 4 Go, car GitLab CE
  ne démarre pas correctement en dessous.
- **Debian 13** : même système que sur le schéma du projet.

## 2. Sécurité du réseau

Tout est fermé par défaut. Un seul pare-feu (NSG `nsg-lab`) est attaché au sous-réseau.

| Priorité | Règle | Source → Destination | Port |
|---|---|---|---|
| 100 | SSH administrateur | **ton IP publique** → `vm-ansible` | 22 |
| 200 | SSH Ansible | `vm-ansible` → les 3 autres VMs | 22 |
| 210 | API Kubernetes | `vm-ansible`, `vm-k3s-ci` → les 2 K3s | 6443 |
| 220 | Web interne | `vm-ansible`, K3s → K3s | 80, 443 |
| 4000 | **Tout le reste interdit** | réseau → réseau | tous |

Ce qui protège l'environnement :

- **Une seule IP publique** (`vm-ansible`). Les 3 autres VMs sont joignables seulement par rebond SSH.
- **SSH par clé uniquement** : mots de passe désactivés, connexion root interdite
  (rôle `base_debian`, fichier `/etc/ssh/sshd_config.d/00-durci.conf`).
- **Le fichier SSH est validé avant d'être appliqué** (`sshd -t`) : une erreur ne coupe pas l'accès.
- **Mises à jour de sécurité automatiques** (`unattended-upgrades`).
- **Binaire K3s vérifié** par checksum SHA256 officiel (pas de `curl | sh`).
- **Secrets Kubernetes chiffrés** dans la base de K3s (`secrets-encryption`).
- **Podman rootless** : les conteneurs de test ne tournent jamais en root.
- **Aucun secret dans git** : `.gitignore` exclut `.secrets/` et l'inventaire généré (IP).

Limite connue : si ton IP publique change (box, autre réseau), SSH est refusé.
Relance `make lab-myip` pour autoriser la nouvelle.

## 3. Poste de pilotage

Tous les déploiements Ansible se lancent **depuis `vm-ansible`**, pas depuis ton poste.

- Ton poste ne sert qu'à créer/éteindre les VMs (`az`) et à te connecter en SSH.
- `make controller` (une seule fois) installe Ansible sur `vm-ansible`, y génère **deux clés
  SSH distinctes** dont les clés privées ne la quittent jamais : `id_github` (clé de déploiement
  GitHub en lecture seule) et `id_lab` (accès aux 3 autres VMs). Il clone ensuite le dépôt.
- Les clés d'hôte de GitHub viennent de `api.github.com/meta`, pas d'une première connexion.
- L'inventaire du poste de pilotage est `inventories/lab/hosts.yml` (IP privées, sans secret).

## 4. Organisation des rôles

Un rôle = un sujet. Un playbook = une machine ou un groupe de machines. Même méthode que le
rôle de Yohann (voir `README.md` à la racine).

| Rôle | S'applique à | Ce qu'il fait |
|---|---|---|
| `base_debian` | **toutes** les VMs | Paquets de base, SSH durci, mises à jour automatiques |
| `podman_molecule` | `vm-molecule` | Podman rootless, plages subuid/subgid, Molecule dans un venv |
| `k3s` | `vm-k3s-ci`, `vm-k3s-prod` | Binaire K3s vérifié, config, unité systemd, contrôle « nœud Ready » |
| `ansible_controller` | `vm-ansible` | Venv Ansible, clés SSH dédiées, clone du dépôt |
| `splunk_universalforwarder` | (exemple de Yohann) | Installe le Splunk UF sur Debian/Ubuntu/Windows. Testé par Molecule |

| Playbook | Hôtes | Rôle appelé |
|---|---|---|
| `base_debian_deploy_playbook.yml` | `all` | `base_debian` |
| `podman_molecule_deploy_playbook.yml` | `molecule` | `podman_molecule` |
| `k3s_deploy_playbook.yml` | `k3s` | `k3s` |
| `site_playbook.yml` | tout | enchaîne les 3 ci-dessus, dans l'ordre |
| `splunk_universalforwarder_deploy_playbook.yml` | `all` | `splunk_universalforwarder` |

Chaque rôle suit les conventions du projet : contrôle des variables, contrôle de l'OS, un bloc par
étape (install / config / start), contrôle final qui interroge l'outil lui-même, tags à deux
niveaux, aucune valeur par défaut pour un choix de fonctionnement (ex. `k3s_secrets_encryption`).

## 5. Utilisation

Prérequis : `az login` fait, `gh` connecté, Python 3.

```bash
make venv          # (ton poste, une fois) installe Ansible dans .venv
make lab-up        # crée le réseau, le pare-feu et les 4 VMs + l'inventaire
make controller    # (une fois) prépare vm-ansible : clés, Ansible, clone du dépôt
make ssh           # te connecte à vm-ansible : le poste de pilotage
make deploy        # SUR vm-ansible : socle, Podman/Molecule, K3s (idempotent)
make lint          # yamllint + ansible-lint
make lab-status    # état des VMs
make lab-stop      # désalloue les VMs en fin de séance (stoppe le calcul)
make lab-start     # les redémarre
make lab-down      # supprime tout
```

Vérifier K3s à la main :

```bash
.venv/bin/ansible k3s -b -m command -a "/usr/local/bin/k3s kubectl get nodes"
```

## 6. Coûts

Tarif indicatif d'une VM allumée (pay-as-you-go, ordre de grandeur) : B1ms ≈ 0,02 $/h,
B2als_v2 ≈ 0,08 $/h. L'ensemble allumé coûte environ **0,20 $/h** (≈ 5 $ pour 24 h). Éteinte (`make lab-stop`), il ne reste que les 4 disques et l'IP publique.

**Bonne pratique : `make lab-stop` à chaque fin de séance.** L'extinction automatique d'Azure
n'existe pas en `denmarkeast`.

## 7. Test du rôle de Yohann (Molecule + Podman rootless)

Scénario `molecule/podman` (en plus de `default`, qui utilise Docker). Résultat sur `vm-molecule`,
Debian 13 : création, application du rôle, **idempotence**, vérification : tout passe.
Particularité : Podman retire par défaut `CAP_DAC_READ_SEARCH` aux conteneurs ; le scénario la
redonne explicitement (`capabilities`), car le rôle en a besoin pour lire des logs `root:adm 0640`.
Seul Debian 13 est testé en Podman ; Debian 12 et Ubuntu restent couverts par `default` (Docker).

## 8. Ce qui reste à faire (hors périmètre de cette étape)

Le schéma du projet prévoit aussi ces outils, pas encore déployés :

1. GitLab CE + Runner, OpenBao, DefectDojo, Renovate sur `vm-k3s-ci`.
2. Semaphore sur `vm-ansible`.
3. Pipeline GitLab CI : yamllint/ansible-lint, Gitleaks, Opengrep, Checkov, Molecule, Grype/Syft, ZAP.
4. La partie Windows du rôle de Yohann n'est testée par aucun test automatique.

## 9. Problèmes rencontrés

| Symptôme | Cause | Solution |
|---|---|---|
| `AllocationFailed` en swedencentral | Région sans capacité | Changer de région (`LAB_LOCATION=...`) |
| Séries B bloquées en spaincentral | Restriction de l'abonnement étudiant | Idem |
| `auto-shutdown` refusé en denmarkeast | Service indisponible dans la région | `make lab-stop` à la main |
| SSH refusé après un changement de réseau | IP publique changée | `make lab-myip` |
