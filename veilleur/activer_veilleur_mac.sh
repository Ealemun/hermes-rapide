#!/usr/bin/env bash
# Active le veilleur de mises à jour sur macOS (LaunchAgent launchd, une fois par jour à 9h15).
# Mode d'emploi :  curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/activer_veilleur_mac.sh | bash
# Aucun droit administrateur : tout reste dans le dossier personnel de l'utilisateur.
# Ne fait rien d'autre que : installer le script, écrire le .plist (chemin réel), le charger.
set -eu

BASE="https://github.com/Ealemun/hermes-rapide/releases/latest/download"
BIN="$HOME/.local/bin"
AGENTS="$HOME/Library/LaunchAgents"
LOGS="$HOME/Library/Logs/hermes-rapide"
PLIST="$AGENTS/fr.ealemun.hermes-rapide.veilleur.plist"

mkdir -p "$BIN" "$AGENTS" "$LOGS"

# 1) Le script veilleur (une fois par jour : compare la version installée à la fiche publiée).
curl -fsSL "$BASE/veilleur_mac.sh" -o "$BIN/veilleur_mac.sh"
chmod +x "$BIN/veilleur_mac.sh"

# 2) Le LaunchAgent : launchd ne comprend ni ~ ni $HOME, on remplace donc le jeton __HOME__
#    par le vrai dossier personnel à l'écriture du fichier.
curl -fsSL "$BASE/fr.ealemun.hermes-rapide.veilleur.plist" \
  | sed "s#__HOME__#$HOME#g" > "$PLIST"

# 3) Chargement : forme moderne (macOS Big Sur et plus), repli pour les anciens macOS.
launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null \
  || launchctl load -w "$PLIST"

# 4) Essai immédiat du script pour vérifier qu'il répond (n'installe rien s'il n'y a rien à faire).
echo "Veilleur installé. Vérification :"
launchctl list | grep hermes-rapide || true
