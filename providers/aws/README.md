# Provider AWS (à écrire, non testé)

Objectif : `providers/aws/lab.sh` (interface dans `docs/deploiement_multi_provider.md`).

Plan :

1. Réseau : VPC `10.104.0.0/16`, sous-réseau `10.104.1.0/24`, passerelle internet.
2. Groupes de sécurité : la matrice de flux du document multi-provider
   (SSH depuis l'IP de l'équipe vers `vm-ansible` seulement).
3. `up` : `aws ec2 run-instances` avec l'AMI Debian 13, `--private-ip-address`, `--key-name`,
   types `t3.small` (2 vCPU / 2 Go) ou `t3.medium` (2 / 4 Go) pour `vm-ansible` et `vm-k3s-ci`.
4. `inventory` : écrire `inventories/aws/hosts.yml`. Un Elastic IP sur `vm-ansible`.

À valider : mêmes tests que pour Proxmox ; surveiller le coût (arrêter les instances avec `stop`).
