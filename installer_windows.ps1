# =============================================================================
# installer_windows.ps1 — installe Hermes (version rapide) en une commande
# -----------------------------------------------------------------------------
# La ligne à coller dans PowerShell est dans installation/README.md.
#
# Ce que fait ce script, dans l'ordre :
#   1. vérifie Windows, la place libre, et qu'Hermes n'est pas ouvert ;
#   2. télécharge l'appli depuis les « releases » publiques du dépôt (par HTTPS) ;
#   3. contrôle chaque morceau, puis décompresse ;
#   4. pose les réglages et les skills SEULEMENT s'il n'y en a pas déjà ;
#   5. demande la clé SSPCloud LLM (saisie masquée) et vérifie qu'elle est acceptée ;
#   6. prépare le premier lancement et crée le raccourci « Hermes rapide ».
#
# Le relancer sert à mettre à jour : les conversations et les réglages sont gardés.
# Il n'a pas besoin des droits administrateur.
# =============================================================================
param(
    [string]$Dossier = (Join-Path $env:LOCALAPPDATA "Programs\HermesRapide"),  # où va l'appli
    [string]$Donnees = "",      # conversations et réglages ; vide = HERMES_HOME, sinon l'emplacement habituel
    [string]$Source = "",       # dossier qui contient déjà le paquet (clé USB...) ; vide = GitHub
    [string]$Version = "",      # nom d'une release précise ; vide = la dernière
    [string]$Depot = "Ealemun/hermes-rapide",   # dépôt public qui héberge le paquet
    [switch]$SansCle,           # ne pas demander la clé
    [switch]$Silencieux,        # mis à jour par le veilleur : aucune question, aucune saisie de clé
    [switch]$SansVeilleur,      # ne pas activer le veilleur de mises à jour
    [switch]$Essai              # essai isolé : aucun réglage Windows modifié, raccourci dans -Dossier
)
$ErrorActionPreference = "Stop"
$Nom = "hermes-rapide-win-x64"
$NomCle = "SSPCLOUD_LLM_KEY"
$AdresseModele = "https://llm.lab.sspcloud.fr/api"
$Tar = Join-Path $env:SystemRoot "System32\tar.exe"
$Dossier = [IO.Path]::GetFullPath($Dossier).TrimEnd("\")
$Debut = Get-Date

function Write-Etape([string]$Texte) {
    Write-Host ("[{0:mm\:ss}] {1}" -f ((Get-Date) - $Debut), $Texte) -ForegroundColor Cyan
}

# Programmes en cours lancés depuis un dossier donné.
function Get-Lances([string]$Racine) {
    @(Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$Racine\", [StringComparison]::OrdinalIgnoreCase) })
}

# Vrai si le fichier existe et a la bonne empreinte (donc complet et non abîmé).
function Test-Morceau([string]$Chemin, $Morceau) {
    if (-not (Test-Path -LiteralPath $Chemin)) { return $false }
    if ((Get-Item -LiteralPath $Chemin).Length -ne $Morceau.taille) { return $false }
    return (Get-FileHash -LiteralPath $Chemin -Algorithm SHA256).Hash -eq $Morceau.sha256
}

# Télécharge un fichier de la release par HTTPS, sans compte ni outil GitHub.
function Get-Fichier([string]$Fichier, [string]$Vers) {
    # Adresse publique : dernière release, ou une version précise si -Version est donné.
    if ($Version) { $Adresse = "https://github.com/$Depot/releases/download/$Version/$Fichier" }
    else { $Adresse = "https://github.com/$Depot/releases/latest/download/$Fichier" }
    $Cible = Join-Path $Vers $Fichier
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        # curl.exe est fourni avec Windows 10/11 ; --continue-at - reprend une coupure.
        & curl.exe --fail --location --silent --show-error --continue-at - --output $Cible $Adresse
        if ($LASTEXITCODE -ne 0) { throw "Téléchargement impossible : $Fichier ($Adresse)" }
    } else {
        # Repli : le module web de PowerShell (plus lent, sans reprise).
        $Ancien = $ProgressPreference
        $ProgressPreference = "SilentlyContinue"
        try { Invoke-WebRequest -Uri $Adresse -OutFile $Cible -UseBasicParsing }
        finally { $ProgressPreference = $Ancien }
    }
}

# ---------------------------------------------------------------- 1. contrôles
Write-Etape "1/6 contrôles"
if (-not [Environment]::Is64BitOperatingSystem) { throw "Il faut un Windows 64 bits." }
if (-not (Test-Path -LiteralPath $Tar)) { throw "tar.exe absent : il faut Windows 10 (version 1803) ou plus récent." }
# Windows limite par défaut un chemin à 260 caractères ; les fichiers d'Hermes en prennent 175.
if ($Dossier.Length -gt 75) { throw "Dossier d'installation trop long ($($Dossier.Length) caractères, 75 maximum) : $Dossier" }

# Dossier des données. S'il existe déjà, on n'écrasera rien dedans.
if (-not $Donnees) { $Donnees = $env:HERMES_HOME }
if (-not $Donnees) { $Donnees = [Environment]::GetEnvironmentVariable("HERMES_HOME", "User") }
$DonneesHabituel = Join-Path $env:LOCALAPPDATA "hermes"   # où Hermes range tout si on ne dit rien
if (-not $Donnees) { $Donnees = $DonneesHabituel }
$Donnees = [IO.Path]::GetFullPath($Donnees).TrimEnd("\")

# On ne remplace un dossier existant que si c'est bien une ancienne installation d'Hermes.
if ((Test-Path -LiteralPath $Dossier) -and @(Get-ChildItem -LiteralPath $Dossier -Force).Count -and
    -not (Test-Path -LiteralPath "$Dossier\Hermes Agent.exe")) {
    throw "Le dossier $Dossier contient autre chose qu'Hermes : choisis-en un autre avec -Dossier."
}
if (Get-Lances $Dossier | Where-Object Name -eq "Hermes Agent.exe") {
    throw "Hermes est ouvert : ferme sa fenêtre, puis relance cette commande."
}
Write-Host "        appli   : $Dossier"
Write-Host "        données : $Donnees"

# ---------------------------------------------------------- 2. téléchargement
Write-Etape "2/6 paquet"
if ($Source) {
    $Cache = (Resolve-Path -LiteralPath $Source).Path
} else {
    # Les morceaux sont gardés ici tant que l'installation n'est pas finie :
    # si la connexion coupe, relancer reprend au dernier morceau complet.
    $Cache = "$Dossier.telechargement"
    New-Item -ItemType Directory -Force -Path $Cache | Out-Null
    Get-Fichier "$Nom.json" $Cache
}
$Liste = Get-Content -Raw -LiteralPath (Join-Path $Cache "$Nom.json") | ConvertFrom-Json

# Place : l'appli, plus 1,5 Go pour la préparation, plus le paquet s'il est téléchargé.
$Besoin = $Liste.taille_installee + 1.5GB
if (-not $Source) { $Besoin += $Liste.taille_paquet }
$Libre = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Dossier))).AvailableFreeSpace
if ($Libre -lt $Besoin) {
    throw ("Place insuffisante : il faut {0:N1} Go, il reste {1:N1} Go. Choisis un autre disque avec -Dossier." -f ($Besoin / 1GB), ($Libre / 1GB))
}
foreach ($M in $Liste.morceaux) {
    $Chemin = Join-Path $Cache $M.nom
    if (-not (Test-Morceau $Chemin $M)) {
        if ($Source) { throw "Morceau absent ou abîmé : $Chemin" }
        Write-Host ("        téléchargement de {0} ({1:N0} Mo)" -f $M.nom, ($M.taille / 1MB))
        Get-Fichier $M.nom $Cache
        if (-not (Test-Morceau $Chemin $M)) { throw "Morceau abîmé : $($M.nom). Relance la commande." }
    }
    Write-Host "        [ok] $($M.nom)"
}

# ---------------------------------------------------------- 3. décompression
Write-Etape "3/6 décompression"
# On décompresse à côté, et on n'échange les dossiers qu'à la fin : en cas de coupure,
# l'ancienne version reste intacte.
$Neuf = "$Dossier.nouveau"
if (Test-Path -LiteralPath $Neuf) { Remove-Item -LiteralPath $Neuf -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Neuf | Out-Null
$Info = New-Object Diagnostics.ProcessStartInfo
$Info.FileName = $Tar
$Info.Arguments = "-xzf - -C `"$Neuf`""
$Info.UseShellExecute = $false
$Info.RedirectStandardInput = $true
# Piège de Windows : si la console est en UTF-8, PowerShell envoie d'abord 3 octets
# invisibles (la « marque de début ») et tar ne reconnaît plus le fichier. On choisit
# donc un UTF-8 sans marque le temps de lancer tar, puis on remet le réglage d'avant.
$Encodage = [Console]::InputEncoding
[Console]::InputEncoding = New-Object Text.UTF8Encoding $false
try {
    $Proc = [Diagnostics.Process]::Start($Info)
    $Entree = $Proc.StandardInput.BaseStream
} finally { [Console]::InputEncoding = $Encodage }
# Les morceaux sont envoyés à tar l'un après l'autre, sans recoller un gros fichier.
$Bloc = New-Object byte[] (4MB); $Fait = 0L; $Palier = 10
try {
    foreach ($M in $Liste.morceaux) {
        $Fichier = [IO.File]::OpenRead((Join-Path $Cache $M.nom))
        try {
            while (($Lu = $Fichier.Read($Bloc, 0, $Bloc.Length)) -gt 0) {
                $Entree.Write($Bloc, 0, $Lu); $Fait += $Lu
                $Pct = [int](100 * $Fait / $Liste.taille_paquet)
                if ($Pct -ge $Palier) { Write-Host "        $Palier %"; $Palier += 10 }
            }
        } finally { $Fichier.Dispose() }
    }
} finally { $Entree.Dispose(); $Proc.WaitForExit() }
if ($Proc.ExitCode -ne 0) { throw "La décompression a échoué (code $($Proc.ExitCode))." }

# Le Python embarqué note l'endroit où il est rangé : on y met le dossier final.
$NouvelleAppli = "$Neuf\win-unpacked"
$Python = @(Get-ChildItem -LiteralPath "$NouvelleAppli\resources\agent-payload\tools" -Directory -Filter "python-*")
if ($Python.Count -ne 1) { throw "Paquet incomplet : Python embarqué introuvable." }
$Cfg = "$NouvelleAppli\resources\agent-payload\venv\pyvenv.cfg"
$Lignes = [IO.File]::ReadAllLines($Cfg) | ForEach-Object {
    if ($_ -match "^home\s*=") { "home = $Dossier\resources\agent-payload\tools\$($Python[0].Name)" } else { $_ }
}
[IO.File]::WriteAllText($Cfg, ($Lignes -join "`n") + "`n")   # UTF-8 sans marque de début

# Mise à jour : le moteur d'Hermes continue de tourner fenêtre fermée, il faut l'arrêter.
$env:HERMES_HOME = $Donnees
$Hermes = "$Dossier\resources\agent-payload\bin\hermes.exe"
if (@(Get-Lances $Dossier).Count) {
    Write-Host "        arrêt du moteur d'Hermes"
    & $Hermes gateway stop
    for ($i = 0; $i -lt 20 -and @(Get-Lances $Dossier).Count; $i++) { Start-Sleep 1 }
    if (@(Get-Lances $Dossier).Count) { throw "Hermes tourne encore. Redémarre le PC, puis relance cette commande." }
}
$Ancien = "$Dossier.ancien"
if (Test-Path -LiteralPath $Ancien) { Remove-Item -LiteralPath $Ancien -Recurse -Force }
if (Test-Path -LiteralPath $Dossier) { Move-Item -LiteralPath $Dossier -Destination $Ancien }
Move-Item -LiteralPath $NouvelleAppli -Destination $Dossier

# ------------------------------------------------------- 4. réglages et skills
Write-Etape "4/6 réglages et skills"
$PremiereFois = -not (Test-Path -LiteralPath "$Donnees\config.yaml")
New-Item -ItemType Directory -Force -Path "$Donnees\skills", "$Donnees\memories" | Out-Null

# --- Mise à jour du kit (réglages, skills, règles) ---------------------------
# Le kit livré dans le paquet est confronté au fichier déjà installé :
#  - absent                      -> posé
#  - identique au paquet         -> rien à faire
#  - non modifié par toi depuis  -> remplacé par la nouvelle version
#    la pose précédente (même empreinte que celle notée au manifeste)
#  - modifié par toi             -> GARDÉ, la nouvelle version est déposée
#    dans « mises_a_jour\ » pour que tu compares quand tu veux.
# Le manifeste est une liste « empreinte<TAB>chemin relatif » écrite après la pose.
$Manifeste = Join-Path $Donnees ".kit-manifeste.txt"
$Ancien = @{}; $Nouveau = @{}
if (Test-Path -LiteralPath $Manifeste) {
    foreach ($Ligne in Get-Content -LiteralPath $Manifeste -Encoding UTF8) {
        $Morceaux = $Ligne -split "`t", 2
        if ($Morceaux.Count -eq 2 -and $Morceaux[0] -match '^[0-9a-f]{64}$') { $Ancien[$Morceaux[1]] = $Morceaux[0] }
    }
}
function Poser-Kit([string]$Source, [string]$Relatif) {
    # $Relatif : chemin dans le dossier de données, en barres obliques (« skills\x\SKILL.md » -> « skills/x/SKILL.md »)
    $Cible = Join-Path $Donnees ($Relatif -replace '/', '\')
    $EmpreinteNouvelle = (Get-FileHash -Algorithm SHA256 -LiteralPath $Source).Hash.ToLower()
    if (Test-Path -LiteralPath $Cible) {
        $EmpreinteActuelle = (Get-FileHash -Algorithm SHA256 -LiteralPath $Cible).Hash.ToLower()
        if ($EmpreinteActuelle -eq $EmpreinteNouvelle) {   # déjà à jour
            $Nouveau[$Relatif] = $EmpreinteNouvelle; return
        }
        if ($Ancien[$Relatif] -and $EmpreinteActuelle -eq $Ancien[$Relatif]) {   # intact depuis la pose précédente
            Copy-Item -LiteralPath $Source -Destination $Cible -Force
            $Nouveau[$Relatif] = $EmpreinteNouvelle
            Write-Host "        [maj] $Relatif"
        } else {   # l'utilisateur y a touché : on n'écrase pas, on dépose la nouvelle version à côté
            $ALaFusion = Join-Path $Donnees ("mises_a_jour\" + ($Relatif -replace '/', '\'))
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ALaFusion) | Out-Null
            Copy-Item -LiteralPath $Source -Destination $ALaFusion -Force
            Write-Host "        [gardé] $Relatif (modifié par toi) — nouvelle version dans mises_a_jour\$Relatif"
        }
    } else {   # pas encore là
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Cible) | Out-Null
        Copy-Item -LiteralPath $Source -Destination $Cible -Force
        $Nouveau[$Relatif] = $EmpreinteNouvelle
        Write-Host "        [ok] $Relatif"
    }
}
Poser-Kit "$Neuf\kit\config.yaml" "config.yaml"
foreach ($S in Get-ChildItem -LiteralPath "$Neuf\kit\skills" -Directory) {
    foreach ($F in Get-ChildItem -LiteralPath $S.FullName -Recurse -File) {
        $R = ($F.FullName.Substring($Neuf.Length + 1)) -replace '\\', '/'   # ex. kit/skills/x/SKILL.md
        Poser-Kit $F.FullName ($R -replace '^kit/', '')                    # ex. skills/x/SKILL.md
    }
}
foreach ($F in "USER.md", "MEMORY.md") {
    $Src = Join-Path "$Neuf/kit/regles" $F
    if (Test-Path -LiteralPath $Src) { Poser-Kit $Src ("memories/$F") }
}
# Écrire le manifeste : une ligne par fichier dont le contenu posé est bien celui livré.
$Lignes = foreach ($Cle in ($Nouveau.Keys | Sort-Object)) { "$($Nouveau[$Cle])`t$Cle" }
if (Test-Path -LiteralPath "$Neuf/kit") { Set-Content -LiteralPath $Manifeste -Value $Lignes -Encoding UTF8 }
# Dire à Windows où sont les données, seulement si ce n'est pas l'endroit habituel.
if (-not $Essai -and $Donnees -ne $DonneesHabituel -and
    [Environment]::GetEnvironmentVariable("HERMES_HOME", "User") -ne $Donnees) {
    [Environment]::SetEnvironmentVariable("HERMES_HOME", $Donnees, "User")
}

# --------------------------------------------------------------------- 5. clé
Write-Etape "5/6 clé du modèle"
$Cle = [Environment]::GetEnvironmentVariable($NomCle, "User")
if (-not $Cle) { $Cle = [Environment]::GetEnvironmentVariable($NomCle, "Process") }
$Nouvelle = $false
if (-not $Cle -and -not $SansCle -and -not $Silencieux) {
    Write-Host "        Colle ta clé SSPCloud LLM (elle ne s'affiche pas), puis Entrée. Entrée seule = plus tard."
    $Saisie = Read-Host "        Clé" -AsSecureString
    $Cle = [Net.NetworkCredential]::new("", $Saisie).Password.Trim()
    $Nouvelle = [bool]$Cle
}
if ($Cle) {
    # Petite demande gratuite (la liste des modèles) pour savoir si la clé est acceptée.
    $Refusee = $false
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $R = Invoke-RestMethod -Uri "$AdresseModele/models" -Headers @{ Authorization = "Bearer $Cle" } -TimeoutSec 20
        Write-Host "        [ok] clé acceptée ($(@($R.data).Count) modèles disponibles)"
    } catch {
        $Code = 0; if ($_.Exception.Response) { $Code = [int]$_.Exception.Response.StatusCode }
        if ($Code -in 401, 403) { $Refusee = $true; Write-Warning "Clé refusée par SSPCloud : elle n'est pas enregistrée. Relance la commande avec la bonne." }
        else { Write-Warning "SSPCloud ne répond pas pour l'instant : clé non vérifiée." }
    }
    if ($Nouvelle -and -not $Refusee -and -not $Essai) {
        # Rangée dans les variables de ton compte Windows, jamais dans un fichier d'Hermes.
        [Environment]::SetEnvironmentVariable($NomCle, $Cle, "User")
        [Environment]::SetEnvironmentVariable($NomCle, $Cle, "Process")
        Write-Host "        [ok] clé enregistrée"
    }
} else { Write-Host "        pas de clé : Hermes s'ouvrira mais ne pourra pas répondre. Relance la commande pour l'ajouter." }
$Cle = $null

# ------------------------------------------------------ 6. premier lancement
Write-Etape "6/6 préparation du premier lancement (environ 3 minutes la première fois)"
$ErrorActionPreference = "Continue"      # Hermes écrit son avancement sur la sortie d'erreur
& $Hermes --version
$Code = $LASTEXITCODE
$ErrorActionPreference = "Stop"
if ($Code -ne 0) { throw "Hermes ne démarre pas (code $Code). L'ancienne version, s'il y en avait une, est dans $Ancien." }
# Règles de travail, ajoutées à la personnalité qu'Hermes vient de créer.
$Regles = "$Neuf\kit\regles\SOUL-regles.md"; $Ame = "$Donnees\SOUL.md"
if ($PremiereFois) {
    $Texte = ""; if (Test-Path -LiteralPath $Ame) { $Texte = [IO.File]::ReadAllText($Ame) }
    if (-not $Texte.Contains("Règles de travail de l'utilisateur")) {
        [IO.File]::WriteAllText($Ame, $Texte.TrimEnd() + "`n" + [IO.File]::ReadAllText($Regles))
    }
}

# Raccourci. S'il en existe déjà un qui ouvre un autre Hermes, on ne le remplace pas.
$Bureau = if ($Essai) { $Dossier } else { [Environment]::GetFolderPath("Desktop") }
$Shell = New-Object -ComObject WScript.Shell
$Raccourci = Join-Path $Bureau "Hermes rapide.lnk"
if ((Test-Path -LiteralPath $Raccourci) -and $Shell.CreateShortcut($Raccourci).TargetPath -ne "$Dossier\Hermes Agent.exe") {
    Write-Warning "Le raccourci « Hermes rapide » du bureau ouvre un autre Hermes : je n'y touche pas."
    $Raccourci = Join-Path $Bureau "Hermes rapide (installe).lnk"
}
$L = $Shell.CreateShortcut($Raccourci)
$L.TargetPath = "$Dossier\Hermes Agent.exe"; $L.WorkingDirectory = $Dossier; $L.Save()

# Estampille : le contrat avec le veilleur de mises à jour (« installer_windows.ps1 -Silencieux »
# le relance quand la fiche publiée annonce un commit différent de celui-ci).
if (-not $Essai) {
    $TagJson = if ($Liste.tag) { '"' + $Liste.tag + '"' } else { "null" }
    $Estampille = Join-Path $Donnees "install-stamp.json"
    @"
{
  "commit": "$($Liste.commit)",
  "date": "$($Liste.date)",
  "tag": $TagJson,
  "maj_le": "$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))"
}
"@ | Set-Content -LiteralPath $Estampille -Encoding UTF8
}

# Ménage : tout a marché, l'ancienne version et le téléchargement ne servent plus.
Remove-Item -LiteralPath $Neuf -Recurse -Force
if (Test-Path -LiteralPath $Ancien) { Remove-Item -LiteralPath $Ancien -Recurse -Force }
if (-not $Source) { Remove-Item -LiteralPath $Cache -Recurse -Force }
Write-Etape "Hermes est installé. Ouvre-le avec le raccourci : $Raccourci"

# ------------------------------------------------------------------ 7. Veilleur
# Active les mises à jour automatiques quotidiennes. Ne bloque JAMAIS l'installation :
# en cas d'échec (politique de sécurité, droits, réseau), simple avertissement et
# l'installeur reste à code 0. Sauté si : -SansVeilleur (opt-out), -Silencieux (le
# veilleur tourne déjà, on ne ré-enregistre pas la tâche), -Essai (essai isolé).
if (-not $SansVeilleur -and -not $Silencieux -and -not $Essai) {
    try {
        $DossierVeilleur = Join-Path $env:LOCALAPPDATA "Programs\HermesRapide-veilleur"
        New-Item -ItemType Directory -Force -Path $DossierVeilleur | Out-Null
        Write-Host "        Veilleur : activation des mises à jour automatiques…"
        Get-Fichier "veilleur_hermes_windows.ps1" $DossierVeilleur
        $ScriptVeilleur = Join-Path $DossierVeilleur "veilleur_hermes_windows.ps1"
        $Action = New-ScheduledTaskAction -Execute "powershell.exe" `
            -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptVeilleur`""
        $Declencheur = New-ScheduledTaskTrigger -Daily -At (Get-Date -Hour 9 -Minute 15 -Second 0)
        $Reglages = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4) `
            -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName "HermesRapideVeilleur" -Action $Action `
            -Trigger $Declencheur -Settings $Reglages -Force | Out-Null
        Write-Host "        [ok] Veilleur : tâche planifiée activée (tous les jours à 09:15)"
    } catch {
        Write-Warning "Veilleur non activé (installation poursuivie sans mises à jour auto) : $($_.Exception.Message)"
    }
}
