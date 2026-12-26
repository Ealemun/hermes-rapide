#!/usr/bin/env bash
# =============================================================================
# veilleur_hermes.sh — veilleur de mise à jour quotidien de « Hermes rapide »
# -----------------------------------------------------------------------------
# Une fois par jour (systemd --user timer, ou cron en repli) :
#   1. lit le commit installé       (install-stamp.json dans HERMES_HOME) ;
#   2. lit le commit publié         (fiche JSON de la dernière release) ;
#   3. si différents : vérifie la place disque et que l'appli ne tourne pas,
#      puis relance l'installeur en mode silencieux (HERMES_MAJ=1), qui
#      télécharge, vérifie les sha256, bascule l'appli et conserve les données.
#
# Codes de retour :
#   0   rien à faire (déjà à jour / aucune installation) OU mise à jour réussie
#   2   un autre veilleur tourne déjà (verrou)
#   3   l'appli tourne : mise à jour reportée à demain
#   4   place disque insuffisante
#   5   fiche JSON introuvable ou illisible
#   10  l'installeur a échoué
#   1   erreur inattendue
#
# Variables d'environnement (surcharges — surtout pour les tests) :
#   HERMES_HOME                dossier de données (défaut : $HOME/.hermes)
#   HERMES_BASE_URL            base des téléchargements (défaut : la release
#                              latest publique sur GitHub)
#   HERMES_INSTALLER           installeur local à lancer à la place de
#                              installer_linux.sh téléchargé (défaut : vide)
#   HERMES_FICHE_NOM           nom de la fiche (défaut :
#                              hermes-rapide-linux-x64.json)
#   HERMES_VEILLEUR_LOG_DIR    dossier du journal (défaut :
#                              ~/.local/state/hermes-rapide)
#   HERMES_VEILLEUR_PGREP      motifs « appli en cours » pour pgrep -f (ERE,
#                              défaut : hermes-rapide|Hermes Agent)
# =============================================================================
set -u

HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
HERMES_BASE_URL="${HERMES_BASE_URL:-https://github.com/Ealemun/hermes-rapide/releases/latest/download}"
HERMES_FICHE_NOM="${HERMES_FICHE_NOM:-hermes-rapide-linux-x64.json}"
HERMES_INSTALLER="${HERMES_INSTALLER:-}"
LOG_DIR="${HERMES_VEILLEUR_LOG_DIR:-$HOME/.local/state/hermes-rapide}"
LOG_FILE="$LOG_DIR/veilleur.log"
LOCK_DIR="$LOG_DIR/veilleur.lock"
PGREP_MOTIFS="${HERMES_VEILLEUR_PGREP:-hermes-rapide|Hermes Agent}"
MARGE_OCTETS=$(( 2 * 1024 * 1024 * 1024 ))   # 2 Go de marge en plus de l'install + du paquet

MON_VERROU=0
FICHIER_TMP=""
INSTALLEUR_TMP=""

log() {
    local ligne="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    printf '%s\n' "$ligne"
    printf '%s\n' "$ligne" >> "$LOG_FILE" 2>/dev/null || true
}

nettoyer() {
    [ "$MON_VERROU" = 1 ] && rm -rf "$LOCK_DIR" 2>/dev/null
    [ -n "$FICHIER_TMP" ] && rm -f "$FICHIER_TMP"
    [ -n "$INSTALLEUR_TMP" ] && rm -f "$INSTALLEUR_TMP"
    return 0
}
trap nettoyer EXIT

# --- verrou anti-double-lancement (mkdir est atomique) ------------------------
# Retour 0 si un veilleur vivant détient déjà le verrou, 1 si on vient de le prendre.
verrou_deja_pris() {
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        MON_VERROU=1
        echo "$$" > "$LOCK_DIR/pid"
        return 1
    fi
    # Verrou existant : son processus est-il vivant ? sinon il est périmé.
    local pid=""
    [ -r "$LOCK_DIR/pid" ] && pid="$(head -n1 "$LOCK_DIR/pid" 2>/dev/null)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        return 0
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        MON_VERROU=1
        echo "$$" > "$LOCK_DIR/pid"
        log "verrou périmé (pid ${pid:-inconnu} mort) : repris"
        return 1
    fi
    return 0
}

mkdir -p "$LOG_DIR" 2>/dev/null || { echo "veilleur : impossible de créer $LOG_DIR" >&2; exit 1; }

if verrou_deja_pris; then
    log "un autre veilleur tourne déjà (verrou : $LOCK_DIR) : rien à faire"
    exit 2
fi

# --- 1. version installée ------------------------------------------------------
STAMP="$HERMES_HOME/install-stamp.json"

lire_champ() {   # lire_champ <fichier.json> <champ>  → valeur ou chaîne vide
    python3 -c 'import json,sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
except Exception:
    print("")' "$1" "$2" 2>/dev/null
}

commit_installe="$(lire_champ "$STAMP" commit)"
if [ -z "$commit_installe" ]; then
    log "aucune installation détectée ($STAMP absent ou sans commit) : rien à mettre à jour ; installez d'abord avec installer_linux.sh"
    exit 0
fi

# --- 2. fiche de la dernière release -------------------------------------------
FICHIER_TMP="$(mktemp)"
if ! curl -fsS --connect-timeout 15 --max-time 120 -o "$FICHIER_TMP" "$HERMES_BASE_URL/$HERMES_FICHE_NOM"; then
    log "fiche impossible à télécharger : $HERMES_BASE_URL/$HERMES_FICHE_NOM"
    exit 5
fi

lue="$(python3 -c 'import json,sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    print("%s|%s|%s" % (d.get("commit",""), d.get("taille_installee",0), d.get("taille_paquet",0)))
except Exception:
    pass' "$FICHIER_TMP" 2>/dev/null)"
commit_fiche="${lue%%|*}"
reste="${lue#*|}"
taille_installee="${reste%%|*}"
taille_paquet="${reste##*|}"

case "$commit_fiche" in ''|*'|'*) log "fiche illisible (pas de champ commit) : $HERMES_BASE_URL/$HERMES_FICHE_NOM"; exit 5 ;; esac
case "$taille_installee$taille_paquet" in ''|*[!0-9]*) log "fiche illisible (tailles manquantes) : $HERMES_BASE_URL/$HERMES_FICHE_NOM"; exit 5 ;; esac

if [ "$commit_fiche" = "$commit_installe" ]; then
    log "déjà à jour (commit $commit_installe) : rien à faire"
    exit 0
fi
log "mise à jour disponible : $commit_installe → $commit_fiche"

# --- 3. place disque (AVANT de télécharger quoi que ce soit) --------------------
libre_ko="$(df -Pk "$(dirname "$STAMP")" 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -z "$libre_ko" ]; then
    log "impossible de vérifier la place disque sur $(dirname "$STAMP")"
    exit 4
fi
besoin_ko=$(( (taille_installee + taille_paquet + MARGE_OCTETS) / 1024 ))
if [ "$libre_ko" -lt "$besoin_ko" ]; then
    log "place insuffisante : $(( libre_ko / 1024 )) Mo libres pour ~$(( besoin_ko / 1024 )) Mo nécessaires (appli + paquet + marge)"
    exit 4
fi

# --- 4. l'appli ne doit pas tourner (le moteur survit à la fermeture de fenêtre) --
tourne="$(pgrep -f "$PGREP_MOTIFS" 2>/dev/null | grep -vw "$$" || true)"
if [ -n "$tourne" ]; then
    log "l'appli semble tourner (pgrep : $(echo "$tourne" | tr '\n' ' ')) : mise à jour reportée à demain"
    exit 3
fi

# --- 5. relance de l'installeur en mode silencieux ------------------------------
if [ -n "$HERMES_INSTALLER" ]; then
    HERMES_MAJ=1 bash "$HERMES_INSTALLER"
    code=$?
else
    INSTALLEUR_TMP="$(mktemp)"
    if ! curl -fsS --connect-timeout 15 --max-time 300 -o "$INSTALLEUR_TMP" "$HERMES_BASE_URL/installer_linux.sh"; then
        log "installeur introuvable : $HERMES_BASE_URL/installer_linux.sh"
        exit 5
    fi
    HERMES_MAJ=1 bash "$INSTALLEUR_TMP"
    code=$?
fi

if [ "$code" -ne 0 ]; then
    log "l'installeur a échoué (code $code) ; les données sont conservées, réessayez demain ou relancez installer_linux.sh à la main"
    exit 10
fi

nouveau="$(lire_champ "$STAMP" commit)"
if [ -n "$nouveau" ] && [ "$nouveau" != "$commit_installe" ]; then
    log "mise à jour terminée : nouveau commit $nouveau"
else
    log "mise à jour terminée (installeur code 0, stamp non relu)"
fi
exit 0
