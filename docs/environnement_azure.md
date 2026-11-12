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
| `vm-ansible` | **Poste de pilotage** : Ansible, **Semaphore**, point d'entrée SSH (rebond) | `Standard_B1ms` | 1 / 2 Go |
| `vm-molecule` | Tests des rôles (Molecule + Podman rootless) et **GitLab Runner** | `Standard_B1ms` | 1 / 2 Go |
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
| 230 | Runner → GitLab | `vm-molecule` → `vm-k3s-ci` | 443 |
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
| `gitlab_ce` | `vm-k3s-ci` (groupe `gitlab`) | GitLab CE (paquet Omnibus), swap 4 Go, HTTPS avec certificat auto-signé |
| `gitlab_runner` | `vm-molecule` (groupe `runner`) | GitLab Runner (shell executor), confiance au certificat de GitLab, Podman rootless, swap de 2 Go |
| `semaphore` | `vm-ansible` (groupe `controleur`) | Semaphore (édition communautaire, paquet vérifié par checksum), service systemd sur `127.0.0.1:3000`, compte admin |
| `semaphore_config` | `vm-ansible` (groupe `controleur`) | Configure Semaphore par son API : projet, clés SSH, dépôt, inventaire, secrets, un modèle de tâche par playbook avec son survey |
| `gitlab_project` | `vm-k3s-ci` (groupe `gitlab`) | Projet GitLab `root/devsecops` et clés SSH publiques autorisées à pousser |
| `gitlab_renovate` | `vm-k3s-ci` (groupe `gitlab`) | Jeton de Renovate (variable CI masquée, renouvelé avant expiration) et planification hebdomadaire |
| `splunk_universalforwarder` | (exemple de Yohann) | Installe le Splunk UF sur Debian/Ubuntu/Windows. Testé par Molecule |

| Playbook | Hôtes | Rôle appelé |
|---|---|---|
| `base_debian_deploy_playbook.yml` | `all` | `base_debian` |
| `podman_molecule_deploy_playbook.yml` | `molecule` | `podman_molecule` |
| `k3s_deploy_playbook.yml` | `k3s` | `k3s` |
| `site_playbook.yml` | tout | enchaîne tout dans l'ordre : socle, Molecule, K3s, Semaphore et sa configuration, GitLab, projet, Runner, Renovate |
| `semaphore_deploy_playbook.yml` | `controleur` | `semaphore` |
| `semaphore_config_deploy_playbook.yml` | `controleur` | `semaphore_config` |
| `gitlab_ce_deploy_playbook.yml` | `gitlab` | `gitlab_ce` |
| `gitlab_project_deploy_playbook.yml` | `gitlab` | `gitlab_project` |
| `gitlab_runner_deploy_playbook.yml` | `gitlab`, puis `runner` | crée le Runner dans GitLab, puis `gitlab_runner` |
| `gitlab_renovate_deploy_playbook.yml` | `gitlab` | `gitlab_renovate` |
| `splunk_universalforwarder_deploy_playbook.yml` | `all` | `splunk_universalforwarder` |

Chaque rôle suit les conventions du projet : contrôle des variables, contrôle de l'OS, un bloc par
étape (install / config / start), contrôle final qui interroge l'outil lui-même, tags à deux
niveaux, aucune valeur par défaut pour un choix de fonctionnement (ex. `k3s_secrets_encryption`).

## 5. Utilisation

Prérequis : `az login` fait, `gh` connecté, Python 3.

```bash
make venv          # (ton poste, une fois) installe Ansible dans .venv
make lab-plan      # profil de tailles (LAB_PROFILE=etudiant|complet) comparé au quota, sans rien créer
make lab-up        # crée le réseau, le pare-feu et les 4 VMs + l'inventaire (refuse si le quota est insuffisant)
make controller    # (une fois) prépare vm-ansible : clés, Ansible, clone du dépôt
make secrets       # (ton poste) génère .secrets/lab.secrets.yml s'il manque, le copie sur vm-ansible
make gitlab-remote # (ton poste) clé SSH + remote "gitlab" (puis commit de la clé publique)
make ssh           # te connecte à vm-ansible : le poste de pilotage
make tunnel-semaphore  # tunnel SSH, puis http://localhost:3000 (compte admin, mot de passe dans .secrets/)
make deploy        # SUR vm-ansible : tout (socle, Molecule, K3s, GitLab, projet, Runner, Renovate), idempotent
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

**Essai réel depuis Semaphore.** Le modèle « Splunk Universal Forwarder (test sur vm-molecule) » a été lancé
avec des valeurs de test (admin `uf_admin`, mot de passe généré `splunk_uf_test_admin_pass` dans `.secrets/`,
Heavy Forwarder fictif `10.104.1.250:9997` soit les octets `1` et `250`, index `lab_test`). Résultat : succès
(`ok=16 changed=10 failed=0`), **uniquement sur `vm-molecule`** (vérifié : `vm-k3s-ci` et `vm-k3s-prod` sans
Splunk), service actif, `outputs.conf` et `inputs.conf` conformes aux valeurs saisies, `splunkd` ≈ 166 Mo. Un
second lancement donne `changed=0` (idempotent). Le HF étant fictif, rien n'est réellement envoyé.

**État actuel : le Splunk UF est installé sur `vm-molecule`** (réinstallé par le même modèle, même résultat
`ok=16 changed=10`), avec le HF fictif ; il redirige donc vers une adresse qui ne répond pas. Il occupe ≈ 166 Mo
de RAM sur une VM de 2 Go (avec swap) : à surveiller si les jobs du Runner (Renovate, scanners) manquent de mémoire.

Pour **désinstaller** (le rôle n'a pas de retrait ; la procédure a été jouée et vérifiée une fois), sur la VM :
`systemctl disable --now SplunkForwarder`, supprimer `/etc/systemd/system/SplunkForwarder.service`
(`daemon-reload`), `apt-get purge splunkforwarder`, `rm -rf /opt/splunkforwarder`, supprimer le `.deb` de
`/var/tmp`, puis `userdel splunkfwd` et `groupdel splunkfwd`. Après ce retrait, `vm-molecule` était revenue à son
état initial (Runner GitLab actif, mémoire et disque identiques).

## 8. GitLab, Runner et pipeline

**Principe : tout s'installe par du code (IaC).** Repartir de zéro = `make lab-up`, `make controller`,
`make secrets`, puis `make deploy` sur `vm-ansible` : rien ne se fait à la main dans GitLab. Chaque étape est
idempotente (la relancer ne change rien si tout est déjà en place).

| Ce qui est configuré | Où c'est versionné |
|---|---|
| VMs, réseau, règles NSG | `providers/azure/lab.sh` |
| GitLab CE, certificat, swap | rôle `gitlab_ce` |
| Projet GitLab, clés SSH publiques autorisées | rôle `gitlab_project` + `inventories/lab/ssh_keys/*.pub` |
| Runner (création dans GitLab, installation, swap) | playbook et rôle `gitlab_runner` |
| Jeton, variable CI et planification de Renovate | rôle `gitlab_renovate` |
| Semaphore (paquet, service, compte admin) | rôle `semaphore` |
| Semaphore (projet, clés, dépôt, inventaire, secrets, modèles de tâches) | rôle `semaphore_config` |
| Tailles des VMs et contrôle du quota | `providers/azure/lab.sh` (`LAB_PROFILE`) |
| Mots de passe (root GitLab, admin Semaphore, essais Splunk) | `scripts/generate_secrets.sh` (jamais commité) |
| Clé SSH et remote de ton poste | `scripts/setup_gitlab_remote.sh` |
| Pipeline, scanners, Renovate | `.gitlab-ci.yml`, `scripts/ci_*.sh`, `.checkov.yaml`, `renovate.json5` |

Seule exception, volontaire : le **contenu** du dépôt (`git push gitlab main`) et les secrets eux-mêmes
(générés, jamais commités).

**Déploiement** (depuis `vm-ansible`, `LC_ALL` n'est plus nécessaire) :

```bash
make deploy       # tout, dans l'ordre (playbooks/site_playbook.yml)
# ou une étape :
ansible-playbook -i inventories/lab/hosts.yml playbooks/gitlab_ce_deploy_playbook.yml -e @.secrets/lab.secrets.yml
```

Le mot de passe `root` de GitLab (`gitlab_root_pass`) est dans `.secrets/lab.secrets.yml` (ignoré par git),
créé par `make secrets` qui le copie aussi sur `vm-ansible`. Le playbook du Runner crée d'abord le Runner
d'instance dans GitLab (`gitlab-rails runner`, sans recréer un Runner de même nom), puis l'installe et
l'enregistre sur `vm-molecule`. GitLab n'a pas d'IP publique : pour l'interface web, `make tunnel` puis
`https://localhost:8443`.

**Deux dépôts** : GitHub (`origin`) et GitLab (`gitlab`, projet `root/devsecops`).

```bash
git push origin main     # GitHub
git push gitlab main     # GitLab : lance le pipeline
```

Le remote `gitlab` passe en SSH par `vm-ansible` (`scripts/gitlab_ssh.sh`, branché par `core.sshCommand`
dans la config locale du dépôt). `make gitlab-remote` crée la clé dédiée `~/.ssh/id_gitlab_lab`, dépose sa
partie publique dans `inventories/lab/ssh_keys/` (à commiter) et règle le remote ; le rôle `gitlab_project`
la déclare ensuite sur le compte GitLab. `main` est protégée : pas de force-push.

**Pipeline** (`.gitlab-ci.yml`, exécuté par le Runner de `vm-molecule`) :

| Étape | Job | Rôle |
|---|---|---|
| `lint` | `lint` | yamllint + ansible-lint |
| `security` | `gitleaks` | secrets dans tout l'historique git |
| `security` | `opengrep` | analyse statique (règles communautaires) |
| `security` | `checkov` | conformité Ansible / GitLab CI (`.checkov.yaml`) |
| `security` | `sbom_vulnerabilities` | SBOM (Syft) puis vulnérabilités (Grype, bloque dès `high`) |
| `test` | `molecule_uf` | test Molecule Podman du rôle Splunk UF |

Les scanners sont installés dans `$HOME/ci-tools` du Runner (versions épinglées, SHA-256 vérifié, voir
`scripts/ci_install_scanners.sh`). Règle Checkov ignorée : `CKV2_ANSIBLE_3` (« rescue obligatoire »), règle de
style sans intérêt ici ; la raison est écrite dans `.checkov.yaml`.

**Semaphore** (interface web pour lancer les playbooks). `make tunnel-semaphore` puis `http://localhost:3000`,
compte `admin` (mot de passe `semaphore_admin_pass` dans `.secrets/lab.secrets.yml`). Le rôle `semaphore_config`
y crée, par l'API : le projet `devsecops`, deux clés SSH (`lab-ssh` pour joindre les VMs, `github-deploy`, clé de
déploiement GitHub en lecture seule), le dépôt, l'inventaire `inventories/lab/hosts.yml`, un environnement
`lab-secrets` et **un modèle de tâche par playbook** (« Tout le lab », « GitLab CE », « Renovate »...). Les
clés privées sont lues sur `vm-ansible` et chiffrées par Semaphore : elles ne sont jamais relues, donc créées une
seule fois. Les secrets du fichier de secrets (`gitlab_root_pass`, `semaphore_admin_pass`) sont passés aux
playbooks comme variables chiffrées. Vérifié en lançant un modèle depuis Semaphore (succès, secrets transmis).
Pour **changer un secret** : supprimer l'environnement `lab-secrets` dans Semaphore puis relancer
`semaphore_config_deploy_playbook.yml` ; il est recréé et les modèles sont repointés (testé).

**Survey** (formulaire demandé au lancement d'un modèle). Il se déclare dans `semaphore_config_templates`
(`survey_vars` : `name`, `title`, `description`, `type` = `string`, `int`, `secret` ou `enum`, `required: true`,
`values` pour une liste) ; les valeurs arrivent au playbook comme variables. Trois modèles en ont un :
- « Splunk Universal Forwarder » : les 5 variables listées dans l'en-tête de son playbook
  (`splunk_uf_admin_user`, `splunk_uf_admin_pass`, `octet3_hf`, `octet4_hf`, `index`). **Il s'applique à tout
  l'inventaire** (`hosts: all`), y compris les hôtes Windows s'il y en a ;
- « Splunk Universal Forwarder (test sur vm-molecule) » : même playbook et même formulaire, mais avec
  `arguments: ["--limit", "vm-molecule"]` : il ne touche que `vm-molecule`. C'est le modèle à utiliser pour
  essayer le rôle avant de lancer le modèle complet ;
- « Test du survey (sans effet) » : un champ de chaque type, joue `semaphore_survey_check_playbook.yml` qui
  vérifie la réception sans modifier aucune machine. Testé : valeurs valides acceptées et reçues avec le bon
  type (le secret n'est jamais affiché) ; un choix hors liste est refusé par Semaphore avant tout lancement.
Particularités de l'API : les champs `secret` se passent dans le champ `secret` de la tâche, pas dans
`environment` ; l'API omet `required` quand il vaut `false` (n'écrire que `required: true`) ; les `arguments`
d'un modèle (options d'`ansible-playbook`) se déclarent en liste dans le code mais l'API les stocke comme une
**chaîne JSON**, et refuse une chaîne vide (le rôle envoie `null` quand il n'y en a pas). La limite a été
vérifiée sur un modèle temporaire : avec `--limit vm-molecule` sur un playbook qui cible `vm-ansible`, Semaphore
répond `skipping: no hosts matched`.

**Renovate** (mises à jour des versions épinglées). Chaque lundi à 04:00 UTC, une planification GitLab lance
un pipeline qui ne contient que le job `renovate` : un conteneur Podman exécute Renovate, qui ouvre une Merge
Request par dépendance dépassée. Cette Merge Request déclenche le pipeline complet (lint, scanners, Molecule),
et rien n'est fusionné automatiquement. Il suit : les `requirements*.txt`, `requirements.yml`, les versions
annotées `# renovate:` (Gitleaks, Grype, Syft, GitLab CE), Checkov et sa propre image (`renovate.json5`).
Opengrep est volontairement exclu : son empreinte SHA-256 est épinglée à la main.
Le jeton (utilisateur robot limité au projet, valable 1 an) est renouvelé en relançant le rôle `gitlab_renovate`
quand il expire dans moins de 30 jours. Pour un passage immédiat : *Build → Pipeline schedules → Run* dans GitLab.

## 9. Ce qui reste à faire

Tout ce qui est prévu au schéma du projet **reste au programme**. Ce qui n'est pas encore déployé est
limité par les ressources de l'abonnement étudiant (6 vCPU), pas abandonné : il suffira de changer
d'abonnement puis de profil de tailles (voir ci-dessous), tout est écrit pour s'installer par du code.

**Quota et profils de tailles.** Mesure faite sur les 63 régions : l'abonnement Azure for Students plafonne
**toutes** les régions à 6 vCPU, et une politique n'autorise que 5 régions (`denmarkeast`, `francecentral`,
`swedencentral`, `spaincentral`, `switzerlandnorth`). Dans `francecentral` et `switzerlandnorth`, toutes les
tailles testées (B, D, A, E, F) sont `NotAvailableForSubscription` ; `swedencentral` est saturée et
`spaincentral` n'a pas de petites VMs. Seule `denmarkeast` est utilisable : répartir les VMs sur plusieurs
régions ne donne donc pas plus de vCPU. Pour 16 à 20 vCPU il faut un autre abonnement (Pay-As-You-Go) puis
une demande de quota (portail Azure : *Quotas → Compute*), y compris pour la famille de VM (`BS`, limitée à 4).
Ensuite : `LAB_PROFILE=complet make lab-plan` compare le profil (14 vCPU) au quota sans rien créer, et
`make lab-up` refuse de démarrer si le quota est insuffisant. Les VMs existantes ne sont **pas** redimensionnées
par `lab-up` : il faut les redimensionner (ou recréer le lab) pour passer au profil `complet`.

1. **DefectDojo** et **OpenBao** sur `vm-k3s-ci` : GitLab occupe déjà l'essentiel des 4 Go de cette VM. À
   déployer avec le profil `complet` (16 Go).
2. **ZAP** (test dynamique) : il faut d'abord une application web à scanner (prévue sur `vm-k3s-prod`).
3. Tests Molecule pour `gitlab_ce`, `gitlab_runner`, `gitlab_project`, `gitlab_renovate`, `semaphore` et
   `semaphore_config` : ils exigent un vrai GitLab, systemd complet ou un Semaphore en marche, un conteneur de
   test simple ne suffit pas.
4. Modèle Splunk **complet** (tout l'inventaire, y compris Windows) : jamais lancé. Seul le modèle limité à
   `vm-molecule` a été exécuté (voir §7), sur Debian ; la partie Windows reste non testée.
5. **Splunk : adresse du vrai Heavy Forwarder (HF).** Recherche faite : elle n'est écrite nulle part dans le
   projet (le playbook la construit à partir de deux variables saisies, `10.104.<octet3_hf>.<octet4_hf>:9997`,
   et les seules valeurs présentes sont fictives, ex. `hf.molecule.test`), et Azure ne contient que les 4 VMs du
   lab, dont aucune n'est un HF. Le HF utilisé à l'essai (`10.104.1.250`) est donc **fictif** : le UF installé sur
   `vm-molecule` envoie vers une adresse qui ne répond pas. Pistes : (1) demander l'adresse à l'auteur du rôle ou
   à l'administrateur Splunk, puis relancer le modèle « Splunk Universal Forwarder (test sur vm-molecule) » avec
   les deux octets ; (2) déployer un HF dans le lab (VM de 4 Go ou plus, donc après le changement
   d'abonnement) ; (3) un simple récepteur TCP sur le port 9997 pour tester le réseau seulement (nécessite une
   règle de pare-feu, n'indexe rien).
6. La partie Windows du rôle de Yohann n'est testée par aucun test automatique.
7. Pistes secondaires : un cache des collections Ansible n'est pas utile (déjà persistées, `lint` ≈ 23 s) ;
   `grype` met ≈ 115 s à chaque pipeline (mise à jour de sa base) ; un jeton GitHub pour Renovate supprimerait
   l'avertissement « GitHub token is required » (sans effet pour l'instant).

## 9 bis. État de l'environnement (12/11/2026, fin de séance)

| Élément | Où | Accès | État |
|---|---|---|---|
| 4 VMs Debian 13 (profil `etudiant`, 5 vCPU sur 6) | Azure `denmarkeast` | `make ssh` (IP publique de `vm-ansible` dans `inventories/azure/hosts.yml`) | **désallouées** en fin de séance (`make lab-stop`) : `make lab-start` pour reprendre |
| Les lignes ci-dessous | | | état à la dernière extinction ; les services redémarrent avec les VMs |
| Semaphore (projet `devsecops`, 12 modèles de tâches) | `vm-ansible` | `make tunnel-semaphore` puis `http://localhost:3000`, compte `admin` | en marche |
| GitLab CE (projet `root/devsecops`) | `vm-k3s-ci` | `make tunnel` puis `https://localhost:8443`, compte `root` | en marche |
| GitLab Runner + swap 2 Go | `vm-molecule` | (aucun) | en ligne |
| Splunk UF 10.6.0.5 (HF fictif) | `vm-molecule` | (aucun) | installé, actif |
| Renovate (planifié lundi 04:00 UTC) | pipeline GitLab | Merge Request !1 (`ansible-core` 2.22) ouverte, pipeline vert | à fusionner ou fermer |

Dépôts : GitHub `origin` et GitLab `gitlab` sont synchronisés sur la même révision ; l'historique ne contient
aucune mention d'outil d'assistance. Secrets : `.secrets/lab.secrets.yml` (ignoré par git, généré par
`scripts/generate_secrets.sh`, copié sur `vm-ansible` par `make secrets`). Reprise de séance : `make lab-start`
si les VMs ont été éteintes, puis `make lab-myip` si ton IP publique a changé. **Attention** : le pipeline
planifié de Renovate (lundi 04:00 UTC) échoue si les VMs sont éteintes à ce moment.

## 10. Problèmes rencontrés

| Symptôme | Cause | Solution |
|---|---|---|
| `AllocationFailed` en swedencentral | Région sans capacité | Changer de région (`LAB_LOCATION=...`) |
| Séries B bloquées en spaincentral | Restriction de l'abonnement étudiant | Idem |
| `auto-shutdown` refusé en denmarkeast | Service indisponible dans la région | `make lab-stop` à la main |
| SSH refusé après un changement de réseau | IP publique changée | `make lab-myip` |
| Ansible : `unsupported locale setting` | Le client SSH envoie `LC_*=fr_FR.UTF-8`, absente de la VM | `base_debian` retire `AcceptEnv LC_*` de sshd |
| Runner : enregistrement ignoré sans erreur | Le paquet crée un `config.toml` vide | Test sur la section `[[runners]]`, pas sur le fichier |
| `generate_secrets.sh` s'arrêtait sans créer le fichier | `tr \| head` sous `pipefail` : SIGPIPE | Génération par `openssl rand \| tr \| cut` |
| Pipeline rouge : `checkov` échoue (`CKV2_ANSIBLE_1`, 4 fois) depuis l'ajout de `semaphore_config` | L'API de Semaphore est appelée en HTTP sur `127.0.0.1` | Règle justifiée par un commentaire `# checkov:skip=` sur les 4 tâches (service limité à localhost, accès par tunnel SSH). **À retenir : relancer Checkov en local après chaque nouveau rôle** |
| API Semaphore : `400` en créant un modèle avec `arguments: ""` | L'API refuse une chaîne vide | Envoyer `null` (ou omettre le champ) |
| Lancement d'une tâche : « survey variable ... is a secret and must be passed in the secret field » | Un champ `secret` ne passe pas par `environment` | Le passer dans le champ `secret` de la tâche |
| Survey : mise à jour à chaque passage du rôle | L'API omet `required` quand il vaut `false` | N'écrire que `required: true` ; comparaison tolérante aux valeurs vides |
| API Semaphore : `400 Bad Request` à la création du dépôt | Un identifiant passe en chaîne (`"7"`) dans un dictionnaire de `vars` | Corps retypé une fois (`*_id` en entier) dans `ensure.yml` |
| Rôle Semaphore : option `force` sans effet | Elle ne comparait que le nom, jamais modifié | Supprimée ; rotation par suppression de l'environnement |
| Semaphore : 2e passage en échec sur le compte admin | `user add` panique (`UNIQUE constraint failed`), sans le mot « exist » | Test de connexion avant de créer le compte |
| `lab.sh plan` s'arrêtait sans message | `read` renvoie 1 sans retour à la ligne final, `set -e` coupe le script | Une lecture par ligne |
| Mot de passe ajouté mais fichier en `664` | `umask` ne vaut qu'à la création | `chmod 600` imposé à chaque passage |
| Renovate : `uninitialized constant ProjectAccessTokens` | Mauvais nom de classe GitLab | `ResourceAccessTokens::CreateService` |
| Renovate local : « No renovate config file found » | Le mode local ne lit que les fichiers suivis par git | `git add` du fichier avant le test |
| Renovate peut manquer de mémoire | `vm-molecule` : 2 Go, sans swap | Swap de 2 Go (rôle `gitlab_runner`), Node limité à 768 Mo |
| Pipeline : `/ci-venv` introuvable | `$HOME` dans `variables:` est résolu à vide par GitLab | Défini dans le script (`scripts/ci_env.sh`) |
| Push GitLab : « not allowed to force push » | `main` est protégée | Autoriser temporairement le force-push, puis rétablir |
