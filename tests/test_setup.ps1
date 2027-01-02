# Tests de l'installation de l'interface par setup.ps1 (PowerShell 5.1). Dossiers factices dans
# tests\sortie\setup\ : ni vrai .minecraft, ni vrai Bureau, ni reseau.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'setup.ps1')   # dot-source : fonctions seules

$script:echecs = 0
function Verifier([string]$Nom, [bool]$Ok) {
    if ($Ok) { "OK     $Nom" } else { "ECHEC  $Nom"; $script:echecs++ }
}
function Lire([string]$Dossier, [string]$Fichier) { (Get-Content -LiteralPath (Join-Path $Dossier $Fichier) -Raw).Trim() }

$base = Join-Path $PSScriptRoot 'sortie\setup'
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
$pack = Join-Path $base 'pack'
$joueur = Join-Path $base 'joueur'
$bureau = Join-Path $base 'bureau'
New-Item -ItemType Directory -Force $pack, $joueur, $bureau | Out-Null
$fichiers = 'MMI-Interface.ps1', 'MMI.bat', 'mmi.ico', 'mods_infos.json', 'mmi_serveur.txt'
foreach ($f in $fichiers) { Set-Content -LiteralPath (Join-Path $pack $f) -Value 'v1' }
Set-Content -LiteralPath (Join-Path $pack 'mmi_serveur.txt') -Value '# vide'

Install-MmiInterface $pack $joueur
Verifier '1re installation : les cinq fichiers' (@($fichiers | Where-Object { Test-Path -LiteralPath (Join-Path $joueur $_) }).Count -eq 5)

$adresse = Join-Path $joueur 'mmi_serveur.txt'
Set-Content -LiteralPath $adresse -Value 'local.exemple.fr'
Set-Content -LiteralPath (Join-Path $pack 'MMI.bat') -Value 'v2'
Install-MmiInterface $pack $joueur
Verifier 'mise a jour : MMI.bat remplace' ((Lire $joueur 'MMI.bat') -eq 'v2')
Verifier 'adresse locale conservee si le pack n en a pas' ((Lire $joueur 'mmi_serveur.txt') -eq 'local.exemple.fr')

Set-Content -LiteralPath (Join-Path $pack 'mmi_serveur.txt') -Value ''
Install-MmiInterface $pack $joueur
Verifier 'adresse locale conservee si le fichier du pack est vide' ((Lire $joueur 'mmi_serveur.txt') -eq 'local.exemple.fr')

Remove-Item -LiteralPath (Join-Path $pack 'mmi_serveur.txt')
Install-MmiInterface $pack $joueur
Verifier 'adresse locale conservee si le pack n a pas le fichier' ((Lire $joueur 'mmi_serveur.txt') -eq 'local.exemple.fr')

Set-Content -LiteralPath (Join-Path $pack 'mmi_serveur.txt') -Value '# commentaire', 'neuf.exemple.fr:25565'
Install-MmiInterface $pack $joueur
Verifier 'adresse du pack non vide : remplacee' ((Lire $joueur 'mmi_serveur.txt') -like '*neuf.exemple.fr:25565')

$depot = Join-Path $base 'depot'
New-Item -ItemType Directory -Force (Join-Path $depot '.git') | Out-Null
Install-MmiInterface $pack $depot
Verifier 'depot git (hote) : rien copie' (-not (Test-Path -LiteralPath (Join-Path $depot 'MMI.bat')))

$lnk = Join-Path $bureau 'MMI.lnk'
$ancien = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)   # raccourci d'avant l'icone
$ancien.TargetPath = Join-Path $joueur 'MMI.bat'
$ancien.Save()
New-MmiShortcut $joueur $bureau
$lu = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
Verifier 'raccourci deja cree : recoit l icone' ($lu.IconLocation -like '*\joueur\mmi.ico,0')
Remove-Item -LiteralPath $lnk
New-MmiShortcut $joueur $bureau
Verifier 'raccourci MMI cree' (Test-Path -LiteralPath $lnk)
$lu = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
Verifier 'raccourci vers MMI.bat du joueur' ($lu.TargetPath -like '*\joueur\MMI.bat')
Verifier 'raccourci neuf : icone' ($lu.IconLocation -like '*\joueur\mmi.ico,0')

"---"
if ($script:echecs -eq 0) { 'TOUS LES TESTS OK'; exit 0 }
"$($script:echecs) ECHEC(S)"
exit 1
