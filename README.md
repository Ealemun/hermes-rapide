# Hermes rapide — installeur Windows

Paquet d'installation **déjà construit** de [Hermes Agent](https://github.com/NousResearch/hermes-agent)
(Nous Research, licence MIT) dans sa variante optimisée « Hermes rapide » :
fenêtre en 2 à 3 s, page prête en moins de 30 s à froid, peu de processeur au repos.

Rien à compiler : l'appli est dans la release de ce dépôt. Windows 10 ou 11 (64 bits),
environ 8 Go libres, aucune droit administrateur.

## Installer (une seule ligne, dans PowerShell)

```powershell
Invoke-WebRequest -Uri https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_windows.ps1 -OutFile "$env:TEMP\installer_windows.ps1"; powershell -ExecutionPolicy Bypass -File "$env:TEMP\installer_windows.ps1"
```

Le script télécharge 1,6 Go, contrôle l'empreinte, décompresse l'appli, pose les réglages
et les skills **seulement s'il n'y en a pas déjà**, demande la clé SSPCloud LLM
(saisie masquée, gardée sur ce PC uniquement), puis crée le raccourci
« Hermes rapide » sur le bureau. Sans compter le téléchargement : 3 à 8 minutes.

Aucun compte GitHub, aucun outil `gh` : le téléchargement passe par HTTPS.

**Mettre à jour** : fermer Hermes et relancer la même ligne. Conversations, réglages et
skills déjà présents sont gardés. Si la connexion coupe, relancer aussi (reprise).

## Options

| Option | Effet |
|---|---|
| `-Dossier D:\Hermes` | où mettre l'appli (sinon `%LOCALAPPDATA%\Programs\HermesRapide`) |
| `-Donnees D:\MesDonnees` | où ranger conversations et réglages (sinon `HERMES_HOME`, ou `%LOCALAPPDATA%\hermes`) |
| `-Source E:\paquet` | installer depuis un dossier (clé USB) au lieu de GitHub |
| `-SansCle` | ne pas demander la clé maintenant |
| `-Essai` | essai isolé : ne change aucun réglage de Windows |

## Ce qui n'est pas dans le paquet

Tes conversations, ta mémoire, tes profils, tes clés : ils restent sur chaque appareil.
Le kit SSPCloud (guichet, pod A avec le modèle, sauvegarde S3) est un dépôt séparé,
privé : voir `installation/README.md` du kit.

## Contenu de la release

| Fichier | Rôle |
|---|---|
| `installer_windows.ps1` | le script d'installation (aussi à la racine du dépôt) |
| `hermes-rapide-win-x64.tar.gz.001` | l'appli empaquetée (1,6 Go) |
| `hermes-rapide-win-x64.json` | fiche de contrôle : version, taille, empreinte SHA-256 |

## Licences

Hermes Agent est sous licence MIT de Nous Research : voir [`LICENSE`](LICENSE)
(les copyrights et la licence sont conservés). Les modifications de cette variante
sont publiées sous la même licence. « Hermes » et « Nous Research » ne sont pas
nos marques ; ce dépôt n'est pas un dépôt officiel de Nous Research.
