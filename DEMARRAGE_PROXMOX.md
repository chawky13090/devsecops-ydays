# Démarrage rapide : le lab DevSecOps sur ton Proxmox

**Auteur : Chaouki Boussayri**

Toutes les commandes, dans l'ordre.

> **À lire d'abord : [docs/deploiement_proxmox.pdf](docs/deploiement_proxmox.pdf)** (ou la version
> [HTML](docs/deploiement_proxmox.html)) : le guide complet avec les schémas et toutes les captures,
> lisible d'un double-clic. Les fichiers `.md` sont la source texte (affichée avec les images sur GitHub).

**Résultat :** 6 VMs Debian 13 (poste de pilotage Ansible + Semaphore, Molecule + GitLab Runner,
deux clusters K3s séparés « ci » et « prod » avec GitLab CE), pare-feu Proxmox, tout déployé en une commande
(≈ 22 min).

## 0. Ce qu'il te faut

| Où | Quoi |
|---|---|
| Proxmox VE ≥ 8.4 | un compte API, **SSH root** vers le nœud hôte, contenus `import` + `snippets` sur `local`, **6 VMID et 6 IP libres**, 14 vCPU / 17 Go RAM / 150 Go disque |
| Ton poste Linux | `terraform` ou `tofu` (≥ 1.6), `make`, `jq`, `curl`, `git`, `python3`, `gh` (GitHub CLI) |
| GitHub | **ton propre dépôt** contenant ce projet (le poste de pilotage le clone) |

## 1. Mettre le projet dans ton dépôt GitHub (une fois)

```bash
unzip devsecops-proxmox.zip && cd devsecops-proxmox
git init -b proxmox && git add -A && git commit -m "Lab DevSecOps Proxmox"
gh auth login                                        # compte avec accès admin au dépôt
gh repo create <compte>/<depot> --private --source . --push
```

Puis remplace l'URL du dépôt d'origine par la tienne (Makefile, poste de pilotage, Semaphore) :

```bash
grep -rl "chawky13090/devsecops-ydays" playbooks ansible scripts Makefile \
  | xargs sed -i "s#chawky13090/devsecops-ydays#<compte>/<depot>#g"
git commit -am "Mon dépôt" && git push
```

## 2. Préparer ton poste (une fois)

```bash
make venv                                                       # Ansible et linters dans .venv
ssh-keygen -t ed25519 -f ~/.ssh/devsecops_lab -C devsecops-lab  # clé SSH du lab (sans phrase de passe)
```

Sur le **nœud Proxmox hôte** (Shell de l'interface web), autorise cette clé pour root :

```bash
echo '<contenu de ~/.ssh/devsecops_lab.pub>' >> /root/.ssh/authorized_keys
```

Et active les contenus `import` + `snippets` sur le stockage `local` :
*Datacenter → Stockage → local → Modifier → Contenu* (garde ceux déjà cochés).

## 3. Paramètres (une fois)

```bash
cp providers/proxmox/terraform/terraform.tfvars.example providers/proxmox/terraform/terraform.tfvars
nano providers/proxmox/terraform/terraform.tfvars
```

À adapter **obligatoirement** : `pve_endpoint`, `pve_username`, `pve_node`, `pve_node_ip`, `gateway`,
les **VMID et IP** du bloc `vms`, `admin_sources` (**ton IP** vue par les VMs), `pve_cluster_nodes`.
Laisse `enable_datacenter_firewall = false` tant que l'administrateur du cluster n'a pas donné son accord (§ 6 du guide).

Identifiants Proxmox (jamais commités) :

```bash
mkdir -p -m 700 .secrets
printf 'PVE_USER=%s\nPVE_PASSWORD=%s\n' 'admin@pve' 'ton-mot-de-passe' > .secrets/proxmox.env
chmod 600 .secrets/proxmox.env
```

## 4. Installer : un clic

```bash
make lab-all PROVIDER=proxmox
```

Au **premier** lancement, il s'arrête après la création des VMs pour te demander de publier l'inventaire
généré avec tes IP (le poste de pilotage le lit sur GitHub) :

```bash
git add inventories/proxmox_lab/hosts.yml && git commit -m "Inventaire du lab" && git push
make lab-all PROVIDER=proxmox
```

Fin attendue : `failed=0` sur les 6 VMs, puis `Lab prêt.`

## 5. Utiliser le lab

```bash
make tunnel-semaphore PROVIDER=proxmox   # http://localhost:3000   compte admin
make tunnel PROVIDER=proxmox             # https://localhost:8443  compte root (GitLab)
make ssh PROVIDER=proxmox                # shell sur le poste de pilotage
cat .secrets/proxmox.secrets.yml         # mots de passe générés
```

## 6. Au quotidien

```bash
make lab-status PROVIDER=proxmox         # état des VMs
make lab-stop PROVIDER=proxmox           # éteindre
make lab-start PROVIDER=proxmox          # rallumer
make deploy-remote PROVIDER=proxmox      # redéployer la configuration (idempotent)
providers/proxmox/lab.sh plan            # voir ce que Terraform changerait
make lab-down PROVIDER=proxmox           # tout supprimer (demande « oui »)
```

## 7. Si ça bloque

Voir le tableau « Problèmes connus » à la fin de [docs/deploiement_proxmox.md](docs/deploiement_proxmox.md).
Les plus fréquents : `admin_sources` ne contient pas ton IP (SSH refusé), contenu `snippets` non activé,
inventaire du poste de pilotage pas encore poussé sur GitHub.
