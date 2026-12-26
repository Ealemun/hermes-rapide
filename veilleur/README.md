# Veilleur de mises à jour

Une fois par jour, le veilleur compare la version installée (lue dans
`install-stamp.json`, dossier des données Hermes) à la fiche publiée dans la release
(`hermes-rapide-<système>.json`). Si le commit a changé, il relance l'installeur en
silence : téléchargement, contrôle SHA-256, bascule de l'appli, données conservées.
Si rien n'a changé, il ne fait rien. Sans réseau, il réessaie le lendemain.

Ce qu'il ne fait jamais : toucher aux conversations, aux skills perso, à la clé, ni
mettre à jour pendant que l'appli tourne (il attend le lendemain).

## Linux (systemd, sans droits administrateur)

```bash
mkdir -p ~/.local/bin ~/.config/systemd/user
install -m 755 veilleur/veilleur_hermes.sh ~/.local/bin/veilleur_hermes.sh
cp veilleur/hermes-veilleur.service veilleur/hermes-veilleur.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now hermes-veilleur.timer
systemctl --user list-timers hermes-veilleur.timer      # vérifier
loginctl enable-linger "$USER"                          # pour tourner sans session ouverte (peut demander le mot de passe)
```

Journal : `~/.local/state/hermes-rapide/veilleur.log`.

Sans systemd (WSL, distributions minimales), une ligne dans `crontab -e` :

```cron
15 9 * * * $HOME/.local/bin/veilleur_hermes.sh >> $HOME/.local/state/hermes-rapide/cron.log 2>&1
```

## Windows (tâche planifiée, sans droits administrateur)

```powershell
$d = "$env:LOCALAPPDATA\Programs\HermesRapide-veilleur"
New-Item -ItemType Directory -Force -Path $d | Out-Null
Invoke-WebRequest -Uri https://github.com/Ealemun/hermes-rapide/releases/latest/download/veilleur_hermes_windows.ps1 -OutFile "$d\veilleur_windows.ps1"
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$d\veilleur_windows.ps1`""
$trigger = New-ScheduledTaskTrigger -Daily -At 09:15
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopOnIdleEnd
Register-ScheduledTask -TaskName "HermesRapideVeilleur" -Action $action -Trigger $trigger -Settings $settings -Description "Mise à jour quotidienne de Hermes rapide"
```

Journal : `%LOCALAPPDATA%\hermes\veilleur.log`. Vérifier : `Get-ScheduledTask HermesRapideVeilleur`.

## macOS (launchd, sans droits administrateur)

Une seule ligne dans le Terminal :

```bash
curl -fsSL https://github.com/Ealemun/hermes-rapide/releases/latest/download/activer_veilleur_mac.sh | bash
```

Elle pose `~/.local/bin/veilleur_mac.sh`, écrit le LaunchAgent
`~/Library/LaunchAgents/fr.ealemun.hermes-rapide.veilleur.plist` (chemin réel de ton
dossier personnel) et le charge : tous les jours à 9 h 15, rattrapé au réveil du Mac.
Journal : `~/Library/Logs/hermes-rapide/veilleur.log`. Vérifier : `launchctl list | grep hermes-rapide`.

## Codes de sortie (identiques sous Windows et Linux)

| Code | Signification |
|---|---|
| 0 | rien à faire, ou mise à jour réussie |
| 2 | un autre veilleur tourne déjà |
| 3 | l'appli tourne : reporté au lendemain |
| 4 | place disque insuffisante |
| 5 | fiche JSON introuvable ou illisible |
| 10 | l'installeur a échoué (rien n'a été cassé : l'ancienne version reste en place) |
| 1 | erreur inattendue |
