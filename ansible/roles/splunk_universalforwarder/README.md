# splunk_universalforwarder

Installe, configure et démarre le **Splunk Universal Forwarder (UF) 10.6** sur Debian, Ubuntu, Windows et Windows Server. L'UF envoie ensuite les logs de la machine vers un Heavy Forwarder (HF).

Playbook associé : `playbooks/splunk_universalforwarder_deploy_playbook.yml`.

---

## Playbook

### Inventaire

- `hosts: all` : c'est l'**inventaire Semaphore** qui choisit les machines. Un même lancement peut mélanger des hôtes Linux et Windows : chaque hôte n'exécute que les blocs de son OS.
- **Linux** : connexion SSH avec l'utilisateur `ansible-user`. Le rôle élève lui-même ses privilèges (`become`) sur les blocs Linux.
- **Windows** : les hôtes ont besoin de leurs variables de connexion WinRM dans l'inventaire (connexion, port, transport, compte). Le compte WinRM doit être administrateur : aucune élévation n'est faite sous Windows.
- `become: false` au niveau du playbook, car `become` casse les connexions WinRM.

### Variables Semaphore (variable group, passées en extra vars)

Elles sont toutes lues dans la section `vars` du playbook, et seulement là. Le playbook les renomme en variables du rôle. Elles sont **communes à Linux et Windows**.

| Variable Semaphore | Variable du rôle | Utilisation |
|---|---|---|
| `splunk_uf_admin_user` | `splunk_uf_admin_username` | compte admin créé au premier démarrage |
| `splunk_uf_admin_pass` | `splunk_uf_admin_password` | mot de passe admin, 8 caractères minimum |
| `octet3_hf`, `octet4_hf` | `splunk_hf_address` | adresse du HF : `10.104.<octet3_hf>.<octet4_hf>:9997` |
| `index` | `splunk_uf_index` | index Splunk de toutes les sources de logs |

### Variables du lab (définies dans le playbook)

| Variable | OS | Utilisation |
|---|---|---|
| `splunk_ds_address` | Linux et Windows | Deployment Server (DS), **optionnel** : commenté par défaut. Défini, il ajoute la configuration du DS |
| `splunk_uf_sourcetype` | Linux | sourcetype des fichiers surveillés. Sous Windows, les event logs gardent leur sourcetype natif |
| `splunk_uf_linux_monitored_paths` | Linux | répertoires surveillés |
| `splunk_uf_windows_event_logs` | Windows | event logs envoyés (Application, Security, System) |

Les 2 listes de sources de logs sont toujours définies, même si l'inventaire ne contient qu'un seul OS : le contrôle des variables les exige.

### Prérequis Semaphore

- collection `ansible.windows`, nécessaire même pour les hôtes Linux : Ansible charge tous les modules du rôle ;
- `pywinrm`, pour joindre les hôtes Windows.

---

## Rôle

### `defaults/main.yml` : variables et où elles vont

| Variable | OS | Où elle est utilisée |
|---|---|---|
| `splunk_uf_user`, `splunk_uf_group` (`splunkfwd`) | Linux | création du groupe et de l'utilisateur, propriétaire des fichiers de configuration et de `/opt/splunkforwarder`, `User`/`Group` de l'unité systemd. Garder `splunkfwd` : le paquet `.deb` le crée toujours |
| `splunk_uf_uid`, `splunk_uf_gid` (`10011`) | Linux | création de l'utilisateur et du groupe |
| `splunk_uf_release`, `splunk_uf_build` | les deux | noms des paquets et URL de téléchargement |
| `splunk_uf_url` | les deux | base des URLs de téléchargement |
| `splunk_uf_deb` | Linux | chemin du `.deb` sous l'URL. Son nom de fichier sert de destination du téléchargement dans `/var/tmp` |
| `splunk_uf_msi` | Windows | chemin du `.msi` sous l'URL. Son nom de fichier sert de destination du téléchargement dans `C:\Windows\Temp` |
| `splunk_uf_deb_url`, `splunk_uf_msi_url` | Linux / Windows | URL complète, utilisée par la tâche de téléchargement de chaque OS |
| `splunk_uf_deb_checksum` | Linux | contrôle SHA512 du `.deb`, au format `sha512:<hash>` attendu par le module Linux |
| `splunk_uf_msi_checksum` | Windows | contrôle SHA512 du `.msi`, hash seul : le module Windows reçoit l'algorithme à part |
| `splunk_uf_linux_home` (`/opt/splunkforwarder`) | Linux | destination des fichiers de configuration, binaire de l'unité systemd et du contrôle final, home de l'utilisateur |
| `splunk_uf_windows_home` (`C:\Program Files\SplunkUniversalForwarder`) | Windows | destination des fichiers de configuration, binaire `splunk.exe` du contrôle final |
| `splunk_uf_linux_service` (`SplunkForwarder`) | Linux | nom de l'unité systemd : fichier de l'unité, démarrage, handler |
| `splunk_uf_windows_service` (`SplunkForwarder`) | Windows | nom du service créé par le `.msi` : démarrage, handler |

Changer de release : mettre à jour `splunk_uf_release`, `splunk_uf_build` et les 2 checksums ensemble, puis faire de même dans le rôle `splunk_universalforwarder_check`. Le rôle ne gère pas les mises à jour : supprimer l'UF avant d'installer une autre release.

### `tasks/main.yml` : chaîne logique d'exécution

1. **Contrôle des variables** (`sema_var_check`), identique pour les 2 OS : arrêt immédiat si une variable Semaphore ou du playbook manque, ou si le mot de passe fait moins de 8 caractères.
2. **Contrôle de l'OS** (`os_check`) : Debian/Ubuntu x86_64 avec systemd, ou Windows. Tout autre OS est refusé.
3. **Debian / Ubuntu**, selon la documentation *Install a \*nix universal forwarder* :
   1. **Install** (`uf_install`) : groupe puis utilisateur `splunkfwd`, téléchargement du `.deb` avec contrôle du checksum, installation avec `apt`.
   2. **Configure** (`uf_config`) : compte admin (`user-seed.conf`, seulement si aucun compte n'existe encore), DS (si défini), sources de logs, HF. Tout est déposé dans `etc/system/local`, avec `splunkfwd` comme propriétaire.
   3. **Start** (`uf_start`) : dépôt de l'unité systemd, `/opt/splunkforwarder` rendu à `splunkfwd`, démarrage du service et activation au boot.
4. **Windows**, selon la documentation *Install a Windows universal forwarder*. Même logique en 3 étapes, avec ces différences :
   1. **Install** (`uf_install`) :
      - **pas de création d'utilisateur ni de groupe** : c'est le `.msi` qui crée le service et choisit le compte sous lequel il tourne ;
      - téléchargement du `.msi` avec contrôle du checksum (non retéléchargé s'il est déjà présent) ;
      - installation silencieuse : licence acceptée, UF non démarré (pour qu'il démarre avec sa configuration), pas de mot de passe aléatoire écrit en clair dans les logs d'installation. Un log d'installation est conservé dans `C:\Windows\Temp`.
   2. **Configure** (`uf_config`) : **mêmes fichiers et mêmes conditions que sous Linux**, déposés dans `etc\system\local`. Pas de propriétaire ni de droits explicites : les fichiers héritent des droits du répertoire d'installation.
   3. **Start** (`uf_start`) : **pas d'unité ni de changement de propriétaire**, le service existe déjà. Il est démarré et passé en démarrage automatique.
5. **Redémarrages en attente** : les handlers notifiés sont exécutés avant le contrôle final, pour les 2 OS.
6. **Contrôle final** (`uf_status_check`), identique pour les 2 OS : `splunk status` (`splunk.exe status` sous Windows), jusqu'à 6 essais espacés de 10 s. Le gestionnaire de services dit « démarré » même si `splunkd` plante juste après : on interroge donc Splunk lui-même.

   La commande est lancée avec `--no-prompt`. Sans cette option, si elle arrive avant que le premier démarrage ait accepté la licence, elle attend une réponse au clavier et bloque le playbook indéfiniment. Avec l'option, elle échoue tout de suite et l'essai suivant la relance. Ce cas a été reproduit sur un UF installé mais jamais démarré.

### `templates/` : fichiers de configuration

| Template | OS | Fichier généré | Variables utilisées |
|---|---|---|---|
| `user-seed.conf.j2` | les deux, identique | compte admin, lu une seule fois au premier démarrage | `splunk_uf_admin_username`, `splunk_uf_admin_password` |
| `deploymentclient.conf.j2` | les deux, identique | DS à interroger (optionnel) | `splunk_ds_address` |
| `inputs.conf.j2` | les deux, **contenu différent** | sources de logs : un stanza `monitor` par répertoire sous Linux (index, sourcetype, `.bz2` exclus, fichiers de plus de 14 jours ignorés), un stanza `WinEventLog` par event log sous Windows (index seul) | `splunk_uf_index`, `splunk_uf_sourcetype`, `splunk_uf_linux_monitored_paths`, `splunk_uf_windows_event_logs` |
| `outputs.conf.j2` | les deux, identique | HF de destination | `splunk_hf_address` |
| `splunkd.service.j2` | Linux | unité systemd, basée sur celle générée par Splunk | `splunk_uf_linux_home`, `splunk_uf_user`, `splunk_uf_group` |

Mot de passe admin :

- `user-seed.conf` contient le mot de passe **en clair**. Splunk le lit au premier démarrage et l'enregistre hashé dans `etc/passwd`. Il n'est pas hashé par Ansible, car cela demanderait la dépendance `passlib` sur Semaphore.
- La tâche n'affiche jamais le contenu du fichier dans les logs Semaphore.
- Linux : fichier en `0600`, propriétaire `splunkfwd`.
- Windows : le fichier hérite des droits du répertoire d'installation.
- Le fichier n'est déposé que si `etc/passwd` n'existe pas encore. Changer le mot de passe dans Semaphore ne modifie donc pas un UF déjà installé.

Points clés de l'unité systemd (Linux) :

- elle accepte la licence au premier démarrage. Sous Windows, c'est le `.msi` qui l'accepte ;
- elle laisse l'UF lire des logs qui ne lui appartiennent pas (capacité `CAP_DAC_READ_SEARCH`), tout en tournant sous `splunkfwd`. C'est testé par Molecule sur des fichiers `root:adm 0640`. Cette capacité ne fonctionne que pour l'UF : Splunk Enterprise (HF) l'ignore.

### `handlers/main.yml`

| Handler | OS | Déclenché par |
|---|---|---|
| `Restart UF on Linux` | Linux | installation du `.deb`, modification d'un fichier de configuration ou de l'unité systemd. Recharge aussi systemd |
| `Restart UF on Windows` | Windows | installation du `.msi`, modification d'un fichier de configuration |

Pour les 2 OS, un seul redémarrage a lieu, même si plusieurs fichiers ont changé.

### Tags

| Étape (bloc) | Élément (tâche) | Linux | Windows |
|---|---|:-:|:-:|
| `sema_var_check`, `os_check` | contrôles préalables | ✔ | ✔ |
| `uf_install` | `uf_group`, `uf_user` | ✔ | |
| | `uf_download`, `uf_package` | ✔ | ✔ |
| `uf_config` | `admin_conf`, `ds_conf`, `inputs_conf`, `outputs_conf` | ✔ | ✔ |
| `uf_start` | `systemd_conf`, `uf_home_owner` | ✔ | |
| | `uf_service` | ✔ | ✔ |
| `uf_status_check` | contrôle final | ✔ | ✔ |

Un tag lancé sur un inventaire mixte s'applique aux 2 OS. Un tag propre à Linux (`systemd_conf`...) ne fait simplement rien sur un hôte Windows.

### `molecule/default/` : test

- **Plateformes** : Debian 12, Debian 13, Ubuntu 22.04, Ubuntu 24.04, dans des conteneurs Docker avec systemd. **Windows n'est pas testé** (Windows ne tourne pas dans Docker) : ses tâches ne sont couvertes que par le contrôle de syntaxe et doivent être validées sur une vraie machine.
- **Variables de test** : dans `molecule.yml`, à la place du variable group Semaphore (HF et DS fictifs).
- **prepare** : crée les répertoires surveillés et un fichier de log dans chacun, en `root:adm 0640`, que l'UF ne possède pas. Les contenus sont différents : Splunk ignore un fichier dont le début est identique à un fichier déjà lu.
- **converge** : applique le rôle.
- **idempotence** : seconde exécution, qui doit finir sans aucun changement.
- **verify** : interroge l'UF lui-même :
  - utilisateur avec le bon uid/gid ;
  - service actif et activé ;
  - `splunkd` lancé sans root ;
  - release installée ;
  - HF configuré ;
  - chemins surveillés avec le bon index et sourcetype ;
  - chaque fichier de log lu en entier, sans erreur de droits : ça prouve que `CAP_DAC_READ_SEARCH` fonctionne ;
  - DS configuré.

  L'authentification admin prouve aussi que Splunk a bien lu `user-seed.conf` et créé le compte.
