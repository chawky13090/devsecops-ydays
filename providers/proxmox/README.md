# Provider Proxmox (à écrire, non testé)

Objectif : `providers/proxmox/lab.sh` avec les commandes `up inventory stop start status down myip`
(voir `docs/deploiement_multi_provider.md`).

Plan :

1. Template : importer l'image cloud Debian 13 (`debian-13-genericcloud-amd64.qcow2`), créer une
   VM modèle avec un disque cloud-init (`qm importdisk`, `qm set --ide2 local:cloudinit`).
2. `up` : `qm clone` du modèle ×4, `qm set --ipconfig0 ip=10.104.1.X/24,gw=...`,
   `--ciuser ansible-user --sshkeys <clé publique>`, CPU/RAM selon le contrat.
3. Pare-feu : pare-feu Proxmox (`/etc/pve/firewall/<vmid>.fw`) avec la matrice de flux.
4. `inventory` : écrire `inventories/proxmox/hosts.yml` (même forme que celui d'Azure).

À valider : les VMs démarrent, `ansible all -m ping` répond, `make deploy` passe avec `changed=0`
au second lancement.
