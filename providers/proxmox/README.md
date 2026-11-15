# Provider Proxmox

**Auteur : Chaouki Boussayri**

Implémenté et testé sur Proxmox VE 9.1 (branche `proxmox`). Guide complet :
[docs/deploiement_proxmox.md](../../docs/deploiement_proxmox.md).

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # adapter à ton Proxmox
make lab-all PROVIDER=proxmox                                       # tout, en une commande
```

| Fichier | Rôle |
|---|---|
| `terraform/versions.tf` | Provider `bpg/proxmox` (compatible Terraform et OpenTofu) |
| `terraform/variables.tf` | Tous les paramètres, documentés |
| `terraform/terraform.tfvars.example` | Modèle des paramètres (à copier en `terraform.tfvars`, ignoré par git) |
| `terraform/main.tf` | Image Debian 13, snippet cloud-init, VMs, inventaires Ansible générés |
| `terraform/firewall.tf` | Pare-feu des VMs (refus par défaut, flux autorisés, anti-usurpation) |
| `terraform/inventory.yml.tftpl` | Modèle des inventaires (vue de ton poste et vue de `vm-ansible`) |
| `lab.sh` | Lanceur Terraform (`plan`, `up`, `down`) et exploitation (`start`, `stop`, `status`) |
