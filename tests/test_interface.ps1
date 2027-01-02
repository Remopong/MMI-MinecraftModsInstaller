# Tests de MMI-Interface.ps1 (PowerShell 5.1). N'ecrit jamais dans le vrai %appdata%\.minecraft :
# le profil est ecrit dans tests\sortie\ (copie de tests\fixtures\launcher_profiles_exemple.json).
$ErrorActionPreference = 'Stop'
$racine = Split-Path -Parent $PSScriptRoot
. (Join-Path $racine 'MMI-Interface.ps1')

$script:echecs = 0
function Verifier([string]$Nom, [bool]$Ok) {
    if ($Ok) { "OK     $Nom" } else { "ECHEC  $Nom"; $script:echecs++ }
}

# 1. Chargement de modpack.json et des descriptions
$mods = @(Get-MmiMods -ModpackPath (Join-Path $racine 'modpack.json') -ModInfosPath (Join-Path $racine 'mods_infos.json'))
Verifier "261 mods charges (obtenu $($mods.Count))" ($mods.Count -eq 261)
$avecDesc = @($mods | Where-Object { $_.Description }).Count
Verifier "253 descriptions rattachees (obtenu $avecDesc)" ($avecDesc -eq 253)
$jei = @($mods | Where-Object { $_.File -like 'jei-1.21.1-neoforge*' })[0]
Verifier 'description de JEI rattachee (en anglais, non traduite)' ($jei.Description -like 'JEI is an item*')

# 2. Recherche : sans casse ni accents
$synth = @(
    [pscustomobject]@{ Name = 'Bibliothèque Ciel'; File = 'biblio-1.jar'; Url = ''; Description = '' },
    [pscustomobject]@{ Name = 'Autre'; File = 'autre.jar'; Url = ''; Description = '' }
)
Verifier 'recherche sans accent ni casse : BIBLIOTHEQUE' (@(Find-MmiMods $synth 'BIBLIOTHEQUE').Count -eq 1)
Verifier 'recherche avec accent : bibliothèque' (@(Find-MmiMods $synth 'bibliothèque').Count -eq 1)
Verifier 'recherche sur le nom du fichier : biblio-1' (@(Find-MmiMods $synth 'biblio-1').Count -eq 1)
Verifier 'recherche vide : tout' (@(Find-MmiMods $synth '').Count -eq 2)
Verifier 'recherche sans resultat' (@(Find-MmiMods $synth 'zzz').Count -eq 0)
Verifier 'recherche reelle MEKANISM = mekanism (3 mods)' ((@(Find-MmiMods $mods 'MEKANISM').Count -eq 3) -and (@(Find-MmiMods $mods 'mekanism').Count -eq 3))

# 3. Calculs RAM
Verifier 'palier auto : 16 Go -> 6' ((Get-MmiAutoGB 16) -eq 6)
Verifier 'palier auto : 32 Go -> 10' ((Get-MmiAutoGB 32) -eq 10)
Verifier 'palier auto : 8 Go -> 4' ((Get-MmiAutoGB 8) -eq 4)
Verifier 'javaArgs 6 Go' ((Get-MmiJavaArgs 6) -eq '-Xms6G -Xmx6G -XX:+UseZGC -XX:+ZGenerational')

# 4. Ecriture sur une copie du profil
$sortie = Join-Path $PSScriptRoot 'sortie'
New-Item -ItemType Directory -Force -Path $sortie | Out-Null
$src = Join-Path $PSScriptRoot 'fixtures\launcher_profiles_exemple.json'
$copie = Join-Path $sortie 'launcher_profiles.json'
Copy-Item -LiteralPath $src -Destination $copie -Force
Remove-Item -LiteralPath "$copie.mmi-backup" -ErrorAction SilentlyContinue
$avant = Get-Content -LiteralPath $copie -Raw -Encoding UTF8 | ConvertFrom-Json

$n = Set-MmiProfileRam -Paths @($copie) -Gb 6
Verifier 'un fichier ecrit' ($n -eq 1)
Verifier 'sauvegarde .mmi-backup presente' (Test-Path -LiteralPath "$copie.mmi-backup")
Verifier 'sauvegarde identique a l original' ((Get-Content -LiteralPath "$copie.mmi-backup" -Raw) -eq (Get-Content -LiteralPath $src -Raw))

$apres = Get-Content -LiteralPath $copie -Raw -Encoding UTF8 | ConvertFrom-Json
Verifier 'javaArgs du profil MMI ecrit (6 Go, options ZGC)' ($apres.profiles.mmi.javaArgs -eq (Get-MmiJavaArgs 6))
Verifier 'profil MMI : nom et dossier conserves' (($apres.profiles.mmi.name -eq $avant.profiles.mmi.name) -and ($apres.profiles.mmi.gameDir -eq $avant.profiles.mmi.gameDir))

$ok = $true
foreach ($p in $avant.profiles.PSObject.Properties) {
    if ($p.Name -eq 'mmi') { continue }
    $a = $p.Value | ConvertTo-Json -Depth 32 -Compress
    $b = $apres.profiles.PSObject.Properties[$p.Name].Value | ConvertTo-Json -Depth 32 -Compress
    if ($a -ne $b) { $ok = $false }
}
Verifier 'autres profils inchanges' ($ok -and (@($apres.profiles.PSObject.Properties).Count -eq @($avant.profiles.PSObject.Properties).Count))
Verifier 'autres champs du JSON inchanges (settings, version)' ((($avant.settings | ConvertTo-Json -Compress) -eq ($apres.settings | ConvertTo-Json -Compress)) -and ($avant.version -eq $apres.version))

$n = Set-MmiProfileRam -Paths @($copie) -Gb 10
$apres2 = Get-Content -LiteralPath $copie -Raw -Encoding UTF8 | ConvertFrom-Json
Verifier 'nouvelle ecriture (10 Go) remplace la precedente' ($apres2.profiles.mmi.javaArgs -eq (Get-MmiJavaArgs 10))

# Profil MMI absent : refus, rien cree
$sansMmi = Join-Path $sortie 'sans_mmi.json'
$j = Get-Content -LiteralPath $src -Raw -Encoding UTF8 | ConvertFrom-Json
[void]$j.profiles.PSObject.Properties.Remove('mmi')
[IO.File]::WriteAllText($sansMmi, ($j | ConvertTo-Json -Depth 32), (New-Object Text.UTF8Encoding $false))
Remove-Item -LiteralPath "$sansMmi.mmi-backup" -ErrorAction SilentlyContinue
$refus = $false
try { [void](Set-MmiProfileRam -Paths @($sansMmi) -Gb 4) } catch { $refus = $true }
Verifier 'profil mmi absent : refus, pas de sauvegarde' ($refus -and -not (Test-Path -LiteralPath "$sansMmi.mmi-backup"))

# 5. Adresse du serveur
$txt = Join-Path $sortie 'serveur.txt'
Set-Content -LiteralPath $txt -Value '# commentaire', '' -Encoding UTF8
Verifier 'adresse : fichier avec seulement un commentaire = vide' ((Get-MmiServer $txt) -eq '')
Set-Content -LiteralPath $txt -Value '# commentaire', ' play.exemple.fr:25565 ' -Encoding UTF8
Verifier 'adresse : adresse:port lue' ((Get-MmiServer $txt) -eq 'play.exemple.fr:25565')
Set-Content -LiteralPath $txt -Value 'play.exemple.fr --demo' -Encoding UTF8
$refus = $false
try { [void](Get-MmiServer $txt) } catch { $refus = $true }
Verifier 'adresse invalide refusee' $refus
Verifier 'adresse : fichier absent = vide' ((Get-MmiServer (Join-Path $sortie 'absent.txt')) -eq '')
Verifier 'mmi_serveur.txt du depot lisible' ($null -ne (Get-MmiServer (Join-Path $racine 'mmi_serveur.txt')))

# 6. Bouton Jouer : profil (copie) et version derivee
$vBase = 'neoforge-21.1.262'
$dirBase = Join-Path $sortie "versions\$vBase"
New-Item -ItemType Directory -Force -Path $dirBase | Out-Null
[IO.File]::WriteAllText((Join-Path $dirBase "$vBase.json"), '{"id":"neoforge-21.1.262","type":"release","time":"2026-01-01T00:00:00+00:00","releaseTime":"2026-01-01T00:00:00+00:00","mainClass":"exemple.Main"}')
$derive = Join-Path $sortie 'versions\mmi-serveur\mmi-serveur.json'
Copy-Item -LiteralPath $src -Destination $copie -Force
Remove-Item -LiteralPath "$copie.mmi-backup" -ErrorAction SilentlyContinue

$n = Set-MmiProfilePlay -Paths @($copie) -Server 'play.exemple.fr:25565'
$p = (Get-Content -LiteralPath $copie -Raw -Encoding UTF8 | ConvertFrom-Json).profiles
$d = Get-Content -LiteralPath $derive -Raw -Encoding UTF8 | ConvertFrom-Json
Verifier 'Jouer : sauvegarde .mmi-backup avant ecriture' ((Get-Content -LiteralPath "$copie.mmi-backup" -Raw) -eq (Get-Content -LiteralPath $src -Raw))
Verifier 'Jouer : profil sur la version derivee' (($n -eq 1) -and ($p.mmi.lastVersionId -eq 'mmi-serveur'))
Verifier 'Jouer : profil MMI en tete (lastUsed le plus recent)' (([string]$p.mmi.lastUsed -gt [string]$p.autre.lastUsed) -and ([string]$p.mmi.lastUsed -gt [string]$p.'latest-release'.lastUsed))
Verifier 'Jouer : javaArgs conserves' ($p.mmi.javaArgs -eq $avant.profiles.mmi.javaArgs)
Verifier 'version derivee : inheritsFrom NeoForge' (($d.id -eq 'mmi-serveur') -and ($d.inheritsFrom -eq $vBase))
Verifier 'version derivee : quickPlayMultiplayer + adresse' (($d.arguments.game -join ' ') -eq '--quickPlayMultiplayer play.exemple.fr:25565')

[void](Set-MmiProfilePlay -Paths @($copie) -Server 'autre.exemple.fr')
$d = Get-Content -LiteralPath $derive -Raw -Encoding UTF8 | ConvertFrom-Json
Verifier 'Jouer une 2e fois : meme base, adresse mise a jour' (($d.inheritsFrom -eq $vBase) -and ($d.arguments.game[1] -eq 'autre.exemple.fr'))

[void](Set-MmiProfilePlay -Paths @($copie) -Server '')
$p = (Get-Content -LiteralPath $copie -Raw -Encoding UTF8 | ConvertFrom-Json).profiles
Verifier 'adresse vide : retour a la version NeoForge' ($p.mmi.lastVersionId -eq $vBase)

# 7. Detection du jeu ouvert (processus simules)
function Get-Process { }
function Get-CimInstance { [pscustomobject]@{ CommandLine = '"C:\x\javaw.exe" -cp a net.Main --gameDir C:\Users\Exemple\AppData\Roaming\.minecraft\modpacks\MMI' } }
Verifier 'javaw.exe du jeu MMI detecte' (Test-MmiGameRunning)
function Get-CimInstance { [pscustomobject]@{ CommandLine = '"C:\x\javaw.exe" -jar autre.jar' } }
Verifier 'autre javaw.exe ignore' (-not (Test-MmiGameRunning))
Remove-Item function:Get-Process, function:Get-CimInstance

# 8. Fenetre construite sans l'afficher (rien d'externe : jeu et launcher simules)
function Test-MmiGameRunning { $false }
function Open-MmiLauncher { $true }
$reglages = Join-Path $sortie 'reglages.json'
Remove-Item -LiteralPath $reglages -ErrorAction SilentlyContinue
Set-Content -LiteralPath $txt -Value '# vide' -Encoding UTF8
$fenetre = Build-MmiWindow -Mods $mods -ProfilePaths @($copie) -ServerPath $txt -SettingsPath $reglages
Verifier 'fenetre construite, non affichee' (-not $fenetre.IsVisible)
Verifier 'compteur au depart : 261 mods sur 261' ($script:Ui.Compte.Text -eq '261 mods sur 261')
$script:Ui.Recherche.Text = 'JEI'
Verifier 'recherche en direct : JEI filtre (moins de 261, au moins 1)' (($script:Ui.Liste.Items.Count -ge 1) -and ($script:Ui.Liste.Items.Count -lt 261))
$script:Ui.Recherche.Text = 'zzzz'
Verifier 'recherche sans resultat : 0 mods sur 261' ($script:Ui.Compte.Text -eq '0 mods sur 261')
$script:Ui.Recherche.Text = ''
Verifier 'recherche effacee : 261 lignes' ($script:Ui.Liste.Items.Count -eq 261)
Verifier 'mise a jour auto decochee par defaut' (-not $script:Ui.MajAuto.IsChecked)
$script:Ui.MajAuto.IsChecked = $true
$script:Ui.MajAuto.IsChecked = $false
Verifier 'choix de la case memorise' (-not (Get-MmiAutoUpdate $reglages))
function Get-MmiRemoteVersion { 'abc' }   # pas de reseau
$version = Join-Path $sortie '.mmi-version'
Set-Content -LiteralPath $version -Value 'abc'
Verifier 'version identique : a jour' (-not (Test-MmiOutdated $version))
Set-Content -LiteralPath $version -Value 'vieux'
Verifier 'version differente : pas a jour' (Test-MmiOutdated $version)
Verifier 'version jamais notee : pas a jour' (Test-MmiOutdated "$version.absent")
function Get-MmiRemoteVersion { '' }
Verifier 'GitHub injoignable : on laisse jouer' (-not (Test-MmiOutdated $version))
function Get-MmiRemoteVersion { 'abc' }
$script:VersionPath = $version
$demarrage = ${function:Start-MmiUpdate}
$script:majLancee = $false
function Start-MmiUpdate { $script:majLancee = $true }
function Confirm-MmiUpdate { $true }
Invoke-MmiPlay
Verifier 'Jouer pas a jour, oui : lance la mise a jour' $script:majLancee
$script:majLancee = $false
function Confirm-MmiUpdate { $false }
Invoke-MmiPlay
Verifier 'Jouer pas a jour, non : pas de mise a jour' (-not $script:majLancee)
${function:Start-MmiUpdate} = $demarrage
Verifier "clic Jouer : message de succes ($($script:Ui.Statut.Text))" ($script:Ui.Statut.Text -like '*Le launcher s*ouvre*')
Complete-MmiUpdate 1
Verifier 'echec de mise a jour : affiche, Jouer reste utilisable' (($script:Ui.Statut.Text -like '*a échoué*') -and $script:Ui.BtnJouer.IsEnabled)
Complete-MmiUpdate 3
Verifier 'pas d internet : message dedie' ($script:Ui.Statut.Text -like '*internet*')
$script:SelfHash = 'ancienne-version'
Complete-MmiUpdate 0
Verifier 'fenetre remplacee par la mise a jour : propose de la rouvrir' ($script:Ui.Statut.Text -like '*rouvre*')
function Test-MmiGameRunning { $true }
Start-MmiUpdate
Verifier 'jeu ouvert : mise a jour non lancee' (($null -eq $script:Maj) -and ($script:Ui.Statut.Text -like '*reportée*'))
$fenetre.Close()

# 9. Lancement reel avec -Test (construit la fenetre, n'affiche rien)
$sortieTest = & powershell -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $racine 'MMI-Interface.ps1') -Test -ProfilePaths $copie -SettingsPath $reglages
Verifier "lancement -Test sans erreur (code $LASTEXITCODE)" ($LASTEXITCODE -eq 0)
Write-Output $sortieTest

"---"
if ($script:echecs -eq 0) { 'TOUS LES TESTS OK'; exit 0 }
"$($script:echecs) ECHEC(S)"
exit 1
