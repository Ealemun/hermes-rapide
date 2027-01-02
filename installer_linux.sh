#!/usr/bin/env bash
# =============================================================================
# installer_linux.sh — installe « Hermes rapide » sur Linux en une commande
# -----------------------------------------------------------------------------
# La ligne à coller dans un terminal :
#   curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/installer_linux.sh | bash
#
# Paquet : un AppImage non signé (x86_64). On le déplie UNE FOIS à l'installation
# avec « --appimage-extract » : ainsi l'appli n'a PAS besoin de libfuse2 (qui
# n'existe plus par défaut sur Ubuntu 24.04) et le lanceur pointe « AppRun »,
# pas l'AppImage.
#
# Ce que fait ce script, dans l'ordre :
#   1. vérifie Linux 64 bits, les outils, et la place disque ;
#   2. télécharge la fiche + le(s) morceau(x) depuis les « releases » publiques ;
#   3. contrôle chaque morceau (taille + empreinte), recolle l'AppImage s'il y a
#      plusieurs morceaux, puis l'extrait avec un échange atomique : en cas de
#      coupure, l'ancienne version reste intacte ;
#   4. pose les réglages et les skills SEULEMENT s'il n'y en a pas déjà ;
#   5. crée le lanceur « hermes-rapide » dans ~/.local/bin ;
#   6. écrit l'estampille d'installation (contrat avec le veilleur de mises
#      à jour) et fait le ménage.
#
# Le kit (config.yaml, regles/, skills/) ne voyage PAS dans l'AppImage : il est
# récupéré depuis un asset séparé de la release, « hermes-rapide-kit.tar.gz ».
# S'il est absent, l'installation continue quand même (l'appli créera ses
# réglages par défaut au premier lancement).
#
# Le relancer sert à mettre à jour : les conversations et les réglages sont
# gardés. Aucun droit administrateur nécessaire : tout se passe dans ton
# dossier personnel (~).
#
# Codes de retour : 0 succès ; 1 système/outils incompatibles ; 2 réseau ou
# téléchargement impossible ; 3 morceau abîmé (empreinte fausse) ; 4 place
# insuffisante ; 5 l'appli tourne encore ; 6 paquet ou fiche invalide ;
# 7 extraction, échange ou estampille impossible.
#
# ---- Surcharges pour tests (documentées ici, voir aussi leveilleur) --------
#   HERMES_BASE_URL  remplace https://github.com/<dépôt>/releases/latest/download
#                    par une autre base (ex. http://127.0.0.1:8000 pour un
#                    serveur local de test).
#   HERMES_FICHE     nom du fichier fiche (défaut : hermes-rapide-linux-x64.json).
#   HERMES_DEPOT     dépôt GitHub public (défaut : Ealemun/hermes-rapide).
#   HERMES_KIT_URL   adresse du kit (défaut : <HERMES_BASE_URL>/hermes-rapide-kit.tar.gz).
#   HERMES_KIT_DIR   dossier kit local (prioritaire sur HERMES_KIT_URL ; test/USB).
#   HERMES_MAJ=1     ou option --silencieux : mode non interactif pour le
#                    veilleur quotidien (aucune question, sortie minimale,
#                    codes de retour propres).
#   HERMES_HOME      dossier de données (défaut : ~/.hermes). ATTENTION : sans
#                    cette variable, ce sont les vraies données d'Hermes qui
#                    sont utilisées (c'est le comportement voulu en réel).
#   HERMES_INSTALL   dossier d'installation (défaut : ~/.local/opt/hermes-rapide).
#   HERMES_BIN_DIR   dossier du lanceur     (défaut : ~/.local/bin).
# =============================================================================
set -euo pipefail

DEBUT=$SECONDS
DEPOT="${HERMES_DEPOT:-Ealemun/hermes-rapide}"
FICHE="${HERMES_FICHE:-hermes-rapide-linux-x64.json}"
BASE_URL="${HERMES_BASE_URL:-https://github.com/$DEPOT/releases/latest/download}"
INSTALL="${HERMES_INSTALL:-$HOME/.local/opt/hermes-rapide}"
DONNEES="${HERMES_HOME:-$HOME/.hermes}"
BIN_DIR="${HERMES_BIN_DIR:-$HOME/.local/bin}"
LANCEUR="$BIN_DIR/hermes-rapide"
NOUVEAU="$INSTALL.nouveau"
ANCIEN="$INSTALL.ancien"
CACHE="$INSTALL.telechargement"

# Mode silencieux : --silencieux ou HERMES_MAJ=1 (veilleur de mises à jour).
SILENCIEUX=0
[ "${HERMES_MAJ:-0}" = "1" ] && SILENCIEUX=1
# Opt-out du veilleur : --sans-veilleur ou HERMES_SANS_VEILLEUR=1.
SANS_VEILLEUR=0
[ "${HERMES_SANS_VEILLEUR:-0}" = "1" ] && SANS_VEILLEUR=1
for ARG in "$@"; do
  case "$ARG" in
    --silencieux|--quiet|-q) SILENCIEUX=1 ;;
    --sans-veilleur) SANS_VEILLEUR=1 ;;
    *) echo "Option inconnue : $ARG" >&2; exit 1 ;;
  esac
done
# En mode silencieux, on efface aussi la barre de progression de curl :
# le veilleur n'a que les codes de retour et les erreurs qui comptent.
CURL_OPT=()
if [ "$SILENCIEUX" = 1 ]; then CURL_OPT+=(-sS); fi

# ---------------------------------------------------------------- utilitaires
elle() { # titre d'étape, horodaté comme la version Windows
  [ "$SILENCIEUX" = 1 ] && return 0
  local e=$((SECONDS - DEBUT))
  echo "[$((e / 60))m$((e % 60))s] $*"
}
info() { [ "$SILENCIEUX" = 1 ] && return 0 || echo "        $*"; }
err()  { # err <code> <message clair en français>
  echo "Erreur : $2" >&2
  exit "$1"
}
octets_humains() {
  awk -v o="$1" 'BEGIN { if (o >= 1073741824) printf "%.1f Go", o / 1073741824
                         else                printf "%.0f Mo", o / 1048576 }'
}

# Lecture de la fiche JSON : « jq » si disponible, sinon « python3 ».
if command -v jq >/dev/null 2>&1; then PARSER=jq
elif command -v python3 >/dev/null 2>&1; then PARSER=python3
else
  echo "Erreur : il faut « jq » ou « python3 » pour lire la fiche de l'appli." >&2
  exit 1
fi
fiche_champ() { # <fichier> <clé> → valeur (chaîne vide si absente)
  case "$PARSER" in
    jq) jq -r --arg c "$2" '.[$c] // empty' "$1" ;;
    python3) python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$1" "$2" ;;
  esac
}
fiche_morceaux() { # <fichier> → une ligne par morceau : « nom taille sha256 »
  case "$PARSER" in
    jq) jq -r '.morceaux[] | "\(.nom) \(.taille) \(.sha256)"' "$1" ;;
    python3) python3 -c 'import json,sys
for m in json.load(open(sys.argv[1])).get("morceaux", []):
    print(m["nom"], m["taille"], m["sha256"])' "$1" ;;
  esac
}
# Nettoie une valeur de fiche avant de la mettre dans un JSON produit.
sans_guillemets() { printf '%s' "$1" | tr -d '"\\'; }
# Un AppImage est un exécutable ELF (magic « 7f 45 4c 46 »).
est_elf() { [ "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }

# ------------------------------------------------------------- 1. contrôles
elle "1/6 contrôles"
[ "$(uname -s)" = "Linux" ] || err 1 "Ce script est prévu pour Linux."
case "$(uname -m)" in
  x86_64|amd64) : ;;
  *) err 1 "« Hermes rapide » n'existe qu'en 64 bits (ici : $(uname -m))." ;;
esac
for OUTIL in curl tar sha256sum awk od; do
  command -v "$OUTIL" >/dev/null 2>&1 || err 1 "Outil manquant : $OUTIL (installe-le avec ton gestionnaire de paquets)."
done
if [ -e "$INSTALL" ] && [ ! -d "$INSTALL" ]; then
  err 1 "$INSTALL existe mais ce n'est pas un dossier : libère ce chemin."
fi
# On ne remplace un dossier existant que si c'est bien une ancienne installation.
if [ -d "$INSTALL" ] && [ -n "$(ls -A "$INSTALL" 2>/dev/null)" ]; then
  MARQUEUR=non
  [ -f "$INSTALL/.hermes-rapide-install" ] && MARQUEUR=oui
  if [ "$MARQUEUR" = non ] \
     && [ -z "$(find "$INSTALL" -maxdepth 1 -name 'AppRun' -print -quit 2>/dev/null || true)" ]; then
    err 1 "Le dossier $INSTALL contient autre chose qu'Hermes rapide : choisis un autre emplacement."
  fi
fi
mkdir -p "$DONNEES" "$(dirname "$INSTALL")"
info "appli   : $INSTALL"
info "données : $DONNEES"

# --------------------------------------------------------- 2. téléchargement
elle "2/6 paquet"
mkdir -p "$CACHE"
FICHE_LOCALE="$CACHE/$FICHE"
curl -fsSL --retry 3 -o "$FICHE_LOCALE" "$BASE_URL/$FICHE" \
  || err 2 "Impossible de télécharger la fiche ($BASE_URL/$FICHE). Vérifie ta connexion — ou la première release Linux n'est pas encore publiée."

COMMIT="$(sans_guillemets "$(fiche_champ "$FICHE_LOCALE" commit)")"        || err 6 "Fiche illisible."
DATE_FICHE="$(sans_guillemets "$(fiche_champ "$FICHE_LOCALE" date)")"      || err 6 "Fiche illisible."
TAG="$(sans_guillemets "$(fiche_champ "$FICHE_LOCALE" tag)")"
TAILLE_INSTALLEE="$(fiche_champ "$FICHE_LOCALE" taille_installee)"
TAILLE_PAQUET="$(fiche_champ "$FICHE_LOCALE" taille_paquet)"
[ -n "$COMMIT" ] || err 6 "Fiche sans commit : ce n'est pas une fiche Hermes rapide valide."
for NOMBRE in "$TAILLE_INSTALLEE" "$TAILLE_PAQUET"; do
  [[ "$NOMBRE" =~ ^[0-9]+$ ]] || err 6 "Fiche avec des tailles invalides : pas une fiche Hermes rapide."
done

MORCEAUX=()
while read -r NOM_M TAILLE_M SHA_M; do
  [ -n "$NOM_M" ] || continue
  [[ "$SHA_M" =~ ^[0-9a-fA-F]{64}$ ]] || err 6 "Fiche avec une empreinte invalide pour $NOM_M."
  [[ "$TAILLE_M" =~ ^[0-9]+$ ]]       || err 6 "Fiche avec une taille invalide pour $NOM_M."
  MORCEAUX+=("$NOM_M|$TAILLE_M|$SHA_M")
done < <(fiche_morceaux "$FICHE_LOCALE")
[ "${#MORCEAUX[@]}" -gt 0 ] || err 6 "Fiche sans aucun morceau : paquet incomplet ?"

# Place nécessaire : l'AppImage téléchargé, l'appli extraite, l'ancienne version
# (si mise à jour, elle cohabite le temps de l'échange), plus 1 Go de marge.
LIBRE_OCTETS=$(( $(df -Pk "$HOME" | awk 'NR==2 {print $4}') * 1024 ))
BESOIN_OCTETS=$(( TAILLE_PAQUET + TAILLE_INSTALLEE + 1073741824 ))
if [ -d "$INSTALL" ]; then
  ANCIENNE_KO=$(du -sk "$INSTALL" 2>/dev/null | awk '{print $1}')
  [ -n "$ANCIENNE_KO" ] && BESOIN_OCTETS=$(( BESOIN_OCTETS + ANCIENNE_KO * 1024 ))
fi
if [ "$LIBRE_OCTETS" -lt "$BESOIN_OCTETS" ]; then
  err 4 "Place insuffisante : il faut $(octets_humains "$BESOIN_OCTETS") libres sur le disque de ton dossier personnel, il n'y en a que $(octets_humains "$LIBRE_OCTETS")."
fi
info "besoin : $(octets_humains "$BESOIN_OCTETS") (AppImage + appli extraite + marge)"

telecharger_morceau() { # <nom> <taille> <sha256>
  local nom="$1" taille="$2" sha="$3" cible="$CACHE/$1" lu code=0
  # Déjà téléchargeable et valide ? On ne retélécharge pas ; relancer = reprendre.
  if [ -f "$cible" ] && [ "$(wc -c < "$cible")" = "$taille" ] \
     && [ "$(sha256sum "$cible" | cut -d' ' -f1)" = "$sha" ]; then
    info "[ok] $nom (déjà là et valide)"
    return 0
  fi
  if [ -f "$cible" ]; then
    lu=$(wc -c < "$cible")
    if [ "$lu" -ge "$taille" ]; then
      rm -f "$cible"          # mauvaise taille ou fichier abîmé : on reprend de zéro
    else
      info "reprise de $nom (déjà $(octets_humains "$lu") sur $(octets_humains "$taille"))"
    fi
  fi
  info "téléchargement de $nom ($(octets_humains "$taille"))"
  # « -C - » reprend un téléchargement coupé ; « --retry » encaisse les coupures.
  curl "${CURL_OPT[@]}" -fL --retry 3 --retry-delay 2 -C - -o "$cible" "$BASE_URL/$nom" || code=$?
  if [ "$code" != 0 ] && [ -f "$cible" ]; then
    rm -f "$cible"; code=0    # reprise refusée par le serveur : on repart de zéro
    curl "${CURL_OPT[@]}" -fL --retry 3 -o "$cible" "$BASE_URL/$nom" || code=$?
  fi
  [ "$code" = 0 ] || err 2 "Téléchargement impossible : $nom. Relance la commande : la reprise reprendra où elle s'était arrêtée."
  # Contrôle du morceau : taille ET empreinte, comme sur la fiche.
  [ "$(wc -c < "$cible")" = "$taille" ] || err 3 "Morceau $nom : taille inattendue après téléchargement. Relance la commande."
  if [ "$(sha256sum "$cible" | cut -d' ' -f1)" != "$sha" ]; then
    rm -f "$cible"
    err 3 "Morceau $nom : son empreinte ne correspond pas à la fiche (fichier abîmé, ou fiche mensongère). Le fichier fautif a été supprimé — relance la commande."
  fi
  info "[ok] $nom"
}
for ENTREE in "${MORCEAUX[@]}"; do
  IFS='|' read -r NOM_M TAILLE_M SHA_M <<< "$ENTREE"
  telecharger_morceau "$NOM_M" "$TAILLE_M" "$SHA_M"
done

# --------------------------------------------------------- 3. extraction
elle "3/6 extraction de l'AppImage"
rm -rf "$NOUVEAU" "$ANCIEN"
mkdir -p "$NOUVEAU"

# Le paquet est un AppImage. Un seul morceau = le fichier est déjà l'AppImage ;
# plusieurs morceaux = on les recolle dans l'ordre de la fiche.
NOMBRE_MORCEAUX=${#MORCEAUX[@]}
if [ "$NOMBRE_MORCEAUX" -eq 1 ]; then
  IFS='|' read -r NOM_SEUL _ _ <<< "${MORCEAUX[0]}"
  APPIMAGE="$CACHE/$NOM_SEUL"
else
  APPIMAGE="$CACHE/HermesRapide.AppImage"
  : > "$APPIMAGE"
  for ENTREE in "${MORCEAUX[@]}"; do
    IFS='|' read -r NOM_M _ _ <<< "$ENTREE"
    cat "$CACHE/$NOM_M" >> "$APPIMAGE"
  done
fi
chmod +x "$APPIMAGE"
est_elf "$APPIMAGE" || err 6 "Le paquet téléchargé n'est pas un AppImage (ce n'est pas un exécutable ELF). Paquet invalide."

# Extraction SANS libfuse2 : « --appimage-extract » déplie le squashfs dans un
# dossier « squashfs-root » devant nous. Rien n'est monté, aucun FUSE requis.
info "extraction en cours (quelques minutes ; $(octets_humains "$TAILLE_INSTALLEE") une fois posée)…"
( cd "$NOUVEAU" && "$APPIMAGE" --appimage-extract > /dev/null ) \
  || err 6 "L'extraction de l'AppImage a échoué : paquet abîmé ou incompatible. Relance la commande."

DEPAQUETEE="$NOUVEAU/squashfs-root"
[ -d "$DEPAQUETEE" ] || err 6 "Extraction échouée : dossier « squashfs-root » introuvable."
[ -x "$DEPAQUETEE/AppRun" ] || err 6 "Extraction incomplète : « AppRun » introuvable ou non exécutable."
info "extraction OK (AppRun présent)"

# Mise à jour : le moteur d'Hermes continue de tourner fenêtre fermée. On
# détecte les processus lancés depuis le dossier d'installation (pgrep -f sur
# le chemin, puis vérification que argv[0] est bien Dedans l'installation) ;
# on tente de l'arrêter proprement via l'AppRun (jamais de suppression forcée).
if command -v pgrep >/dev/null 2>&1; then
  # Échappe les caractères spéciaux du chemin pour l'expression régulière de pgrep.
  MOTIF=$(printf '%s' "$INSTALL/" | sed 's/[][\\.^$*]/\\&/g')
  tournants() {
    local p argv0
    for p in $(pgrep -f "$MOTIF" 2>/dev/null || true); do
      [ "$p" = "$$" ] && continue
      [ "$p" = "$PPID" ] && continue
      # argv[0] doit être un fichier DANS le dossier d'installation : évite
      # les faux positifs (un shell de test qui aurait le chemin en argument).
      argv0=$(tr '\0' '\n' < "/proc/$p/cmdline" 2>/dev/null | head -n 1) || continue
      case "$argv0" in
        "$INSTALL"/*) printf '%s\n' "$p" ;;
      esac
    done
  }
  if [ -n "$(tournants)" ]; then
    ANCIEN_APPRUN=""
    [ -x "$INSTALL/AppRun" ] && ANCIEN_APPRUN="$INSTALL/AppRun"
    if [ -n "$ANCIEN_APPRUN" ] && command -v timeout >/dev/null 2>&1; then
      info "Hermes rapide tourne encore : tentative d'arrêt propre…"
      timeout 15 "$ANCIEN_APPRUN" gateway stop </dev/null >/dev/null 2>&1 || true
      for _ in $(seq 1 20); do
        [ -z "$(tournants)" ] && break
        sleep 1
      done
    fi
    if [ -z "$(tournants)" ]; then
      [ -n "$ANCIEN_APPRUN" ] && info "moteur arrêté proprement"
    else
      err 5 "Hermes rapide est ouvert : ferme la fenêtre « Hermes rapide », puis relance cette commande."
    fi
  fi
fi

# Échange atomique : ancien → .ancien, nouveau → final. En cas d'échec, on
# remet l'ancienne version en place.
if [ -d "$INSTALL" ]; then mv "$INSTALL" "$ANCIEN"; fi
if ! mv "$DEPAQUETEE" "$INSTALL"; then
  [ -d "$ANCIEN" ] && mv "$ANCIEN" "$INSTALL"
  err 7 "L'échange des dossiers a échoué ; l'ancienne version a été restaurée."
fi
touch "$INSTALL/.hermes-rapide-install"
info "nouvelle version en place"

# --------------------------------------------------- 4. réglages et skills
elle "4/6 réglages et skills"
# Le kit ne voyage pas dans l'AppImage. On le récupère :
#   1) d'un dossier local si HERMES_KIT_DIR est donné (test / clé USB) ;
#   2) sinon d'un asset séparé de la release : hermes-rapide-kit.tar.gz.
# S'il est introuvable, on continue sans : l'appli créera ses réglages par
# défaut au premier lancement (rien n'est écrasé dans tous les cas).
KIT=""
if [ -n "${HERMES_KIT_DIR:-}" ] && [ -d "${HERMES_KIT_DIR:-}" ]; then
  KIT="$HERMES_KIT_DIR"
  info "kit fourni par HERMES_KIT_DIR : $KIT"
else
  KIT_DIST="${HERMES_KIT_URL:-$BASE_URL/hermes-rapide-kit.tar.gz}"
  KIT_CACHE="$CACHE/kit"
  mkdir -p "$KIT_CACHE"
  if curl "${CURL_OPT[@]}" -fsSL --retry 2 -o "$KIT_CACHE/kit.tar.gz" "$KIT_DIST" 2>/dev/null \
     && tar -xzf "$KIT_CACHE/kit.tar.gz" -C "$KIT_CACHE" 2>/dev/null; then
    if [ -d "$KIT_CACHE/kit" ]; then KIT="$KIT_CACHE/kit"; else KIT="$KIT_CACHE"; fi
    info "kit téléchargé depuis la release"
  else
    info "kit absent de la release : l'appli utilisera ses réglages par défaut"
  fi
fi
mkdir -p "$DONNEES/skills" "$DONNEES/regles"
PREMIERE=non
[ ! -f "$DONNEES/config.yaml" ] && PREMIERE=oui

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
empreinte_sha() {   # empreinte SHA-256 d'un fichier (sha256sum sur Linux, shasum sur macOS)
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
      info "[maj] $REL"
    else   # l'utilisateur y a touché : on n'écrase pas, on dépose la nouvelle version à côté
      FUSION="$DONNEES/mises_a_jour/$REL"
      mkdir -p "$(dirname "$FUSION")"
      cp "$SRC" "$FUSION"
      info "[gardé] $REL (modifié par toi) — nouvelle version dans mises_a_jour/$REL"
    fi
  else   # pas encore là
    mkdir -p "$(dirname "$CIBLE")"
    cp "$SRC" "$CIBLE"
    printf '%s\t%s\n' "$NEUF" "$REL" >> "$MANIFESTE_TMP"
    info "[ok] $REL"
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
  while IFS= read -r FICHIER_KIT; do
    [ -n "$FICHIER_KIT" ] || continue
    poser_kit "$FICHIER_KIT" "regles/${FICHIER_KIT##*/}"
  done < <(find "$KIT/regles" -type f | sort)
fi
# Écrire le manifeste : une ligne par fichier dont le contenu posé est bien celui livré.
if [ -n "$KIT" ]; then
  sort -t "$(printf '\t')" -k2 "$MANIFESTE_TMP" > "$MANIFESTE"
fi
rm -f "$MANIFESTE_TMP"

# ------------------------------------------------------------- 5. lanceur
elle "5/6 lanceur"
mkdir -p "$BIN_DIR"
cat > "$LANCEUR" <<LANCEUR
#!/usr/bin/env bash
# Lanceur « Hermes rapide » — créé par installer_linux.sh, ne pas éditer.
# On passe par « AppRun » (extrait de l'AppImage) : il prépare l'environnement
# (bibliothèques, schémas GSettings) puis lance l'application.
exec "$INSTALL/AppRun" "\$@"
LANCEUR
chmod +x "$LANCEUR"
info "lanceur : $LANCEUR"
# PATH : on n'écrit pas dans le shell en silence. Seulement si ~/.profile
# existe déjà et ne mentionne pas ~/.local/bin, on y ajoute le bloc habituel ;
# sinon on se contente d'un message.
if [ "$BIN_DIR" = "$HOME/.local/bin" ]; then
  if printf '%s' "$PATH" | tr ':' '\n' | grep -qx -- "$BIN_DIR"; then
    info "PATH : ~/.local/bin déjà dans ton PATH"
  elif [ -f "$HOME/.profile" ] && grep -q '\.local/bin' "$HOME/.profile"; then
    info "~/.profile mentionne déjà ~/.local/bin : ouvre un nouveau terminal."
  elif [ -f "$HOME/.profile" ]; then
    {
      echo ""
      echo "# Ajouté par installer_linux.sh (Hermes rapide) :"
      echo 'if [ -d "$HOME/.local/bin" ] ; then'
      echo '    PATH="$HOME/.local/bin:$PATH"'
      echo "fi"
    } >> "$HOME/.profile"
    info "j'ai ajouté ~/.local/bin à ton PATH dans ~/.profile (nouveau terminal nécessaire)."
  else
    info "pour taper « hermes-rapide » de partout : ajoute ~/.local/bin à ton PATH, ou ouvre un nouveau terminal."
  fi
fi

# ------------------------------------------------- 6. estampille et ménage
elle "6/6 fin d'installation"
# install-stamp.json : le contrat avec le veilleur de mises à jour.
# « tag » n'existe pas dans la fiche : on le reporte tel quel (null si absent).
TAG_JSON=null
[ -n "$TAG" ] && TAG_JSON="\"$TAG\""
ESTAMPS="$DONNEES/install-stamp.json.tmp"
cat > "$ESTAMPS" <<STAMP
{
  "commit": "$COMMIT",
  "date": "$DATE_FICHE",
  "tag": $TAG_JSON,
  "maj_le": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
STAMP
mv "$ESTAMPS" "$DONNEES/install-stamp.json" || err 7 "Impossible d'écrire install-stamp.json dans $DONNEES."
# Ménage : tout a marché, l'ancienne version et les morceaux ne servent plus.
rm -rf "$NOUVEAU" "$ANCIEN" "$CACHE"
info "ménage terminé"

if [ "$SILENCIEUX" = 0 ]; then
  echo ""
  echo "Hermes rapide est installé (release du $DATE_FICHE, commit ${COMMIT:0:7})."
  echo "Tape « hermes-rapide » dans un terminal pour l'ouvrir."
fi
# ------------------------------------------------- 7. Veilleur (facultatif)
# Active les mises à jour automatiques quotidiennes. NE CASSE JAMAIS l'installation :
# le bloc tourne avec set +e et chaque étape est optionnelle (réseau, systemd,
# cron peuvent manquer). Opt-out : --sans-veilleur ou HERMES_SANS_VEILLEUR=1.
# Sauté en mode silencieux (HERMES_MAJ=1) : le veilleur tourne déjà, on ne le
# ré-enregistre pas.
if [ "$SANS_VEILLEUR" != 1 ] && [ "$SILENCIEUX" != 1 ]; then
(
  set +e
  set +u
  trap - ERR 2>/dev/null
  VEILLEUR_BIN="$BIN_DIR/veilleur_hermes.sh"
  UNIT_DIR="$HOME/.config/systemd/user"
  info "Veilleur : activation des mises à jour automatiques…"
  # Le script veilleur est téléchargé depuis la release ; s'il est introuvable,
  # on continue sans (l'installation reste un succès).
  if curl "${CURL_OPT[@]}" -fsSL --retry 2 -o "$VEILLEUR_BIN" "$BASE_URL/veilleur_hermes.sh"; then
    chmod +x "$VEILLEUR_BIN"
    # systemd --user si le bus utilisateur répond, sinon repli cron (idempotent).
    if systemctl --user daemon-reload >/dev/null 2>&1; then
      mkdir -p "$UNIT_DIR"
      cat > "$UNIT_DIR/hermes-veilleur.service" <<UNIT_SERVICE
[Unit]
Description=Veilleur de mise à jour quotidien de « Hermes rapide »
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$VEILLEUR_BIN
# Une mise à jour télécharge ~1 Go et décompresse ~3,5 Go : le délai par défaut
# (90 s) tuerait l'installeur en plein téléchargement.
TimeoutStartSec=4h
Nice=10
IOSchedulingClass=idle

[Install]
WantedBy=default.target
UNIT_SERVICE
      cat > "$UNIT_DIR/hermes-veilleur.timer" <<UNIT_TIMER
[Unit]
Description=Déclenche le veilleur « Hermes rapide » une fois par jour

[Timer]
# Tous les jours à 09:15 (heure locale), avec un délai aléatoire jusqu'à 45 min.
OnCalendar=*-*-* 09:15:00
RandomizedDelaySec=2700
# Si le PC était éteint à l'heure prévue, le timer rattrape le lancement au réveil.
Persistent=true
Unit=hermes-veilleur.service

[Install]
WantedBy=timers.target
UNIT_TIMER
      systemctl --user daemon-reload
      if systemctl --user enable --now hermes-veilleur.timer >/dev/null 2>&1; then
        info "[ok] Veilleur : timer systemd activé (tous les jours à 09:15)"
      else
        info "Veilleur : systemd présent mais timer non activé (systemctl --user status hermes-veilleur.timer)"
      fi
    else
      # Pas de systemd --user (WSL1, conteneur…) : repli cron, sans doublon.
      CRON_DIR="$HOME/.local/state/hermes-rapide"
      mkdir -p "$CRON_DIR"
      CRON_LINE="15 9 * * * $VEILLEUR_BIN >> $CRON_DIR/cron.log 2>&1"
      if command -v crontab >/dev/null 2>&1; then
        if crontab -l 2>/dev/null | grep -Fq -- "$VEILLEUR_BIN"; then
          info "Veilleur : ligne cron déjà présente (rien ajouté)"
        else
          { crontab -l 2>/dev/null; echo "$CRON_LINE"; } | crontab - 2>/dev/null \
            && info "[ok] Veilleur : ligne cron ajoutée (tous les jours à 09:15)" \
            || info "Veilleur : crontab non écrite (installation poursuivie sans mises à jour auto)"
        fi
      else
        info "Veilleur : ni systemd ni cron disponible (installation poursuivie sans mises à jour auto)"
      fi
    fi
  else
    info "Veilleur : script non téléchargeable (installation poursuivie sans mises à jour auto)"
  fi
  exit 0
)
fi

exit 0
