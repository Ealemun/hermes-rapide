#!/usr/bin/env bash
# =============================================================================
# installer_mac.sh — installe / met à jour « Hermes rapide » sur macOS (Apple Silicon)
# -----------------------------------------------------------------------------
# La ligne à coller dans Terminal (Mac Apple Silicon : M1, M2, M3, M4) :
#
#   curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_mac.sh | bash
#
# Paquet : une archive .zip contenant l'application « Hermes Agent <sha>.app »
# (non signée, ni notarisée — pas de certificat Apple pour l'instant). Le .zip
# est décompressé dans ~/Applications et renommé en « Hermes Rapide.app » pour
# garder un chemin STABLE d'une version à l'autre (mises à jour atomiques).
#
# Ce que fait le script, dans l'ordre :
#   1. vérifie macOS, Apple Silicon, les outils, et que l'appli n'est pas ouverte ;
#   2. télécharge la « fiche » (métadonnées) et vérifie la place disque ;
#   3. télécharge le(s) morceau(x) du paquet (avec reprise) et vérifie chacun
#      (taille + empreinte sha256) ;
#   4. recolle le .zip s'il y a plusieurs morceaux, le décompresse, puis échange
#      l'application de façon atomique vers ~/Applications/Hermes Rapide.app ;
#   5. enlève la marque de quarantaine (xattr) et crée le lanceur de commande
#      « hermes-rapide » (~/.local/bin) ;
#   6. pose les réglages, skills et règles SEULEMENT s'ils n'existent pas déjà ;
#   7. écrit install-stamp.json (contrat avec le veilleur de mise à jour).
#
# Le kit (config.yaml, regles/, skills/) ne voyage PAS dans le .zip : il est
# récupéré depuis un asset séparé de la release, « hermes-rapide-kit.tar.gz ».
# S'il est absent, l'installation continue quand même (réglages par défaut).
#
# Le relancer sert à mettre à jour : les conversations et les réglages de
# ${HERMES_HOME:-~/.hermes} ne sont jamais écrasés. Aucun droit admin requis.
#
# Pourquoi ~/Applications et pas /Applications : /Applications demande des
# droits admin (ou au moins une invite), et une ligne à copier-coller pour un
# débutant ne doit pas demander de mot de passe. ~/Applications marche pareil
# pour l'utilisateur et évite tout problème de droits. Alternative documentée :
# déplacer « Hermes Rapide.app » vers /Applications avec le Finder (glisser-déposer).
#
# Important : ce script ne doit JAMAIS lire le terminal. Il est prévu pour être
# passé par tube (curl | bash), où l'entrée standard EST le script lui-même.
# Tout est non interactif ; --silencieux (ou HERMES_MAJ=1) coupe en plus les
# messages d'avancement pour le veilleur de mise à jour.
#
# Compatible bash 3.2 (celui de /bin/bash sur macOS) : pas de tableaux
# associatifs, pas de ${var,,}, pas de readarray/mapfile.
#
# ---- Surcharges pour tests ---------------------------------------------------
#   HERMES_BASE_URL  base où télécharger la fiche et les morceaux
#                    (défaut : https://github.com/<dépôt>/releases/latest/download).
#   HERMES_DEPOT     dépôt GitHub public (défaut : Ealemun/hermes-rapide).
#   HERMES_FICHE     adresse OU fichier local de la fiche.
#   HERMES_KIT_URL   adresse du kit (défaut : <HERMES_BASE_URL>/hermes-rapide-kit.tar.gz).
#   HERMES_KIT_DIR   dossier kit local (prioritaire sur HERMES_KIT_URL ; test/USB).
#   HERMES_MAJ=1     ou --silencieux : mode non interactif (veilleur).
#   HERMES_HOME      dossier de données (défaut : ~/.hermes), jamais écrasé.
# =============================================================================

set -euo pipefail

# --------------------------------------------------------------- constantes
NOM="hermes-rapide-mac-arm64"                    # nom de la fiche sur les releases
DEPOT="${HERMES_DEPOT:-Ealemun/hermes-rapide}"   # dépôt GitHub (surcharge test)
BASE="${HERMES_BASE_URL:-https://github.com/$DEPOT/releases/latest/download}"
FICHE_DIST="${HERMES_FICHE:-$BASE/$NOM.json}"    # fiche : adresse, ou fichier local (test)
DOSSIER="$HOME/Applications/Hermes Rapide.app"   # où va l'application (chemin stable)
DONNEES="${HERMES_HOME:-$HOME/.hermes}"          # données, jamais écrasées
# Dossiers de travail (indépendants de DOSSIER, pour éviter les noms « .app.xxx »)
CACHE="$HOME/Applications/HermesRapide.telechargement"
NEUF="$HOME/Applications/HermesRapide.nouveau"
ANCIEN="$HOME/Applications/HermesRapide.ancien"
MARGE=1073741824                                 # 1 Go de marge sur la place disque

SILENCIEUX=0
# HERMES_MAJ=1 : le veilleur de mise à jour nous appelle en mode silencieux.
if [ "${HERMES_MAJ:-0}" = "1" ]; then
  SILENCIEUX=1
fi
# Opt-out du veilleur : --sans-veilleur ou HERMES_SANS_VEILLEUR=1.
SANS_VEILLEUR=0
if [ "${HERMES_SANS_VEILLEUR:-0}" = "1" ]; then
  SANS_VEILLEUR=1
fi

# ----------------------------------------------------------------- messages
DEBUT=$(date +%s)

msg() { # affiche seulement si pas en mode silencieux
  if [ "$SILENCIEUX" != "1" ]; then
    printf '%s\n' "$*"
  fi
}

etape() { # étape numérotée, avec le temps écoulé depuis le début
  local maintenant ecoule
  maintenant=$(date +%s)
  ecoule=$(( maintenant - DEBUT ))
  if [ "$SILENCIEUX" != "1" ]; then
    printf '[%02d:%02d] %s\n' "$(( ecoule / 60 ))" "$(( ecoule % 60 ))" "$1"
  fi
}

erreur() { # $1 = code de retour, la suite = message (vers la sortie d'erreur)
  printf '\n' >&2
  printf 'Erreur : %s\n' "$2" >&2
  exit "$1"
}

# Si une commande échoue alors qu'on ne l'avait pas prévue (set -e), on
# s'explique et on ne laisse pas un état à moitié installé : l'ancienne
# version, s'il y en avait une, reste intacte.
# (appelée via trap, pas en direct)
# shellcheck disable=SC2329
sur_erreur() {
  local code=$?
  printf '\nInstallation interrompue (code d'"'"'erreur %s).\n' "$code" >&2
  printf 'L'"'"'ancienne version, s'"'"'il y en avait une, est intacte.\n' >&2
  printf 'Relance la commande : les morceaux déjà téléchargés et vérifiés seront réutilisés.\n' >&2
  exit 1
}
trap sur_erreur ERR

usage() {
  cat <<'USAGE'
installer_mac.sh — installe / met à jour « Hermes rapide » sur macOS (Apple Silicon).

Usage :
  bash installer_mac.sh [option]

Options :
  --silencieux, -q   pas de messages d'avancement (mode veilleur) ; les erreurs
                     restent sur la sortie d'erreur
  --aide, -h         cette aide

Variables d'environnement (surcharges pour les tests) :
  HERMES_MAJ=1            équivaut à --silencieux (contrat du veilleur)
  HERMES_HOME=dossier     dossier des données (défaut : ~/.hermes), jamais écrasé
  HERMES_DEPOT=prop/dep   dépôt GitHub (défaut : Ealemun/hermes-rapide)
  HERMES_BASE_URL=adresse du dossier où télécharger la fiche et les morceaux
  HERMES_FICHE=adresse|fichier   adresse de la fiche, ou fichier local
  HERMES_KIT_URL=adresse         adresse du kit (défaut : <BASE>/hermes-rapide-kit.tar.gz)
  HERMES_KIT_DIR=dossier         dossier kit local (prioritaire ; test/USB)

Codes de retour :
  0  installation ou mise à jour réussie
  1  erreur imprévue
  2  option invalide
  3  macOS Apple Silicon nécessaire
  4  téléchargement ou vérification impossible
  5  place disque insuffisante
  6  paquet abîmé ou incomplet
  7  Hermes rapide est ouvert (ferme-le, puis relance)
USAGE
}

# ------------------------------------------------------------------ options
if [ "$#" -gt 0 ]; then
  for arg in "$@"; do
    case "$arg" in
      --silencieux|--quiet|-q) SILENCIEUX=1 ;;
      --sans-veilleur) SANS_VEILLEUR=1 ;;
      --aide|--help|-h) usage; exit 0 ;;
      *)
        printf 'Option inconnue : %s\n\n' "$arg" >&2
        usage >&2
        exit 2
        ;;
    esac
  done
fi

# -------------------------------------------------------------- petits outils

en_go() { # $1 = nombre d'octets ; affiche une taille lisible
  awk -v octets="$1" 'BEGIN { printf "%.1f Go", octets / 1073741824 }'
}

# Lit un champ texte de la fiche. La fiche est au format produit par notre
# GitHub Actions : objets plates, une valeur par clé.
champ_fiche() { # $1 = nom du champ, $2 = fichier de la fiche
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$2" | head -n 1 || true
}

champ_nombre() { # $1 = nom du champ numérique, $2 = fichier de la fiche
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p' "$2" | head -n 1 || true
}

# Vrai si le fichier existe et a la bonne taille et la bonne empreinte
# (donc complet et non abîmé).
verifier_morceau() { # $1 = fichier, $2 = taille attendue, $3 = empreinte attendue
  local taille_reelle empreinte attendue
  [ -f "$1" ] || return 1
  # Sur macOS, « stat -f %z » donne la taille en octets (version BSD de stat).
  taille_reelle=$(stat -f %z "$1" 2>/dev/null) || return 1
  [ "$taille_reelle" = "$2" ] || return 1
  # Sur macOS on utilise shasum (sha256sum n'existe pas par défaut). On
  # compare en minuscules des deux côtés, peu importe la casse de la fiche.
  empreinte=$(shasum -a 256 "$1" | awk '{ print $1 }' | tr 'A-F' 'a-f') || return 1
  attendue=$(printf '%s' "$3" | tr 'A-F' 'a-f')
  [ "$empreinte" = "$attendue" ] || return 1
  return 0
}

# Télécharge un fichier avec reprise. Ne vérifie PAS le résultat ici : la
# vérification se fait après, pour décider s'il faut reprendre ou repartir.
telecharger_brut() { # $1 = adresse, $2 = destination
  if [ "$SILENCIEUX" = "1" ]; then
    curl --fail --location --continue-at - --silent --show-error \
      --output "$2" "$1"
  else
    curl --fail --location --continue-at - --output "$2" "$1"
  fi
}

# Étiquette de la release, au mieux (« inconnu » sinon) : documentation pour
# install-stamp.json, jamais un motif d'échec. Seulement si la fiche vient d'une
# adresse http(s) : avec une fiche locale (mode test), on nequête pas GitHub.
trouver_tag() {
  local redirection=""
  case "$FICHE_DIST" in
    http://*|https://*)
      redirection=$(curl --silent --head --max-time 20 "$FICHE_DIST" 2>/dev/null \
        | tr -d '\r' | sed -n 's/^[Ll]ocation:[[:space:]]*//p' | head -n 1) || redirection=""
      case "$redirection" in
        */releases/download/*)
          redirection=$(printf '%s' "$redirection" \
            | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p') || redirection=""
          ;;
        *) redirection="" ;;
      esac
      if [ -z "$redirection" ]; then
        redirection=$(curl --silent --max-time 20 "https://api.github.com/repos/$DEPOT/releases/latest" 2>/dev/null \
          | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1) || redirection=""
      fi
      ;;
  esac
  if [ -z "$redirection" ]; then
    redirection="inconnu"
  fi
  printf '%s' "$redirection"
}

# =============================================================== 1. contrôles
etape "1/7 contrôles"
if [ "$(uname -s)" != "Darwin" ]; then
  erreur 3 "cet installateur est réservé à macOS (système détecté : $(uname -s))."
fi
if [ "$(uname -m)" != "arm64" ]; then
  erreur 3 "cet installateur est réservé aux Mac Apple Silicon (M1, M2, M3, M4) — processeur détecté : $(uname -m).
       Si Terminal a été ouvert sous Rosetta, rouvre-le normalement
       (Finder > Applications > Utilitaires > Terminal), puis relance la commande."
fi
for outil in curl shasum; do
  if ! command -v "$outil" >/dev/null 2>&1; then
    erreur 1 "outil nécessaire absent : $outil."
  fi
done
# Décompression du .zip : « ditto » (outils macOS, préserve les métadonnées des
# .app) de préférence, sinon « unzip » (présent par défaut sur macOS).
OUTIL_DEZIP="ditto"
command -v ditto >/dev/null 2>&1 || OUTIL_DEZIP="unzip"
if ! command -v "$OUTIL_DEZIP" >/dev/null 2>&1; then
  erreur 1 "ni « ditto » ni « unzip » ne sont disponibles : impossible de décompresser le paquet."
fi
# Refus d'installer si l'application est déjà ouverte.
if command -v pgrep >/dev/null 2>&1 && pgrep -f "$DOSSIER/" >/dev/null 2>&1; then
  erreur 7 "Hermes rapide semble ouvert.
       Ferme-le complètement (Cmd+Q, ou menu Hermes > Quitter), puis relance la commande."
fi
msg "        appli   : $DOSSIER"
msg "        données : $DONNEES"

# ============================================== 2. fiche et place disque
etape "2/7 fiche et place disque"
mkdir -p "$CACHE" "$HOME/Applications"
FICHE="$CACHE/$NOM.json"
LISTE="$CACHE/morceaux.txt"
if [ -f "$FICHE_DIST" ]; then
  cp "$FICHE_DIST" "$FICHE"
else
  curl --fail --location --silent --show-error --output "$FICHE" "$FICHE_DIST" \
    || erreur 4 "fiche impossible à télécharger : $FICHE_DIST
       (vérifie ta connexion, puis relance la commande)."
fi

COMMIT=$(champ_fiche "commit" "$FICHE")
DATE_FICHE=$(champ_fiche "date" "$FICHE")
TAILLE_INSTALLEE=$(champ_nombre "taille_installee" "$FICHE")
TAILLE_PAQUET=$(champ_nombre "taille_paquet" "$FICHE")
[ -n "$COMMIT" ] || erreur 6 "fiche incomplète ou illisible (commit absent) : $FICHE"
[ -n "$TAILLE_INSTALLEE" ] || erreur 6 "fiche incomplète ou illisible (taille_installee absente) : $FICHE"
[ -n "$TAILLE_PAQUET" ] || erreur 6 "fiche incomplète ou illisible (taille_paquet absente) : $FICHE"
if [ -n "$DATE_FICHE" ]; then
  msg "        version : commit $COMMIT — $DATE_FICHE"
else
  msg "        version : commit $COMMIT"
fi

# Chaque morceau est décrit par un objet {« nom »…« taille »…« sha256 »…}.
{ tr '\n' ' ' < "$FICHE" | { grep -o '{[^{}]*}' || true; }; } | while IFS= read -r objet; do
  nom_objet=$(printf '%s' "$objet" | sed -n 's/.*"nom"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  taille_objet=$(printf '%s' "$objet" | sed -n 's/.*"taille"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p')
  sha_objet=$(printf '%s' "$objet" | sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  printf '%s\t%s\t%s\n' "$nom_objet" "$taille_objet" "$sha_objet"
done > "$LISTE"

NOMBRE_MORCEAUX=0
while IFS=$'\t' read -r nom_valide taille_valide sha_valide; do
  NOMBRE_MORCEAUX=$(( NOMBRE_MORCEAUX + 1 ))
  if [ -z "$nom_valide" ]; then
    erreur 6 "fiche illisible : un morceau n'a pas de nom."
  fi
  case "$taille_valide" in
    ''|*[!0-9]*)
      erreur 6 "fiche illisible : taille invalide pour le morceau $nom_valide." ;;
  esac
  if [ "${#sha_valide}" -ne 64 ]; then
    erreur 6 "fiche illisible : empreinte invalide pour le morceau $nom_valide."
  fi
  case "$sha_valide" in
    *[!0-9a-fA-F]*)
      erreur 6 "fiche illisible : l'empreinte de $nom_valide n'est pas en hexadécimal." ;;
  esac
done < "$LISTE"
if [ "$NOMBRE_MORCEAUX" -lt 1 ]; then
  erreur 6 "la fiche ne déclare aucun morceau : $FICHE"
fi

# Place libre : l'application, le paquet, et 1 Go de marge. En mise à jour,
# l'ancienne version reste en place tant que la nouvelle n'est pas prête.
BESOIN=$(( TAILLE_INSTALLEE + TAILLE_PAQUET + MARGE ))
if [ -d "$DOSSIER" ]; then
  ANCIENNE_TAILLE_KO=$(du -sk "$DOSSIER" | awk '{ print $1 }')
  BESOIN=$(( BESOIN + ANCIENNE_TAILLE_KO * 1024 ))
fi
LIBRE_KO=$(df -Pk "$HOME" | awk 'NR == 2 { print $4 }')
LIBRE=$(( LIBRE_KO * 1024 ))
if [ "$LIBRE" -lt "$BESOIN" ]; then
  erreur 5 "place disque insuffisante : il faut $(en_go "$BESOIN"), il reste $(en_go "$LIBRE").
       Libère de la place (vide la corbeille, supprime des fichiers), puis relance."
fi
msg "        place : $(en_go "$LIBRE") libres — suffisante"

# ================================================== 3. téléchargement du paquet
etape "3/7 téléchargement du paquet"
msg "        $NOMBRE_MORCEAUX morceau(x) à vérifier, $(en_go "$TAILLE_PAQUET") au total"
while IFS=$'\t' read -r nom taille sha; do
  chemin="$CACHE/$nom"
  if verifier_morceau "$chemin" "$taille" "$sha"; then
    msg "        [ok] $nom (déjà téléchargé)"
    continue
  fi
  if [ -f "$chemin" ]; then
    taille_actuelle=$(stat -f %z "$chemin" 2>/dev/null || printf '0')
    if [ "$taille_actuelle" -ge "$taille" ]; then
      rm -f "$chemin"
    fi
  fi
  msg "        téléchargement de $nom ($(en_go "$taille"))..."
  telecharger_brut "$BASE/$nom" "$chemin" || true
  if ! verifier_morceau "$chemin" "$taille" "$sha"; then
    rm -f "$chemin"
    telecharger_brut "$BASE/$nom" "$chemin" || true
    verifier_morceau "$chemin" "$taille" "$sha" \
      || erreur 4 "morceau abîmé ou téléchargement impossible : $nom.
       Vérifie ta connexion et relance la commande : les morceaux déjà
       vérifiés seront réutilisés."
  fi
  msg "        [ok] $nom"
done < "$LISTE"

# ================================================= 4. décompression et pose
etape "4/7 décompression et pose"
rm -rf "$NEUF"
mkdir -p "$NEUF"

# Le paquet est un .zip. Un seul morceau = le fichier est déjà le .zip ;
# plusieurs morceaux = on les recolle dans l'ordre de la fiche.
if [ "$NOMBRE_MORCEAUX" -eq 1 ]; then
  NOM_SEUL=$(awk -F'\t' 'NR==1 { print $1 }' "$LISTE")
  ZIP="$CACHE/$NOM_SEUL"
else
  ZIP="$CACHE/HermesRapide.zip"
  : > "$ZIP"
  while IFS=$'\t' read -r nom taille sha; do
    cat "$CACHE/$nom" >> "$ZIP"
  done < "$LISTE"
fi
# Un .zip commence par l'empreinte « PK » (50 4b). Contrôle rapide.
if [ "$(head -c 2 "$ZIP" | tr -d '\0')" != "PK" ]; then
  erreur 6 "le paquet téléchargé n'est pas une archive .zip (paquet abîmé ou mauvaise fiche)."
fi

msg "        décompression en cours (quelques minutes ; $(en_go "$TAILLE_INSTALLEE") une fois posée)…"
if [ "$OUTIL_DEZIP" = "ditto" ]; then
  ditto -x -k "$ZIP" "$NEUF" || erreur 6 "la décompression a échoué : le .zip est abîmé ou incomplet.
       Relance la commande : les morceaux déjà téléchargés seront réutilisés."
else
  unzip -q "$ZIP" -d "$NEUF" || erreur 6 "la décompression a échoué : le .zip est abîmé ou incomplet.
       Relance la commande : les morceaux déjà téléchargés seront réutilisés."
fi

# L'archive contient l'application « Hermes Agent <sha>.app ».
APPLI=$(find "$NEUF" -maxdepth 2 -type d -name '*.app' 2>/dev/null | head -n 1)
[ -n "$APPLI" ] || erreur 6 "paquet incomplet : aucune application « *.app » trouvée après décompression."

# Dernier contrôle juste avant l'échange : l'application ne doit pas avoir
# démarré pendant le téléchargement.
if command -v pgrep >/dev/null 2>&1 && pgrep -f "$DOSSIER/" >/dev/null 2>&1; then
  erreur 7 "Hermes rapide s'est ouvert pendant le téléchargement.
       Ferme-le, puis relance la commande."
fi

# Échange atomique : l'ancienne version est mise de côté, la nouvelle prend sa
# place (renommée en « Hermes Rapide.app » pour un chemin stable). Si quoi
# que ce soit échoue, l'ancienne version est remise.
rm -rf "$ANCIEN"
if [ -d "$DOSSIER" ]; then
  mv "$DOSSIER" "$ANCIEN"
fi
if ! mv "$APPLI" "$DOSSIER"; then
  if [ -d "$ANCIEN" ]; then
    mv "$ANCIEN" "$DOSSIER"
  fi
  erreur 1 "impossible de poser la nouvelle version dans $DOSSIER."
fi
msg "        [ok] application posée dans $DOSSIER"

# ============================================ 5. sécurité (quarantaine) et lanceur
etape "5/7 sécurité (quarantaine) et lanceur"

# Retrouver l'exécutable de l'application installée. On préfère l'exécutable
# annoncé par Info.plist (via plutil) ; sinon le premier fichier de
# Contents/MacOS.
EXECUTABLE=""
if command -v plutil >/dev/null 2>&1 && [ -f "$DOSSIER/Contents/Info.plist" ]; then
  NOM_EXECUTABLE=$(plutil -extract CFBundleExecutable raw "$DOSSIER/Contents/Info.plist" 2>/dev/null || true)
  if [ -n "$NOM_EXECUTABLE" ] && [ -f "$DOSSIER/Contents/MacOS/$NOM_EXECUTABLE" ]; then
    EXECUTABLE="$DOSSIER/Contents/MacOS/$NOM_EXECUTABLE"
  fi
fi
if [ -z "$EXECUTABLE" ]; then
  for candidat in "$DOSSIER/Contents/MacOS"/*; do
    if [ -f "$candidat" ]; then
      EXECUTABLE="$candidat"
      break
    fi
  done
fi
if [ -z "$EXECUTABLE" ] || [ ! -f "$EXECUTABLE" ]; then
  erreur 6 "aucun exécutable trouvé dans l'application installée : paquet incomplet."
fi
chmod +x "$EXECUTABLE" 2>/dev/null || true

# macOS marque les fichiers venus d'Internet avec l'attribut « com.apple.quarantine » ;
# Gatekeeper bloque alors les applications non signées. La commande curl | bash ne
# pose généralement pas cette marque, mais si le .zip a été téléchargé via un
# navigateur, oui. On l'enlève pour que le premier lancement ne soit pas bloqué.
# (Si Gatekeeper objecte quand même : clic droit sur l'application > Ouvrir.)
xattr -dr com.apple.quarantine "$DOSSIER" 2>/dev/null || true

# Lanceur de commande : ~/.local/bin/hermes-rapide (aucun droit admin requis).
# L'application elle-même se lance par double-clic sur « Hermes Rapide.app »
# dans ~/Applications.
DOSSIER_BIN="$HOME/.local/bin"
mkdir -p "$DOSSIER_BIN"
LANCEUR_COMMANDE="$DOSSIER_BIN/hermes-rapide"
{
  printf '#!/bin/bash\n'
  printf '# Lanceur Hermes rapide — créé par installer_mac.sh, ne pas modifier à la main.\n'
  if [ "$DONNEES" != "$HOME/.hermes" ]; then
    printf '# Les données ne sont pas au dossier habituel.\n'
    printf 'export HERMES_HOME=%q\n' "$DONNEES"
  fi
  printf 'exec %q "$@"\n' "$EXECUTABLE"
} > "$LANCEUR_COMMANDE"
chmod +x "$LANCEUR_COMMANDE"
msg "        [ok] commande : $LANCEUR_COMMANDE"
msg "        [ok] Finder  : $DOSSIER  (double-clic pour ouvrir)"

# ================================================= 6. réglages, skills, règles
etape "6/7 réglages, skills, règles"
# Le kit ne voyage pas dans le .zip. On le récupère :
#   1) d'un dossier local si HERMES_KIT_DIR est donné (test / clé USB) ;
#   2) sinon d'un asset séparé de la release : hermes-rapide-kit.tar.gz.
# S'il est introuvable, on continue sans (réglages par défaut au 1er lancement).
KIT=""
if [ -n "${HERMES_KIT_DIR:-}" ] && [ -d "${HERMES_KIT_DIR:-}" ]; then
  KIT="$HERMES_KIT_DIR"
  msg "        kit fourni par HERMES_KIT_DIR : $KIT"
else
  KIT_DIST="${HERMES_KIT_URL:-$BASE/hermes-rapide-kit.tar.gz}"
  KIT_CACHE="$CACHE/kit"
  mkdir -p "$KIT_CACHE"
  curl_opt=""
  [ "$SILENCIEUX" = "1" ] && curl_opt="--silent --show-error"
  # shellcheck disable=SC2086
  if curl --fail --location $curl_opt --output "$KIT_CACHE/kit.tar.gz" "$KIT_DIST" 2>/dev/null \
     && tar -xzf "$KIT_CACHE/kit.tar.gz" -C "$KIT_CACHE" 2>/dev/null; then
    if [ -d "$KIT_CACHE/kit" ]; then KIT="$KIT_CACHE/kit"; else KIT="$KIT_CACHE"; fi
    msg "        kit téléchargé depuis la release"
  else
    msg "        kit absent de la release : l'appli utilisera ses réglages par défaut"
  fi
fi

# Dossier des données : conversations et réglages. Jamais écrasé — on ajoute
# seulement ce qui manque.
mkdir -p "$DONNEES/skills" "$DONNEES/memories"
PREMIERE_INSTALLATION=0
if [ ! -f "$DONNEES/config.yaml" ]; then
  PREMIERE_INSTALLATION=1
fi

# --- Mise à jour du kit (réglages, skills, règles) ---------------------------
# Le kit livré dans le paquet est confronté au fichier déjà installé :
#  - absent                      -> posé
#  - identique au paquet         -> rien à faire
#  - non modifié par toi depuis  -> remplacé par la nouvelle version
#    la pose précédente (même empreinte que celle notée au manifeste)
#  - modifié par toi             -> GARDÉ, la nouvelle version est déposée
#    dans « mises_a_jour/ » pour que tu compares quand tu veux.
# Le manifeste est une liste « empreinte<TAB>chemin relatif » écrite après la pose.
MANIFESTE="$DONNEES/.kit-manifeste.txt"
MANIFESTE_TMP="$MANIFESTE.tmp"
: > "$MANIFESTE_TMP"
empreinte_sha() {   # empreinte SHA-256 d'un fichier (shasum sur macOS, sha256sum sur Linux)
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
ancienne_empreinte() {   # ce que nous avions posé la dernière fois pour ce chemin (vide si inconnu)
  [ -f "$MANIFESTE" ] && awk -F'\t' -v c="$1" '$2==c {print $1; exit}' "$MANIFESTE"
}
poser_kit() {   # $1 = fichier source, $2 = chemin relatif dans les données (barres obliques)
  local SRC="$1" REL="$2" CIBLE="$DONNEES/$2" NEUF ACT ANCIENNE FUSION
  NEUF=$(empreinte_sha "$SRC")
  if [ -e "$CIBLE" ]; then
    ACT=$(empreinte_sha "$CIBLE")
    if [ "$ACT" = "$NEUF" ]; then   # déjà à jour
      printf '%s\t%s\n' "$NEUF" "$REL" >> "$MANIFESTE_TMP"; return 0
    fi
    ANCIENNE=$(ancienne_empreinte "$REL")
    if [ -n "$ANCIENNE" ] && [ "$ACT" = "$ANCIENNE" ]; then   # intact depuis la pose précédente
      cp "$SRC" "$CIBLE"
      printf '%s\t%s\n' "$NEUF" "$REL" >> "$MANIFESTE_TMP"
      msg "        [maj] $REL"
    else   # l'utilisateur y a touché : on n'écrase pas, on dépose la nouvelle version à côté
      FUSION="$DONNEES/mises_a_jour/$REL"
      mkdir -p "$(dirname "$FUSION")"
      cp "$SRC" "$FUSION"
      msg "        [gardé] $REL (modifié par toi) — nouvelle version dans mises_a_jour/$REL"
    fi
  else   # pas encore là
    mkdir -p "$(dirname "$CIBLE")"
    cp "$SRC" "$CIBLE"
    printf '%s\t%s\n' "$NEUF" "$REL" >> "$MANIFESTE_TMP"
    msg "        [ok] $REL"
  fi
}
if [ -n "$KIT" ] && [ -f "$KIT/config.yaml" ]; then
  poser_kit "$KIT/config.yaml" "config.yaml"
fi
if [ -n "$KIT" ] && [ -d "$KIT/skills" ]; then
  while IFS= read -r FICHIER_KIT; do
    [ -n "$FICHIER_KIT" ] || continue
    poser_kit "$FICHIER_KIT" "${FICHIER_KIT#$KIT/}"   # ex. skills/x/SKILL.md
  done < <(find "$KIT/skills" -type f | sort)
fi
if [ -n "$KIT" ] && [ -d "$KIT/regles" ]; then
  for fichier_regles in USER.md MEMORY.md; do
    if [ -f "$KIT/regles/$fichier_regles" ]; then
      poser_kit "$KIT/regles/$fichier_regles" "memories/$fichier_regles"
    fi
  done
  # Règles de travail ajoutées à SOUL.md : première installation seulement.
  if [ "$PREMIERE_INSTALLATION" = "1" ] && [ -f "$KIT/regles/SOUL-regles.md" ] && [ -f "$DONNEES/SOUL.md" ]; then
    if ! grep -q "Règles de travail de l'utilisateur" "$DONNEES/SOUL.md" 2>/dev/null; then
      printf '\n' >> "$DONNEES/SOUL.md"
      cat "$KIT/regles/SOUL-regles.md" >> "$DONNEES/SOUL.md"
      msg "        [ok] règles de travail ajoutées à SOUL.md"
    fi
  fi
fi
# Écrire le manifeste : une ligne par fichier dont le contenu posé est bien celui livré.
if [ -n "$KIT" ]; then
  sort -t "$(printf '\t')" -k2 "$MANIFESTE_TMP" > "$MANIFESTE"
fi
rm -f "$MANIFESTE_TMP"

# ================================================== 7. tampon et résumé
etape "7/7 tampon et résumé"
TAG_RELEASE=$(trouver_tag)
MAJ_LE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
nettoyer_json() { sed 's/["\\]//g'; }
COMMIT_JSON=$(printf '%s' "$COMMIT" | nettoyer_json)
DATE_JSON=$(printf '%s' "$DATE_FICHE" | nettoyer_json)
TAG_JSON=$(printf '%s' "$TAG_RELEASE" | nettoyer_json)
printf '{"commit": "%s", "date": "%s", "tag": "%s", "maj_le": "%s"}\n' \
  "$COMMIT_JSON" "$DATE_JSON" "$TAG_JSON" "$MAJ_LE" > "$DONNEES/install-stamp.json"
msg "        [ok] tampon écrit : $DONNEES/install-stamp.json"

# Ménage : tout a marché, l'ancienne version et le téléchargement ne servent plus.
rm -rf "$NEUF" "$ANCIEN" "$CACHE"

if [ "$SILENCIEUX" = "1" ]; then
  exit 0
fi

msg ""
if [ "$TAG_RELEASE" != "inconnu" ]; then
  msg "Hermes rapide est installé — version $TAG_RELEASE (commit $COMMIT_JSON)."
else
  msg "Hermes rapide est installé (commit $COMMIT_JSON)."
fi
msg "  appli     : $DOSSIER  (double-clic dans le Finder pour l'ouvrir)"
msg "  données  : $DONNEES  (conversations et réglages : jamais touchés par les mises à jour)"
msg "  commande : $LANCEUR_COMMANDE"

# ~/.local/bin n'est pas dans le PATH d'un Terminal flambant neuf sur macOS :
CHEMIN_BIN=":$HOME/.local/bin:"
case ":$PATH:" in
  *"$CHEMIN_BIN"*)
    ;;
  *)
    msg ""
    msg "  NB : le dossier $DOSSIER_BIN n'est pas dans ton PATH."
    msg "  Pour utiliser la commande « hermes-rapide » dans Terminal, ajoute cette"
    msg "  ligne au fichier ~/.zshrc, puis ferme et rouvre Terminal :"
    msg "    export PATH=\"\$HOME/.local/bin:\$PATH\""
    ;;
esac
msg ""
msg "  Premier lancement : l'application n'est pas signée par Apple. Si macOS la"
msg "  bloque, clic droit sur « Hermes Rapide » dans le Finder > Ouvrir > Ouvrir."
# --- 8. Veilleur (facultatif — ne casse jamais l'installation) ----------------
# Active les mises à jour automatiques quotidiennes via un LaunchAgent launchd.
# NE CASSE JAMAIS l'installation : le bloc tourne avec set +e et chaque étape est
# optionnelle. Opt-out : --sans-veilleur ou HERMES_SANS_VEILLEUR=1. (En mode
# silencieux, le script est déjà sorti plus haut : le veilleur n'est pas re-créé.)
if [ "$SANS_VEILLEUR" != 1 ]; then
(
  set +e
  set +u
  trap - ERR 2>/dev/null
  VEILLEUR_BIN="$HOME/.local/bin/veilleur_mac.sh"
  PLIST="$HOME/Library/LaunchAgents/fr.ealemun.hermes-rapide.veilleur.plist"
  LABEL="fr.ealemun.hermes-rapide.veilleur"
  msg "        Veilleur : activation des mises à jour automatiques…"
  if curl -fsS --connect-timeout 15 --max-time 120 -o "$VEILLEUR_BIN" "$BASE/veilleur_mac.sh"; then
    chmod +x "$VEILLEUR_BIN"
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/hermes-rapide"
    # LaunchAgent écrit directement avec ton chemin personnel (équivalent à
    # remplacer « __HOME__ » du modèle) : launchd n'interprète ni ~ ni variables.
    cat > "$PLIST" <<PLIST_FILE
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$VEILLEUR_BIN</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key><integer>9</integer>
    <key>Minute</key><integer>15</integer>
  </dict>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/hermes-rapide/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/hermes-rapide/launchd.err.log</string>
  <key>RunAtLoad</key><false/>
  <key>ProcessType</key><string>Background</string>
  <key>Nice</key><integer>10</integer>
</dict>
</plist>
PLIST_FILE
    # Chargement idempotent : on décharge si déjà chargé, puis on (ré)active.
    # Toute erreur est tolérée : l'installation ne doit jamais échouer pour ça.
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1
    launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 \
      || launchctl load -w "$PLIST" >/dev/null 2>&1
    msg "        [ok] Veilleur : LaunchAgent activé (tous les jours à 09:15)"
  else
    msg "        Veilleur : script non téléchargeable (installation poursuivie sans mises à jour auto)"
  fi
  exit 0
)
fi

exit 0
