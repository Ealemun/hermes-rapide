# Hermes rapide — installeur Windows, macOS et Linux

Paquet d'installation **déjà construit** de [Hermes Agent](https://github.com/NousResearch/hermes-agent)
(Nous Research, licence MIT) dans sa variante optimisée « Hermes rapide » :
fenêtre en 2 à 3 s, page prête en moins de 30 s à froid, peu de processeur au repos.

Rien à compiler : l'appli est dans la release de ce dépôt. Aucun compte GitHub, aucun outil `gh`,
aucun droit administrateur : tout passe par HTTPS.

## Installer (une seule ligne à coller)

**Windows 10 ou 11 (64 bits)** — dans PowerShell :

```powershell
Invoke-WebRequest -Uri https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_windows.ps1 -OutFile "$env:TEMP\installer_windows.ps1"; powershell -ExecutionPolicy Bypass -File "$env:TEMP\installer_windows.ps1"
```

**macOS (Apple Silicon : M1, M2, M3, M4)** — dans le Terminal :

```bash
curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_mac.sh | bash
```

**Linux (64 bits, Intel ou AMD)** — dans un terminal :

```bash
curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_linux.sh | bash
```

Le script télécharge l'appli (1 Go environ), contrôle son empreinte SHA-256, l'installe,
pose les réglages et les skills **seulement s'il n'y en a pas déjà**, demande la clé
SSPCloud LLM (saisie masquée, gardée sur cet appareil uniquement), puis crée le lanceur.

| Système | Place nécessaire | Lancement après installation |
|---|---|---|
| Windows | ~8 Go | raccourci « Hermes rapide » sur le bureau |
| macOS | ~6 Go | application « Hermes Rapide » dans Applications |
| Linux | ~6 Go | tape `hermes-rapide` dans un terminal |

## Mettre à jour

- **À la main** : relancer la même ligne que pour l'installation. Conversations, réglages et
  skills déjà présents sont gardés.
- **Automatiquement (par défaut)** : à la fin de l'installation, un petit programme
  « veilleur » est posé et déclenché une fois par jour (tâche planifiée Windows, timer
  systemd ou ligne cron Linux, LaunchAgent launchd macOS). Il compare la version installée
  à la fiche publiée ici et relance l'installeur en silence quand une version plus récente
  existe. Tu n'as rien à faire. Détails : `veilleur/README.md`.
- **Sans les mises à jour automatiques** : `installer_windows.ps1 -SansVeilleur`, ou
  `curl … installer_mac.sh | bash -s -- --sans-veilleur` (idem `installer_linux.sh`,
  ou variable `HERMES_SANS_VEILLEUR=1`).

## Options

Windows (`installer_windows.ps1`) :

| Option | Effet |
|---|---|
| `-Dossier D:\Hermes` | où mettre l'appli (sinon `%LOCALAPPDATA%\Programs\HermesRapide`) |
| `-Donnees D:\MesDonnees` | où ranger conversations et réglages (sinon `HERMES_HOME`, ou `%LOCALAPPDATA%\hermes`) |
| `-Source E:\paquet` | installer depuis un dossier (clé USB) au lieu de GitHub |
| `-SansCle` | ne pas demander la clé maintenant |
| `-Silencieux` | mise à jour par le veilleur : aucune question |
| `-SansVeilleur` | ne pas activer le veilleur de mises à jour |
| `-Essai` | essai isolé : ne change aucun réglage de Windows |

macOS et Linux : voir l'aide de chaque script (`--help`) ; les variables `HERMES_DEPOT`,
`HERMES_BASE_URL` et `HERMES_KIT_URL` servent aux essais.

## Ce qui n'est pas dans le paquet

Tes conversations, ta mémoire, tes profils, tes clés : ils restent sur chaque appareil.
Le kit SSPCloud (guichet, pod A avec le modèle, sauvegarde S3) est un dépôt séparé,
privé : voir `installation/README.md` du kit.

## Ce qu'une mise à jour change

Le veilleur relance l'installeur en silence quand une nouvelle version sort.
À cette occasion, l'installeur ne remplace pas seulement l'application : il
**met aussi à jour le kit** (réglages `config.yaml`, skills livrés, règles).

Pour chaque fichier du kit, comparé à ce qui est déjà dans ton dossier de
données :

| Situation du fichier | Ce que fait la mise à jour |
|---|---|
| absent | posé |
| identique au paquet livré | rien |
| non modifié par toi depuis la pose précédente | remplacé par la nouvelle version |
| modifié par toi | **gardé tel quel** ; la nouvelle version est déposée dans `mises_a_jour/` à côté (même chemin relatif), à comparer quand tu veux |

Pour le savoir, l'installeur tient une liste d'empreintes SHA-256 des fichiers
qu'il a posés : `.kit-manifeste.txt` dans le dossier de données. Une
installation antérieure à cette liste (sans manifeste) n'est jamais écrasée :
ses fichiers sont tous considérés comme « modifiés par toi ».

## Contenu de la release

| Fichier | Rôle |
|---|---|
| `installer_windows.ps1` | installeur Windows |
| `installer_mac.sh` | installeur macOS (Apple Silicon) |
| `installer_linux.sh` | installeur Linux x64 |
| `hermes-rapide-win-x64.tar.gz.001` | l'appli Windows empaquetée (1,6 Go) |
| `hermes-rapide-mac-arm64.zip` | l'appli macOS empaquetée (903 Mo) |
| `hermes-rapide-linux-x64.AppImage` | l'appli Linux empaquetée (1 Go) |
| `hermes-rapide-kit.tar.gz` | les réglages et skills par défaut pour macOS et Linux (Windows les a déjà dans son paquet) |
| `hermes-rapide-*.json` | fiches de contrôle : version, taille, empreinte SHA-256 |
| `veilleur_hermes.sh`, `veilleur_mac.sh` | veilleur de mises à jour (Linux, macOS) |
| `veilleur_hermes_windows.ps1` | veilleur de mises à jour (Windows) |
| `hermes-veilleur.service`, `hermes-veilleur.timer` | déclencheur systemd (Linux) |
| `fr.ealemun.hermes-rapide.veilleur.plist`, `activer_veilleur_mac.sh` | déclencheur launchd (macOS) |

Tous ces fichiers sont à plat dans la release (c'est ce que téléchargent les
commandes ci-dessus) et rangés dans `veilleur/` dans le dépôt.

Le dossier `veilleur/` du dépôt donne les instructions d'activation
système par système.

## Licences

Hermes Agent est sous licence MIT de Nous Research : voir [`LICENSE`](LICENSE)
(les copyrights et la licence sont conservés). Les modifications de cette variante
sont publiées sous la même licence. « Hermes » et « Nous Research » ne sont pas
nos marques ; ce dépôt n'est pas un dépôt officiel de Nous Research.
