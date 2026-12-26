# =============================================================================
# veilleur_windows.ps1 — veilleur de mise à jour quotidien de « Hermes rapide »
# -----------------------------------------------------------------------------
# Compatible Windows PowerShell 5.1 (pas besoin de PowerShell 7).
# Une fois par jour (tâche planifiée) :
#   1. lit le commit installé    (%LOCALAPPDATA%\hermes\install-stamp.json) ;
#   2. lit le commit publié      (fiche hermes-rapide-win-x64.json, via
#                                 Invoke-RestMethod sur la release latest) ;
#   3. si différents : vérifie la place disque et que l'appli ne tourne pas,
#      puis lance installer_windows.ps1 -Silencieux, qui télécharge, vérifie
#      les sha256, arrête le moteur, bascule l'appli et conserve les données.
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
# Surcharges pour tests : $env:HERMES_BASE_URL, $env:HERMES_INSTALLER,
# $env:HERMES_VEILLEUR_DONNEES, $env:HERMES_VEILLEUR_LOG.
# =============================================================================

$ErrorActionPreference = "Stop"
$Depot        = "Ealemun/hermes-rapide"
$FicheNom     = "hermes-rapide-win-x64.json"
$BaseDefaut   = "https://github.com/$Depot/releases/latest/download"
$Donnees      = if ($env:HERMES_VEILLEUR_DONNEES) { $env:HERMES_VEILLEUR_DONNEES } else { Join-Path $env:LOCALAPPDATA "hermes" }
$Stamp        = Join-Path $Donnees "install-stamp.json"
$LogDir       = if ($env:HERMES_VEILLEUR_LOG) { $env:HERMES_VEILLEUR_LOG } else { $Donnees }
$LogFichier   = Join-Path $LogDir "veilleur.log"
$Verrou       = Join-Path $LogDir "veilleur.lock"
$Base         = if ($env:HERMES_BASE_URL) { $env:HERMES_BASE_URL } else { $BaseDefaut }
$Installeur   = if ($env:HERMES_INSTALLER) { $env:HERMES_INSTALLER } else { Join-Path $env:LOCALAPPDATA "Programs\HermesRapide-installeur\installer_windows.ps1" }
$MargeOctets  = 2GB

function Ecrire-Journal([string]$Message) {
    $ligne = "[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $Message
    Write-Host $ligne
    if (-not (Test-Path -LiteralPath $LogDir)) {
        New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    }
    Add-Content -LiteralPath $LogFichier -Value $ligne -Encoding UTF8
}

function Lire-Champ([string]$Chemin, [string]$Champ) {
    if (-not (Test-Path -LiteralPath $Chemin)) { return "" }
    try {
        $o = Get-Content -Raw -LiteralPath $Chemin | ConvertFrom-Json
        $v = $o.$Champ
        if ($null -eq $v) { return "" }
        return [string]$v
    } catch { return "" }
}

# --- verrou anti-double-lancement (création exclusive d'un fichier) -----------
$verrouPris = $false
try {
    $flux = [IO.File]::Open($Verrou, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $verrouPris = $true
    $octets = [Text.Encoding]::UTF8.GetBytes([string]$PID)
    $flux.Write($octets, 0, $octets.Length)
} catch [IO.IOException] {
    # Le fichier existe : son processus est-il vivant ? sinon le verrou est périmé.
    $pidVerrou = 0
    try { $pidVerrou = [int](Get-Content -Raw -LiteralPath $Verrou) } catch { $pidVerrou = 0 }
    $vivant = $false
    if ($pidVerrou -gt 0) {
        try { $null = Get-Process -Id $pidVerrou -ErrorAction Stop; $vivant = $true } catch { $vivant = $false }
    }
    if (-not $vivant) {
        Remove-Item -LiteralPath $Verrou -Force -ErrorAction SilentlyContinue
        try {
            $flux = [IO.File]::Open($Verrou, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $verrouPris = $true
            $octets = [Text.Encoding]::UTF8.GetBytes([string]$PID)
            $flux.Write($octets, 0, $octets.Length)
            Ecrire-Journal "verrou périmé (pid $pidVerrou mort) : repris"
        } catch {
            Ecrire-Journal "un autre veilleur tourne déjà (verrou : $Verrou) : rien à faire"
            exit 2
        }
    } else {
        Ecrire-Journal "un autre veilleur tourne déjà (pid $pidVerrou) : rien à faire"
        exit 2
    }
} finally {
    if ($flux) { $flux.Dispose() }
}

try {
    # --- 1. version installée --------------------------------------------------
    $commitInstalle = Lire-Champ $Stamp "commit"
    if (-not $commitInstalle) {
        Ecrire-Journal "aucune installation détectée ($Stamp absent ou sans commit) : rien à mettre à jour ; installez d'abord avec installer_windows.ps1"
        exit 0
    }

    # --- 2. fiche de la dernière release ----------------------------------------
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $Fiche = Invoke-RestMethod -Uri "$Base/$FicheNom" -TimeoutSec 120
    } catch {
        Ecrire-Journal "fiche impossible à télécharger : $Base/$FicheNom ($($_.Exception.Message))"
        exit 5
    }
    $commitPublie  = [string]$Fiche.commit
    $tailleInst    = [long]$Fiche.taille_installee
    $taillePaquet  = [long]$Fiche.taille_paquet
    if (-not $commitPublie) {
        Ecrire-Journal "fiche illisible (pas de champ commit) : $Base/$FicheNom"
        exit 5
    }

    if ($commitPublie -eq $commitInstalle) {
        Ecrire-Journal "déjà à jour (commit $commitInstalle) : rien à faire"
        exit 0
    }
    Ecrire-Journal "mise à jour disponible : $commitInstalle → $commitPublie"

    # --- 3. place disque (AVANT de télécharger quoi que ce soit) -----------------
    $racine = [IO.Path]::GetPathRoot($Donnees)
    $libre  = (New-Object IO.DriveInfo $racine).AvailableFreeSpace
    $besoin = $tailleInst + $taillePaquet + $MargeOctets
    if ($libre -lt $besoin) {
        Ecrire-Journal ("place insuffisante : {0:N1} Go libres pour ~{1:N1} Go nécessaires (appli + paquet + marge)" -f ($libre / 1GB), ($besoin / 1GB))
        exit 4
    }

    # --- 4. l'appli ne doit pas tourner (le moteur survit à la fermeture) --------
    $moteur = @(Get-Process -Name "hermes", "Hermes Agent" -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $env:LOCALAPPDATA "Programs\HermesRapide"), [StringComparison]::OrdinalIgnoreCase) })
    if ($moteur.Count -gt 0) {
        Ecrire-Journal "l'appli tourne (pid $(($moteur | ForEach-Object Id) -join ', ')) : mise à jour reportée à demain"
        exit 3
    }

    # --- 5. relance de l'installeur en mode silencieux ---------------------------
    if (-not (Test-Path -LiteralPath $Installeur)) {
        Ecrire-Journal "installeur introuvable : $Installeur"
        exit 5
    }
    $env:HERMES_MAJ = "1"
    $argsInstalleur = @("-Silencieux", "-SansCle")   # -SansCle : ne jamais demander de clé en mode silencieux
    $p = Start-Process -FilePath "powershell.exe" `
                        -ArgumentList (@("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$Installeur`"") + $argsInstalleur) `
                        -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) {
        Ecrire-Journal "l'installeur a échoué (code $($p.ExitCode)) ; les données sont conservées, réessayez demain ou relancez installer_windows.ps1 à la main"
        exit 10
    }

    $nouveau = Lire-Champ $Stamp "commit"
    if ($nouveau -and $nouveau -ne $commitInstalle) {
        Ecrire-Journal "mise à jour terminée : nouveau commit $nouveau"
    } else {
        Ecrire-Journal "mise à jour terminée (installeur code 0, stamp non relu)"
    }
    exit 0
}
catch {
    Ecrire-Journal "erreur inattendue : $($_.Exception.Message)"
    exit 1
}
finally {
    if ($verrouPris) { Remove-Item -LiteralPath $Verrou -Force -ErrorAction SilentlyContinue }
}
