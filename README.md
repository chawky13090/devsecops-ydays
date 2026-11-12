# Projet DevSecOps (Y Days)

- **Environnement Azure, réseau, sécurité, coûts, commandes** : voir [docs/environnement_azure.md](docs/environnement_azure.md).
- **Méthodologie des playbooks et rôles** : la suite de ce document.

---

# Méthodologie de construction des playbooks et rôles

Ce document explique comment un playbook et son rôle sont construits : ce que contient chaque fichier, comment les fichiers interagissent entre eux et avec Semaphore, et quelles conventions de nommage suivre.

Les extraits de code servent d'illustration. Ils viennent du couple `splunk_universalforwarder_deploy_playbook.yml` / `splunk_universalforwarder` (installation du Splunk Universal Forwarder) et sont volontairement incomplets.

---

## 1. Architecture

Un playbook appelle un rôle. Le playbook dit **où** et **avec quelles valeurs**, le rôle dit **comment**.

```text
ansible.cfg                          # roles_path = ./ansible/roles
playbooks/
└── <produit>_<action>_playbook.yml  # point d'entrée lancé par Semaphore
ansible/roles/
└── <nom_du_role>/
    ├── defaults/main.yml            # valeurs par défaut du rôle
    ├── handlers/main.yml            # actions déclenchées par un changement (redémarrage...)
    ├── meta/main.yml                # fiche d'identité du rôle
    ├── molecule/default/            # test automatisé du rôle
    ├── requirements.txt             # outils/dépendances pour lint et tests
    ├── tasks/main.yml               # coeur logique : les étapes exécutées
    └── templates/*.j2               # fichiers de configuration
```

## 2. Chaîne d'exécution

```text
 Semaphore                      Playbook                         Rôle
┌──────────────────┐          ┌────────────────────┐          ┌───────────────────────┐
│ Inventaire       │ ───────► │ hosts: all         │          │                       │
│ Variable group   │ ───────► │ vars:              │ ───────► │ tasks/main.yml        │
│ (--extra-vars)   │          │   traduction des   │          │   ▲ defaults/main.yml │
│ Survey / Tags    │          │   variables        │          │   ├─► templates/*.j2  │
└──────────────────┘          │ roles:             │          │   └─► handlers/       │
                              └────────────────────┘          └───────────────────────┘
```

1. **Semaphore** fournit les machines (inventaire) et les valeurs propres à un lancement (variable group, survey), passées en `--extra-vars`.
2. Le **playbook** reçoit ces valeurs, les renomme en variables du rôle et appelle le rôle.
3. Le **rôle** complète avec ses `defaults`, exécute `tasks/main.yml`, qui génère les `templates` et déclenche les `handlers`.

Règle principale : **le rôle ne connaît pas Semaphore**. Seul le playbook lit les variables Semaphore. On peut donc tester le rôle seul (Molecule), ou l'appeler depuis un autre playbook sans rien modifier.

---

## 3. Le playbook

Le playbook est court. On y trouve, dans cet ordre :

| Élément | Contenu |
|---|---|
| `name` | Ce que fait le playbook |
| `hosts` | Les machines visées (`all` : l'inventaire Semaphore choisit les machines) |
| Connexion | `remote_user`, `become`, exécutables SSH |
| `vars` : variables Semaphore | **Toutes** les variables Semaphore, regroupées au même endroit et renommées en variables du rôle |
| `vars` : variables du lab | Les valeurs propres à l'environnement, communes à toutes les machines (sources de logs...) |
| `roles` | Le rôle appelé |

```yaml
- name: Install Universal Forwarder (Splunk UF)
  hosts: all
  remote_user: ansible-user
  # The role escalates privileges itself on Linux only ("become" breaks WinRM)
  become: false
  vars:
    # Every Semaphore variable is used here, and only here:
    #   splunk_uf_admin_user, splunk_uf_admin_pass, octet3_hf, octet4_hf, index
    splunk_uf_admin_username: "{{ splunk_uf_admin_user }}"
    splunk_hf_address: "10.104.{{ octet3_hf }}.{{ octet4_hf }}:9997"
    splunk_uf_index: "{{ index }}"
    ...
  roles:
    - splunk_universalforwarder
```

Pourquoi traduire au lieu d'utiliser directement les noms Semaphore ?

- On voit **d'un coup d'oeil** tout ce que Semaphore doit fournir.
- Les noms Semaphore restent courts (`index`), alors que les variables du rôle suivent la convention de nommage (ex:`splunk_uf_index`).
- Une valeur peut être **construite** à partir de plusieurs variables Semaphore (`splunk_hf_address`).

Côté Semaphore, un template = un playbook + un inventaire + un variable group. Les tags se passent dans les champs *Tags* / *Skip tags* du template.

---

## 4. Le rôle

### Rôle de chaque fichier

| Fichier | Rôle | Interagit avec |
|---|---|---|
| `tasks/main.yml` | **Cœur logique** : les étapes exécutées, dans l'ordre | lit `defaults` et les variables du playbook, appelle les `templates`, notifie les `handlers` |
| `defaults/main.yml` | **Valeurs par défaut** techniques du rôle : versions, URLs, chemins, noms de services. Jamais les choix de fonctionnement (voir la règle plus bas). Priorité la plus faible : le playbook ou Semaphore peuvent les surcharger | utilisé par `tasks` et `templates` |
| `templates/*.j2` | **Fichiers de configuration** générés (Jinja2) : on écrit le fichier final avec des variables à la place des valeurs | rempli avec les variables, déposé par une tâche `template` |
| `handlers/main.yml` | **Actions différées**, exécutées seulement si une tâche a changé quelque chose (ex. redémarrer le service après une modification de configuration) | déclenché par `notify` dans `tasks` |
| `meta/main.yml` | **Fiche d'identité** : auteur, description, OS supportés, version Ansible minimale, dépendances | lu par Ansible Galaxy et `ansible-lint` |
| `molecule/default/` | **Test automatisé** : crée des conteneurs, applique le rôle, vérifie le résultat, puis détruit les conteneurs | appelle le rôle avec des variables de test, à la place de Semaphore |
| `requirements.txt` | **Outils** pour développer le rôle : `ansible-core`, `ansible-lint`, `molecule`... | `pip install -r requirements.txt` |

### `defaults/main.yml` : les valeurs qui changent rarement

On y met ce qui dépend du produit installé, pas du lab : release, URLs, checksums, chemins, utilisateur. Une valeur construite à partir d'autres valeurs est définie ici une seule fois.

```yaml
# UF release: update the release, the build and both checksums together
splunk_uf_release: "10.6.0.5"
splunk_uf_url: "https://download.splunk.com/products/universalforwarder/releases/{{ splunk_uf_release }}"
splunk_uf_deb_url: "{{ splunk_uf_url }}{{ splunk_uf_deb }}"
```

Répartition des variables :

| Où | Quoi | Exemple |
|---|---|---|
| Semaphore | ce qui change d'un lancement à l'autre ou est secret | mot de passe admin, adresse du HF, index |
| Playbook | ce qui est propre au lab et commun à toutes les machines | chemins de logs surveillés |
| `defaults` du rôle | ce qui est propre au produit installé | release, URL, checksum, chemin d'installation |

**Règle : pas de valeur par défaut pour un choix de fonctionnement.** Un choix de fonctionnement décide de ce que fait le rôle : activer une interface, indexer en local, donner des droits de lecture… Il ne va pas dans `defaults`, même si le produit a une valeur par défaut. L'appelant doit le fournir explicitement (le playbook, depuis Semaphore ou non, ou le `molecule.yml` d'un test), et le contrôle préalable arrête le rôle s'il manque.

Pourquoi : une valeur par défaut s'applique sans prévenir dès qu'une ligne est oubliée ou supprimée du playbook. Le rôle prendrait alors un comportement que personne n'a choisi, et la seule trace serait parfois un message dans les logs du produit. Les `defaults` ne gardent que les valeurs techniques, dont l'oubli ne change pas le comportement voulu.

```yaml
# defaults/main.yml: no value for splunk_hf_web_enabled, on purpose

# tasks/main.yml
- name: Check mandatory variables (Semaphore variable group) are provided
  ansible.builtin.assert:
    that:
      - splunk_hf_web_enabled is defined and splunk_hf_web_enabled | string | lower in ["true", "false"]
      ...
  tags: sema_var_check
```

### `tasks/main.yml` : le cœur logique

Toujours la même structure, de haut en bas :

1. **Contrôles préalables** : le rôle s'arrête tout de suite, avec un message clair, si une variable manque ou si l'OS n'est pas supporté.
2. **Un bloc par étape de la documentation officielle et par OS** (télécharger, installer, configurer, démarrer). Le bloc porte la condition sur l'OS et le tag de l'étape.
3. **Contrôle final** : le résultat est vérifié, au lieu de supposer que tout s'est bien passé.

```yaml
- name: Check mandatory variables (Semaphore variable group) are provided
  ansible.builtin.assert:
    that:
      - splunk_hf_address is defined
      - splunk_uf_index is defined and splunk_uf_index | length > 0
    fail_msg: "Missing or invalid variables (Semaphore variable group or playbook), see the failed assertion above."
  tags: sema_var_check

- name: Install UF on Debian/Ubuntu
  become: true
  block:
    - name: Download the UF package .deb
      ansible.builtin.get_url:
        url: "{{ splunk_uf_deb_url }}"
        ...
      tags: uf_download

    - name: Install UF with .deb
      ansible.builtin.apt:
        ...
      notify: Restart UF on Linux
      tags: uf_package
  when: ansible_os_family == "Debian"
  tags: uf_install
```

Chaque tâche du bloc correspond à une étape de la documentation : on lit le bloc comme la procédure officielle.

Bonnes pratiques :

- Tout ce qui est ignoré doit être visible : pas de `ignore_errors`. Un `failed_when: false` n'est acceptable que si un contrôle explicite suit.
- Un `assert` a toujours un `fail_msg` qui dit quoi corriger.
- Une tâche `command` / `shell` qui ne fait que lire porte `changed_when: false`.

### `templates/` : la configuration générée

Le template est le fichier de configuration final. Seules les valeurs sont remplacées par des variables. On ne met pas de logique complexe dans un template : seulement des boucles ou conditions simples.

```ini
[tcpout:heavy_forwarder]
server = {{ splunk_hf_address }}
```

La tâche qui le dépose notifie le handler, pour que le service relise la configuration :

```yaml
- name: Set outputs config (HF)
  ansible.builtin.template:
    src: outputs.conf.j2
    dest: "{{ splunk_uf_linux_home }}/etc/system/local/outputs.conf"
  notify: Restart UF on Linux
  tags: outputs_conf
```

### `handlers/main.yml` : les actions différées

Un handler ne s'exécute que si une tâche qui le notifie a renvoyé `changed`, et **une seule fois**, même si plusieurs tâches le notifient. Modifier 3 fichiers de configuration provoque donc un seul redémarrage. Le nom du handler doit être exactement celui utilisé dans `notify`.

```yaml
- name: Restart UF on Linux
  ansible.builtin.systemd_service:
    name: "{{ splunk_uf_linux_service }}"
    state: restarted
```

### `molecule/default/` : le test du rôle

Molecule remplace Semaphore pendant les tests : il crée des conteneurs, fournit les variables, applique le rôle et vérifie le résultat.

| Fichier | Rôle |
|---|---|
| `molecule.yml` | Configuration : images Docker (une par OS testé) et variables de test (à la place de Semaphore) |
| `Dockerfile.j2` | Image de test (Python, systemd...) |
| `collections.yml` | Collections Ansible nécessaires au rôle |
| `prepare.yml` | Prépare la machine avant le rôle (ex. créer les répertoires de logs) |
| `converge.yml` | Applique le rôle |
| `verify.yml` | Vérifie le résultat réel (service actif, configuration lue par l'outil...), pas seulement que les tâches ont réussi |

Les variables de test, dans `molecule.yml`, remplacent celles du variable group Semaphore :

```yaml
provisioner:
  inventory:
    group_vars:
      all:
        splunk_hf_address: "hf.molecule.test:9997"
        splunk_uf_index: "molecule_index"
```

`molecule test` enchaîne la création, `converge`, une seconde exécution (idempotence : elle doit finir avec `changed=0`), `verify`, puis la destruction des conteneurs.

---

## 5. Conventions de nommage

### Noms de fichiers

| Élément | Format | Exemple |
|---|---|---|
| Rôle | `<produit>` en entier, `_<action>` si ce n'est pas l'installation | `splunk_universalforwarder`, `splunk_universalforwarder_remove` |
| Playbook | `<produit>_<action>_playbook.yml` | `splunk_universalforwarder_deploy_playbook.yml`, `splunk_universalforwarder_remove_playbook.yml` |
| Template | nom du fichier généré + `.j2` | `outputs.conf.j2` |

### Variables

Code et commentaires en anglais. Les abréviations officielles de l'éditeur sont utilisées partout : UF (Universal Forwarder), HF (Heavy Forwarder), DS (Deployment Server).

| Règle | Exemple |
|---|---|
| Préfixe `<éditeur>_<composant>_` | `splunk_uf_index`, `splunk_hf_address` |
| L'OS dans le nom quand la valeur en dépend | `splunk_uf_linux_home`, `splunk_uf_windows_home` |
| Le type de paquet dans le nom quand il en dépend | `splunk_uf_deb_url`, `splunk_uf_msi_checksum` |
| Variables enregistrées (`register`) avec le même préfixe | `splunk_uf_passwd`, `splunk_uf_status` |
| Variables Semaphore : noms courts, traduits dans le playbook | `index` → `splunk_uf_index` |
| Le nom dit ce que contient la variable | `splunk_uf_linux_monitored_paths` plutôt que `splunk_logs` |

### Blocs et tâches

| Élément | Format | Exemple |
|---|---|---|
| Bloc | `<Étape> <composant> on <OS>` | `Install UF on Debian/Ubuntu`, `Configure UF on Windows` |
| Tâche | phrase à l'impératif qui dit ce qui est fait | `Download the UF package .deb`, `Set outputs config (HF)` |
| Contrôle | `Check ...` | `Check the OS is supported (Windows)` |
| Handler | `<Action> <composant> on <OS>` | `Restart UF on Linux` |

### Tags

Deux niveaux de tags, pour pouvoir lancer une étape entière ou un seul élément :

| Niveau | Où | Format | Exemple |
|---|---|---|---|
| Étape | sur le bloc | `<composant>_<étape>` | `uf_install`, `uf_config`, `uf_start` |
| Élément | sur chaque tâche | `<objet>_<type>` | `uf_download`, `uf_package`, `inputs_conf`, `outputs_conf` |
| Contrôle préalable | sur les `assert` | `<objet>_check` | `sema_var_check`, `os_check` |

Un tag désigne le même objet dans tous les rôles : `uf_package` cible le paquet, qu'on l'installe, le supprime ou le vérifie.

Exemple : ne redéployer que les sources de logs, sans réinstaller.

```bash
ansible-playbook playbooks/splunk_universalforwarder_deploy_playbook.yml --tags inputs_conf
```
