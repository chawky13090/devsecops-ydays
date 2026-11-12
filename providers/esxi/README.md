# Provider ESXi / vSphere (à écrire, non testé)

Objectif : `providers/esxi/lab.sh` (interface dans `docs/deploiement_multi_provider.md`).

Plan :

1. Importer l'OVA Debian 13 cloud avec `govc import.ova`, en passant la clé SSH et l'utilisateur
   `ansible-user` par les propriétés cloud-init (`guestinfo.userdata`).
2. `up` : `govc vm.clone` ×4, `govc vm.change -c <vCPU> -m <Mo>`, port group dédié `10.104.1.0/24`.
3. Pare-feu : filtrage sur une VM passerelle ou pare-feu distribué (NSX) ; sinon appliquer
   le pare-feu `nftables` par VM (étape prévue, voir le document multi-provider).
4. `inventory` : écrire `inventories/esxi/hosts.yml`.

À valider : mêmes tests que pour Proxmox.
