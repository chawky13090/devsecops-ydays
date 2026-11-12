# À charger avec "source" dans les jobs CI : prépare le venv Ansible/Molecule persistant.
# $HOME est celui de l'utilisateur gitlab-runner (le venv vit hors du dépôt, réutilisé d'un job à l'autre).
export CI_VENV="$HOME/ci-venv"
python3 -m venv "$CI_VENV"
"$CI_VENV/bin/pip" install -q -r requirements-molecule.txt
export PATH="$CI_VENV/bin:$HOME/ci-tools/bin:$PATH"
ansible-galaxy collection install -q -r requirements.yml
