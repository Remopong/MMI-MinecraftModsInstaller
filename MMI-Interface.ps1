param(
    [switch]$Test,
    [switch]$Update,   # processus enfant : mise a jour via setup.ps1
    [string]$ModpackPath = (Join-Path $PSScriptRoot 'modpack.json'),
    [string]$ModInfosPath = (Join-Path $PSScriptRoot 'mods_infos.json'),
    [string[]]$ProfilePaths = @(
        (Join-Path $env:APPDATA '.minecraft\launcher_profiles.json'),
        (Join-Path $env:APPDATA '.minecraft\launcher_profiles_microsoft_store.json')
    ),
    [string]$ServerPath = (Join-Path $PSScriptRoot 'mmi_serveur.txt'),
    [string]$SettingsPath = (Join-Path $env:APPDATA 'mmi-interface.json')
)

# Mise a jour. Sans internet, setup.ps1 se rabat sur les fichiers locaux (peut-etre plus vieux que
# le pack installe) : on verifie donc GitHub avant de le lancer. Code 3 = pas d'internet.
if ($Update -and $MyInvocation.InvocationName -ne '.') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        $null = Invoke-WebRequest -UseBasicParsing -Method Head -TimeoutSec 20 -Uri 'https://raw.githubusercontent.com/Remopong/MMI-MinecraftModsInstaller/main/modpack.json'
    } catch { exit 3 }
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'setup.ps1')
    exit $LASTEXITCODE
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Net.Http
Remove-TypeData System.Array -ErrorAction SilentlyContinue   # evite un bug JSON de PowerShell 5.1 (comme setup.ps1)

# Texte normalise pour la recherche : sans accents, sans casse
function Get-MmiSearchKey([string]$Text) {
    $sb = New-Object Text.StringBuilder
    foreach ($c in $Text.Normalize([Text.NormalizationForm]::FormD).ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($c)
        }
    }
    return $sb.ToString().ToLowerInvariant()
}

# modpack.json (source de verite) + descriptions (mods_infos.json, optionnel, cle = nom du fichier)
function Get-MmiMods {
    param([string]$ModpackPath, [string]$ModInfosPath)
    $pack = Get-Content -LiteralPath $ModpackPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $desc = @{}
    if ($ModInfosPath -and (Test-Path -LiteralPath $ModInfosPath)) {
        foreach ($i in (Get-Content -LiteralPath $ModInfosPath -Raw -Encoding UTF8 | ConvertFrom-Json)) {
            if ($i.description) { $desc[[string]$i.file] = [string]$i.description }
        }
    }
    foreach ($m in $pack.mods) {
        [pscustomobject]@{ Name = [string]$m.name; File = [string]$m.file; Url = [string]$m.url; Description = $desc[[string]$m.file] }
    }
}

function Find-MmiMods {
    param($Mods, [string]$Query)
    $q = Get-MmiSearchKey $Query.Trim()
    @($Mods | Where-Object { (Get-MmiSearchKey ("$($_.Name) $($_.File)")).Contains($q) })
}

# Memes paliers que setup.ps1 (lignes 288-289)
function Get-MmiRamGB { [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB) }
function Get-MmiAutoGB([int]$RamGB) {
    if ($RamGB -ge 30) { 10 } elseif ($RamGB -ge 15) { 6 } elseif ($RamGB -ge 7) { 4 } else { 2 }
}
function Get-MmiJavaArgs([int]$Gb) { "-Xms${Gb}G -Xmx${Gb}G -XX:+UseZGC -XX:+ZGenerational -XX:+DisableExplicitGC -XX:+ParallelRefProcEnabled" }

# Launcher ou jeu ouvert : on n'ecrit pas le profil (javaw.exe du jeu = ligne de commande avec modpacks\MMI)
function Test-MmiGameRunning {
    if (Get-Process -Name 'MinecraftLauncher', 'Minecraft' -ErrorAction SilentlyContinue) { return $true }
    $java = Get-CimInstance Win32_Process -Filter "Name = 'javaw.exe'" -ErrorAction SilentlyContinue
    return [bool](@($java | Where-Object { $_.CommandLine -like '*modpacks\MMI*' }).Count)
}

function Get-MmiProfileArgs {
    param([string[]]$Paths)
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $mmi = (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).profiles.PSObject.Properties['mmi']
        if ($mmi) { return [string]$mmi.Value.javaArgs }
    }
    return ''
}

function Read-MmiProfileFile([string]$Path) {
    $lp = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $lp.profiles.PSObject.Properties['mmi']) { throw "Profil 'mmi' absent de $Path : clique d'abord sur « Installer / mettre à jour »." }
    return $lp
}

# Sauvegarde .mmi-backup puis ecriture
function Save-MmiProfileFile([string]$Path, $Json) {
    Copy-Item -LiteralPath $Path -Destination "$Path.mmi-backup" -Force
    [IO.File]::WriteAllText($Path, ($Json | ConvertTo-Json -Depth 32), (New-Object Text.UTF8Encoding $false))
}

# Ecrit javaArgs (RAM + options Java) dans le profil 'mmi'. Retourne le nombre de fichiers ecrits.
function Set-MmiProfileRam {
    param([string[]]$Paths, [int]$Gb)
    $jvm = Get-MmiJavaArgs $Gb
    $ecrits = 0
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $lp = Read-MmiProfileFile $p
        Add-Member -InputObject $lp.profiles.mmi -NotePropertyName javaArgs -NotePropertyValue $jvm -Force
        Save-MmiProfileFile $p $lp
        $ecrits++
    }
    return $ecrits
}

# mmi_serveur.txt : adresse du serveur, puis lignes facultatives cle=valeur (curseforge_cle, discord_webhook).
# Adresse : 1re ligne non vide qui n'est ni un commentaire ni cle=valeur. '' = pas de connexion directe.
function Get-MmiServer([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    foreach ($l in Get-Content -LiteralPath $Path -Encoding UTF8) {
        $a = $l.Trim()
        if (-not $a -or $a.StartsWith('#') -or $a -match '^\w+\s*=') { continue }
        if ($a -notmatch '^[A-Za-z0-9._\-]+(:\d{1,5})?$') { throw "Adresse invalide dans mmi_serveur.txt : $a" }
        return $a
    }
    return ''
}
function Get-MmiConfig([string]$Path, [string]$Cle) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    foreach ($l in Get-Content -LiteralPath $Path -Encoding UTF8) {
        if ($l.Trim() -match "^$Cle\s*=\s*(.+)$") { return $Matches[1] }
    }
    return ''
}
function Get-MmiWebhook([string]$Path) {
    $url = Get-MmiConfig $Path 'discord_webhook'
    if ($url -match '^https://(\w+\.)?discord(app)?\.com/api/webhooks/\d+/[\w\-]+$') { return $url }
    return ''
}

# Fichier recu par la commande /mmi de Discord : le plus recent de Telechargements remplace le local s'il est plus neuf.
# Le navigateur numerote les doublons (« mmi_serveur (1).txt »), d'ou le joker.
function Import-MmiServeur([string]$Path, [string]$Dossier) {
    if (-not $Dossier) { return }
    try {
        $recu = Get-ChildItem -Path (Join-Path $Dossier 'mmi_serveur*.txt') -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $recu) { return }
        if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path).LastWriteTime -ge $recu.LastWriteTime) { return }
        if (Get-MmiServer $recu.FullName) { Copy-Item -LiteralPath $recu.FullName -Destination $Path -Force }
    } catch { Write-Host "mmi_serveur.txt de Téléchargements ignoré : $($_.Exception.Message)" }
}

# Met le profil MMI en tete (lastUsed). Avec une adresse : version derivee 'mmi-serveur' (inheritsFrom
# NeoForge) qui ajoute --quickPlayMultiplayer. Sans adresse : retour a la version NeoForge.
# setup.ps1 reecrit lastVersionId a chaque mise a jour : c'est pourquoi « Jouer » le repose a chaque fois.
function Set-MmiProfilePlay {
    param([string[]]$Paths, [string]$Server)
    $ecrits = 0
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $lp = Read-MmiProfileFile $p
        $mmi = $lp.profiles.mmi
        $versions = Join-Path (Split-Path -Parent $p) 'versions'
        $derive = Join-Path $versions 'mmi-serveur\mmi-serveur.json'
        $base = [string]$mmi.lastVersionId
        if ($base -eq 'mmi-serveur') {
            if (-not (Test-Path -LiteralPath $derive)) { throw "Version du jeu introuvable : clique sur « Installer / mettre à jour »." }
            $base = [string](Get-Content -LiteralPath $derive -Raw -Encoding UTF8 | ConvertFrom-Json).inheritsFrom
        }
        $version = $base
        if ($Server) {
            $parentJson = Join-Path $versions "$base\$base.json"
            if (-not (Test-Path -LiteralPath $parentJson)) { throw "NeoForge n'est pas installé : clique sur « Installer / mettre à jour »." }
            $parent = Get-Content -LiteralPath $parentJson -Raw -Encoding UTF8 | ConvertFrom-Json
            $json = [ordered]@{
                id           = 'mmi-serveur'
                inheritsFrom = $base
                type         = 'release'
                time         = [string]$parent.time
                releaseTime  = [string]$parent.releaseTime
                mainClass    = [string]$parent.mainClass
                arguments    = [ordered]@{ game = @('--quickPlayMultiplayer', $Server); jvm = @() }
            }
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $derive) | Out-Null
            [IO.File]::WriteAllText($derive, ($json | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
            $version = 'mmi-serveur'
        }
        Add-Member -InputObject $mmi -NotePropertyName lastVersionId -NotePropertyValue $version -Force
        Add-Member -InputObject $mmi -NotePropertyName lastUsed -NotePropertyValue ((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')) -Force
        Save-MmiProfileFile $p $lp
        $ecrits++
    }
    return $ecrits
}

# Ouvre le launcher officiel (Microsoft Store ou installateur classique)
function Open-MmiLauncher {
    $app = Get-StartApps | Where-Object { $_.Name -eq 'Minecraft Launcher' } | Select-Object -First 1
    if ($app) { Start-Process "shell:AppsFolder\$($app.AppID)"; return $true }
    $exe = Join-Path ${env:ProgramFiles(x86)} 'Minecraft Launcher\MinecraftLauncher.exe'
    if (Test-Path -LiteralPath $exe) { Start-Process $exe; return $true }
    return $false
}

# Choix memorises du joueur (majAuto, pseudo)
function Get-MmiReglage([string]$Path, [string]$Nom) {
    try {
        if (Test-Path -LiteralPath $Path) { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).$Nom }
    } catch { }
    return $null
}
function Set-MmiReglage([string]$Path, [string]$Nom, $Valeur) {
    $r = $null
    try { if (Test-Path -LiteralPath $Path) { $r = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } } catch { }
    if (-not $r) { $r = [pscustomobject]@{} }
    Add-Member -InputObject $r -NotePropertyName $Nom -NotePropertyValue $Valeur -Force
    [IO.File]::WriteAllText($Path, ($r | ConvertTo-Json))
}

# Case « mise a jour a l'ouverture » (decochee tant que le joueur n'a rien choisi)
function Get-MmiAutoUpdate([string]$Path) { [bool](Get-MmiReglage $Path 'majAuto') }
function Set-MmiAutoUpdate([string]$Path, [bool]$Actif) { Set-MmiReglage $Path 'majAuto' $Actif }

# ---- Trouver des mods (Modrinth, CurseForge) et les proposer ----------------

$script:ParPage = 20

function Get-MmiVersionJeu([string]$ModpackPath) {
    $pack = Get-Content -LiteralPath $ModpackPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $pack.minecraft -or -not $pack.neoforge) { throw 'modpack.json : version de Minecraft ou de NeoForge absente.' }
    return [string]$pack.minecraft
}

# Le pack est toujours NeoForge (champ neoforge de modpack.json)
function Get-MmiUrlModrinth([string]$Version, [string]$Texte, [int]$Debut) {
    $facets = '[["versions:{0}"],["categories:neoforge"],["project_type:mod"]]' -f $Version
    return "https://api.modrinth.com/v2/search?query=$([Uri]::EscapeDataString($Texte))&facets=$([Uri]::EscapeDataString($facets))&limit=$($script:ParPage)&offset=$Debut"
}
# gameId 432 = Minecraft, classId 6 = mods, modLoaderType 6 = NeoForge, sortField 2 = popularite
function Get-MmiUrlCurseForge([string]$Version, [string]$Texte, [int]$Debut) {
    return "https://api.curseforge.com/v1/mods/search?gameId=432&classId=6&gameVersion=$([Uri]::EscapeDataString($Version))&modLoaderType=6&sortField=2&sortOrder=desc&searchFilter=$([Uri]::EscapeDataString($Texte))&pageSize=$($script:ParPage)&index=$Debut"
}

# Nom comparable d'un site a l'autre : « FerriteCore ((Neo)Forge) » = « ferritecore »
function Get-MmiCle([string]$Nom) {
    $crochets = '\([^()]*\)|\[[^\[\]]*\]'
    $n = $Nom
    while ($n -match $crochets) { $n = $n -replace $crochets, '' }
    if (-not $n.Trim()) { $n = $Nom }
    return (Get-MmiSearchKey $n) -replace '[^\p{L}\p{Nd}]', ''
}
# Mods du pack : noms, plus l'identifiant Modrinth quand l'adresse du fichier le contient
function Get-MmiClesPack($Mods) {
    $cles = @{}
    foreach ($m in $Mods) {
        $cles[(Get-MmiCle $m.Name)] = $true
        if ($m.Url -match '^https://cdn\.modrinth\.com/data/([^/]+)/') { $cles["modrinth:$($Matches[1])"] = $true }
    }
    return $cles
}

function New-MmiResultat([string]$Nom, [string]$Description, [string]$Icone, [string]$Lien, [string]$Id, $Pack) {
    $present = $Pack.ContainsKey((Get-MmiCle $Nom)) -or $Pack.ContainsKey($Id)
    [pscustomobject]@{
        Nom = $Nom; Description = $Description; Lien = $Lien
        Icone = $(if ($Icone -match '^https://') { $Icone } else { $null })
        Action = $(if ($present) { 'Déjà installé' } else { 'Proposer' }); Libre = -not $present
    }
}
function Read-MmiModrinth([string]$Json, $Pack) {
    $r = $Json | ConvertFrom-Json
    [pscustomobject]@{ Total = [int]$r.total_hits; Mods = @(foreach ($h in $r.hits) {
        New-MmiResultat $h.title $h.description $h.icon_url "https://modrinth.com/mod/$([Uri]::EscapeDataString($h.slug))" "modrinth:$($h.project_id)" $Pack
    }) }
}
function Read-MmiCurseForge([string]$Json, $Pack) {
    $r = $Json | ConvertFrom-Json
    # L'API refuse index + pageSize > 10000. Un mod sans nom est note « project-<id> » dans modpack.json.
    [pscustomobject]@{ Total = [math]::Min([int]$r.pagination.totalCount, 10000); Mods = @(foreach ($h in $r.data) {
        New-MmiResultat $h.name $h.summary $h.logo.thumbnailUrl "https://www.curseforge.com/minecraft/mc-mods/$([Uri]::EscapeDataString($h.slug))" "project$($h.id)" $Pack
    }) }
}

# Corps envoye au webhook ; format lu par DiscordBot\bot.py (proposition_webhook)
function New-MmiMessage([string]$Mod, [string]$Lien, [string]$Pseudo) {
    if ($Mod.Length -gt 100) { $Mod = $Mod.Substring(0, 100) }
    $ligne = @{ mmi_proposition = [ordered]@{ mod = $Mod; lien = $Lien; pseudo = $Pseudo } } | ConvertTo-Json -Compress
    return [ordered]@{ content = $ligne; allowed_mentions = @{ parse = @() } } | ConvertTo-Json -Compress -Depth 4
}

# Requete sans figer la fenetre : un minuteur surveille la tache, puis appelle la fonction $Fin (objet, texte, erreur)
function Start-MmiRequete([string]$Methode, [string]$Url, [hashtable]$Entetes, [string]$Corps, [string]$Fin, $Objet) {
    $req = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Methode), $Url)
    [void]$req.Headers.TryAddWithoutValidation('User-Agent', 'modpack-interface/1.0')
    foreach ($k in $Entetes.Keys) { [void]$req.Headers.TryAddWithoutValidation($k, [string]$Entetes[$k]) }
    if ($Corps) { $req.Content = [Net.Http.StringContent]::new($Corps, [Text.Encoding]::UTF8, 'application/json') }
    [void]$script:Requetes.Add([pscustomobject]@{ Tache = $script:Http.SendAsync($req); Fin = $Fin; Objet = $Objet })
    $script:TimerReseau.Start()
}
function Get-MmiErreurHttp([int]$Code) {
    if ($Code -lt 400) { return '' }
    if ($Code -eq 429) { return 'Trop de demandes : attends une minute, puis réessaie.' }
    if ($Code -in 401, 403, 404) { return "Accès refusé (code $Code) : préviens l'hôte du serveur." }
    return "Le site a répondu une erreur (code $Code) : réessaie plus tard."
}
function Complete-MmiRequetes {
    foreach ($r in $script:Requetes.ToArray()) {
        if (-not $r.Tache.IsCompleted) { continue }
        $script:Requetes.Remove($r)
        $texte = ''
        if ($r.Tache.Status -eq 'RanToCompletion') {
            $erreur = Get-MmiErreurHttp ([int]$r.Tache.Result.StatusCode)
            $texte = $r.Tache.Result.Content.ReadAsStringAsync().Result
        } else {
            $erreur = 'Pas de réponse : vérifie ta connexion internet, puis réessaie.'
        }
        & $r.Fin $r.Objet $texte $erreur
    }
    if ($script:Requetes.Count -eq 0) { $script:TimerReseau.Stop() }
}

# Vrai seulement si GitHub repond ET que le commit installe (note par setup.ps1) est different :
# sans internet, on laisse jouer.
function Test-MmiOutdated([string]$VersionPath) {
    $distant = Get-MmiRemoteVersion
    if (-not $distant) { return $false }
    $local = ''
    try { $local = (Get-Content -LiteralPath $VersionPath -Raw -ErrorAction Stop).Trim() } catch { }
    return $local -ne $distant
}
function Get-MmiRemoteVersion {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        return [string](Invoke-RestMethod -UseBasicParsing -TimeoutSec 5 -Uri 'https://api.github.com/repos/Remopong/MMI-MinecraftModsInstaller/commits/main').sha
    } catch { return '' }
}
function Confirm-MmiUpdate {
    $texte = "Ton pack n'est pas à la dernière version. Mettre à jour maintenant ?`n(Sans la mise à jour, le serveur risque de te refuser.)"
    return [Windows.MessageBox]::Show($texte, 'MMI', 'YesNo', 'Question') -eq 'Yes'
}

# ---- Fenetre ---------------------------------------------------------------

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="MMI - Installateur du modpack" Width="760" Height="700" ResizeMode="CanMinimize"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="14" Foreground="#E8E6F0">
  <Window.Background>
    <RadialGradientBrush Center="0.1,0" GradientOrigin="0.1,0" RadiusX="1" RadiusY="0.8">
      <GradientStop Color="#3B1D73" Offset="0"/>
      <GradientStop Color="#1A1724" Offset="0.65"/>
      <GradientStop Color="#0B0A10" Offset="1"/>
    </RadialGradientBrush>
  </Window.Background>
  <Window.Resources>
    <LinearGradientBrush x:Key="Violet" StartPoint="0,0" EndPoint="1,0.4">
      <GradientStop Color="#6D28D9" Offset="0"/>
      <GradientStop Color="#A855F7" Offset="0.55"/>
      <GradientStop Color="#D946EF" Offset="1"/>
    </LinearGradientBrush>

    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#DDD6FE"/>
      <Setter Property="Background" Value="#2A1F4A"/>
      <Setter Property="BorderBrush" Value="#5B4A8A"/>
      <Setter Property="Padding" Value="16,9"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="12" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="#C084FC"/>
                <Setter TargetName="b" Property="Effect">
                  <Setter.Value><DropShadowEffect Color="#D946EF" BlurRadius="22" ShadowDepth="0" Opacity="0.8"/></Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#9D97B5"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="b" CornerRadius="10" Padding="26,9" Margin="0,0,6,8" Background="#121018">
              <ContentPresenter ContentSource="Header" HorizontalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="b" Property="Background" Value="{StaticResource Violet}"/>
                <Setter Property="Foreground" Value="White"/>
                <Setter Property="FontWeight" Value="Bold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#121018"/>
      <Setter Property="BorderBrush" Value="#373149"/>
      <Setter Property="CaretBrush" Value="White"/>
      <Setter Property="Padding" Value="8"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E8E6F0"/>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E8E6F0"/>
      <Setter Property="Margin" Value="0,5"/>
    </Style>
    <Style TargetType="GridViewColumnHeader">
      <Setter Property="Foreground" Value="#A78BFA"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="GridViewColumnHeader">
            <Border Background="#1A1724" BorderBrush="#2A2638" BorderThickness="0,0,0,1" Padding="8,6">
              <ContentPresenter/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ListViewItem">
      <Setter Property="Foreground" Value="#E8E6F0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListViewItem">
            <Border x:Name="b" Background="Transparent" Padding="2,5">
              <GridViewRowPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#2A1F4A"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="#6D28D9"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <DockPanel>
    <Border DockPanel.Dock="Top" Padding="24,18" Background="{StaticResource Violet}">
      <TextBlock Text="✨ MMI · Installateur du modpack" FontSize="22" FontWeight="ExtraBold" Foreground="White"/>
    </Border>
    <TabControl Background="Transparent" BorderThickness="0" Margin="16,14,16,16">

      <TabItem Header="🚀 Jouer">
        <DockPanel Margin="8">
          <StackPanel DockPanel.Dock="Top">
            <Button x:Name="BtnJouer" Content="▶  Jouer" FontSize="24" FontWeight="ExtraBold" Foreground="White" Padding="18" Background="{StaticResource Violet}">
              <Button.Effect><DropShadowEffect Color="#A855F7" BlurRadius="30" ShadowDepth="0" Opacity="0.7"/></Button.Effect>
            </Button>
            <CheckBox x:Name="MajAuto" Margin="0,18,0,10" Content="🔄 Mettre à jour automatiquement à l'ouverture de cette fenêtre"/>
            <Border Background="#241B40" BorderBrush="#5B4A8A" BorderThickness="1" CornerRadius="14" Padding="16,12">
              <TextBlock x:Name="Statut" TextWrapping="Wrap" Text="Prêt."/>
            </Border>
            <Button x:Name="BtnMaj" Margin="0,12" HorizontalAlignment="Left" Content="⚡ Installer / mettre à jour"/>
          </StackPanel>
          <TextBox x:Name="Journal" IsReadOnly="True" FontFamily="Consolas" FontSize="12" Foreground="#C4B5FD" Background="#08070C" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/>
        </DockPanel>
      </TabItem>

      <TabItem Header="🧩 Mes mods">
        <DockPanel Margin="8">
          <TextBlock DockPanel.Dock="Top" Text="🔎 Rechercher un mod :" Margin="0,0,0,4"/>
          <TextBox x:Name="Recherche" DockPanel.Dock="Top"/>
          <TextBlock x:Name="Compte" DockPanel.Dock="Top" Foreground="#9D97B5" FontSize="12" Margin="0,6"/>
          <Button x:Name="Ouvrir" DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="🌐 Ouvrir la page du mod" IsEnabled="False"/>
          <TextBox x:Name="Description" DockPanel.Dock="Bottom" Height="60" Margin="0,8" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/>
          <ListView x:Name="Liste" Background="#121018" BorderBrush="#373149">
            <ListView.View>
              <GridView>
                <GridViewColumn Header="Nom" Width="300" DisplayMemberBinding="{Binding Name}"/>
                <GridViewColumn Header="Fichier" Width="340" DisplayMemberBinding="{Binding File}"/>
              </GridView>
            </ListView.View>
          </ListView>
        </DockPanel>
      </TabItem>

      <TabItem Header="🔎 Trouver des mods">
        <DockPanel x:Name="PanneauTrouver" Margin="8">
          <DockPanel DockPanel.Dock="Top">
            <Button x:Name="BtnTrouver" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Rechercher"/>
            <TextBox x:Name="Trouver"/>
          </DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="0,6">
            <RadioButton x:Name="SrcModrinth" Content="Modrinth" IsChecked="True" VerticalAlignment="Center"/>
            <RadioButton x:Name="SrcCurseForge" Content="CurseForge" Margin="16,5" VerticalAlignment="Center"/>
            <TextBox x:Name="Pseudo" DockPanel.Dock="Right" Width="150" MaxLength="16" Padding="6,4"/>
            <TextBlock Text="Ton pseudo Minecraft :" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0"/>
          </DockPanel>
          <TextBlock x:Name="EtatTrouver" DockPanel.Dock="Top" TextWrapping="Wrap" Margin="0,0,0,8"/>
          <Button x:Name="BtnPlus" DockPanel.Dock="Bottom" Margin="0,8,0,0" HorizontalAlignment="Center" Content="Voir plus" Visibility="Collapsed"/>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <ItemsControl x:Name="Resultats">
              <ItemsControl.ItemTemplate>
                <DataTemplate>
                  <Border Background="#121018" CornerRadius="10" Padding="10" Margin="0,0,8,6">
                    <DockPanel>
                      <Image DockPanel.Dock="Left" Width="44" Height="44" Margin="0,0,10,0" Source="{Binding Icone}"/>
                      <Button DockPanel.Dock="Right" Tag="proposer" Padding="12,6" Margin="8,0,0,0" VerticalAlignment="Center" Content="{Binding Action}" IsEnabled="{Binding Libre}"/>
                      <Button DockPanel.Dock="Right" Tag="page" Padding="12,6" Margin="8,0,0,0" VerticalAlignment="Center" Content="🌐 Page"/>
                      <StackPanel VerticalAlignment="Center">
                        <TextBlock Text="{Binding Nom}" FontWeight="Bold" TextTrimming="CharacterEllipsis"/>
                        <TextBlock Text="{Binding Description}" FontSize="12" Foreground="#9D97B5" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="34"/>
                      </StackPanel>
                    </DockPanel>
                  </Border>
                </DataTemplate>
              </ItemsControl.ItemTemplate>
            </ItemsControl>
          </ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="⚙️ Réglages">
        <StackPanel Margin="8">
          <TextBlock x:Name="TitreRam" Margin="0,0,0,8"/>
          <RadioButton x:Name="R0" Tag="0" IsChecked="True"/>
          <RadioButton x:Name="R4" Tag="4" Content="🍃 Léger : 4 Go"/>
          <RadioButton x:Name="R6" Tag="6" Content="⚖️ Standard : 6 Go"/>
          <RadioButton x:Name="R10" Tag="10" Content="🐘 Large : 10 Go"/>
          <TextBlock x:Name="Alerte" Foreground="#FB7185" Text="⚠️ Trop de mémoire pour ce PC : Windows va ralentir." Visibility="Collapsed"/>
          <TextBlock x:Name="Actuel" Margin="0,16" Foreground="#9D97B5" FontSize="12" TextWrapping="Wrap"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnAppliquer" Content="✅ Appliquer"/>
            <Button x:Name="BtnReset" Margin="10,0,0,0" Content="↩️ Remettre les réglages recommandés"/>
          </StackPanel>
          <TextBlock x:Name="Etat" Margin="0,16" TextWrapping="Wrap" Text="Ferme le launcher avant d'appliquer."/>
        </StackPanel>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@

function Set-MmiStatus([string]$Texte, [string]$Couleur = '#E8E6F0') {
    $script:Ui.Statut.Text = $Texte
    $script:Ui.Statut.Foreground = $Couleur
}

function Set-MmiEtat([string]$Texte, [string]$Couleur) {
    $script:Ui.Etat.Text = $Texte
    $script:Ui.Etat.Foreground = $Couleur
}

function Update-MmiList {
    $liste = @(Find-MmiMods $script:Mods $script:Ui.Recherche.Text)
    $script:Ui.Liste.ItemsSource = $liste
    $script:Ui.Compte.Text = "$($liste.Count) mods sur $($script:Mods.Count)"
    $script:Ui.Description.Text = ''
    $script:Ui.Ouvrir.IsEnabled = $false
}

function Open-MmiModPage {
    $url = [string]$script:Ui.Liste.SelectedItem.Url
    if ($url -match '^https://') { Start-Process $url }
}

function Set-MmiEtatTrouver([string]$Texte, [string]$Couleur = '#E8E6F0') {
    $script:Ui.EtatTrouver.Text = $Texte
    $script:Ui.EtatTrouver.Foreground = $Couleur
}

# Nouvelle recherche, ou page suivante (-Suite) de la recherche affichee
function Start-MmiTrouver([switch]$Suite) {
    Import-MmiServeur $script:ServerPath $script:Downloads
    if (-not $Suite) {
        $script:Trouves.Clear()
        $script:Recherche = [pscustomobject]@{
            Texte = $script:Ui.Trouver.Text.Trim(); CurseForge = [bool]$script:Ui.SrcCurseForge.IsChecked; Debut = 0
        }
    }
    $r = $script:Recherche
    $script:Ui.BtnPlus.Visibility = 'Collapsed'
    $entetes = @{}
    if ($r.CurseForge) {
        $cle = Get-MmiConfig $script:ServerPath 'curseforge_cle'
        if (-not $cle) {
            Set-MmiEtatTrouver "La recherche CurseForge n'est pas activée sur ce PC (clé absente de mmi_serveur.txt). Utilise Modrinth." '#FBBF24'
            return
        }
        $entetes['x-api-key'] = $cle
        $url = Get-MmiUrlCurseForge $script:VersionJeu $r.Texte $r.Debut
    } else {
        $url = Get-MmiUrlModrinth $script:VersionJeu $r.Texte $r.Debut
    }
    Set-MmiEtatTrouver '⏳ Recherche en cours...' '#C4B5FD'
    Start-MmiRequete 'GET' $url $entetes '' 'Complete-MmiTrouver' $r
}

function Complete-MmiTrouver($Demande, [string]$Texte, [string]$Erreur) {
    if (-not [object]::ReferenceEquals($Demande, $script:Recherche)) { return }   # une recherche plus recente est partie
    if (-not $Erreur) {
        try {
            $pack = Get-MmiClesPack $script:Mods
            $page = if ($Demande.CurseForge) { Read-MmiCurseForge $Texte $pack } else { Read-MmiModrinth $Texte $pack }
        } catch { $Erreur = 'Réponse illisible du site : réessaie plus tard.' }
    }
    if ($Erreur) {
        Set-MmiEtatTrouver "❌ $Erreur" '#FB7185'
        if ($Demande.Debut -gt 0) { $script:Ui.BtnPlus.Visibility = 'Visible' }
        return
    }
    foreach ($m in $page.Mods) {
        if ($script:Proposes.ContainsKey($m.Lien)) { $m.Action = 'Proposé'; $m.Libre = $false }
        $script:Trouves.Add($m)
    }
    $Demande.Debut += $script:ParPage
    if ($Demande.Debut -lt $page.Total) { $script:Ui.BtnPlus.Visibility = 'Visible' }
    Set-MmiEtatTrouver $(if ($script:Trouves.Count) { "$($script:Trouves.Count) mods affichés sur $($page.Total) (NeoForge $($script:VersionJeu))" } else { 'Aucun mod trouvé pour cette version.' })
}

function Send-MmiProposition($Mod) {
    if (-not $Mod.Libre) { return }
    Import-MmiServeur $script:ServerPath $script:Downloads
    $webhook = Get-MmiWebhook $script:ServerPath
    if (-not $webhook) {
        Set-MmiEtatTrouver "L'envoi des propositions n'est pas activé sur ce PC : demande à l'hôte le fichier mmi_serveur.txt à jour." '#FBBF24'
        return
    }
    $pseudo = $script:Ui.Pseudo.Text.Trim()
    if ($pseudo -notmatch '^[A-Za-z0-9_]{3,16}$') {
        Set-MmiEtatTrouver 'Écris ton pseudo Minecraft à droite (3 à 16 lettres, chiffres ou _), puis reclique sur Proposer.' '#FBBF24'
        [void]$script:Ui.Pseudo.Focus()
        return
    }
    try { Set-MmiReglage $script:SettingsPath 'pseudo' $pseudo } catch { }   # non memorise : redemande la prochaine fois
    $Mod.Action = 'Envoi...'; $Mod.Libre = $false   # bloque le double clic
    $script:Proposes[$Mod.Lien] = $true
    $script:Ui.Resultats.Items.Refresh()
    Start-MmiRequete 'POST' $webhook @{} (New-MmiMessage $Mod.Nom $Mod.Lien $pseudo) 'Complete-MmiProposition' $Mod
}

function Complete-MmiProposition($Mod, [string]$Texte, [string]$Erreur) {
    if ($Erreur) {
        $script:Proposes.Remove($Mod.Lien)
        $Mod.Action = 'Proposer'; $Mod.Libre = $true
        Set-MmiEtatTrouver "❌ « $($Mod.Nom) » n'a pas été envoyé. $Erreur" '#FB7185'
    } else {
        $Mod.Action = 'Proposé'
        Set-MmiEtatTrouver "✅ « $($Mod.Nom) » a été envoyé sur Discord." '#4ADE80'
    }
    $script:Ui.Resultats.Items.Refresh()
}

function Get-MmiChoixGb {
    foreach ($r in $script:Ui.Radios) {
        if ($r.IsChecked) {
            $t = [int]$r.Tag
            if ($t -eq 0) { return Get-MmiAutoGB $script:Ram }
            return $t
        }
    }
}

function Update-MmiAlerte {
    $script:Ui.Alerte.Visibility = if ((Get-MmiChoixGb) -gt ($script:Ram - 4)) { 'Visible' } else { 'Collapsed' }
}

function Update-MmiActuel {
    try {
        $a = Get-MmiProfileArgs $script:ProfilePaths
        $script:Ui.Actuel.Text = "Réglage actuel (profil MMI) : " + $(if ($a) { $a } else { 'aucun' })
    } catch {
        $script:Ui.Actuel.Text = "Réglage actuel : lecture impossible ($($_.Exception.Message))"
    }
}

# Boutons grises pendant la mise a jour, reglages grises sans profil
function Update-MmiButtons {
    $libre = -not $script:Maj
    $profil = [bool](@($script:ProfilePaths | Where-Object { Test-Path -LiteralPath $_ }).Count)
    $script:Ui.BtnJouer.IsEnabled = $libre
    $script:Ui.BtnMaj.IsEnabled = $libre
    $script:Ui.BtnAppliquer.IsEnabled = $libre -and $profil
    $script:Ui.BtnReset.IsEnabled = $libre -and $profil
}

function Invoke-MmiApply {
    if (Test-MmiGameRunning) { Set-MmiEtat 'Ferme le launcher Minecraft et le jeu, puis réessaie.' '#FB7185'; return }
    try {
        $gb = Get-MmiChoixGb
        $n = Set-MmiProfileRam -Paths $script:ProfilePaths -Gb $gb
        if ($n -eq 0) { Set-MmiEtat "Aucun profil trouvé : clique d'abord sur « Installer / mettre à jour »." '#FB7185'; return }
        Set-MmiEtat "✅ C'est réglé : $gb Go de mémoire pour le jeu." '#4ADE80'
        Update-MmiActuel
    } catch {
        Set-MmiEtat "Échec : $($_.Exception.Message)" '#FB7185'
    }
}

function Invoke-MmiPlay {
    if (Test-MmiGameRunning) { Set-MmiStatus 'Le launcher ou le jeu est déjà ouvert. Ferme-le, puis clique sur Jouer.' '#FBBF24'; return }
    Import-MmiServeur $script:ServerPath $script:Downloads
    try {
        if ((Test-MmiOutdated $script:VersionPath) -and (Confirm-MmiUpdate)) { Start-MmiUpdate; return }
        $serveur = ''; $avis = ''
        try { $serveur = Get-MmiServer $script:ServerPath } catch { $avis = " ($($_.Exception.Message))" }
        $n = Set-MmiProfilePlay -Paths $script:ProfilePaths -Server $serveur
        if ($n -eq 0) { Set-MmiStatus "Le pack n'est pas encore installé : clique sur « Installer / mettre à jour »." '#FB7185'; return }
        $suite = if ($serveur) { 'clique sur JOUER : tu arriveras directement sur le serveur.' } else { 'clique sur JOUER.' }
        if (Open-MmiLauncher) {
            Set-MmiStatus "🚀 Le launcher s'ouvre : $suite$avis" '#4ADE80'
        } else {
            Set-MmiStatus "Ouvre le launcher Minecraft toi-même, choisis « MMI - Serveur » et $suite$avis" '#FBBF24'
        }
    } catch {
        Set-MmiStatus "❌ $($_.Exception.Message)" '#FB7185'
    }
}

function Start-MmiUpdate {
    if ($script:Maj) { return }
    if (Test-MmiGameRunning) {
        Set-MmiStatus 'Mise à jour reportée : ferme le jeu et le launcher, puis clique sur « Installer / mettre à jour ».' '#FBBF24'
        return
    }
    try {
        $self = Join-Path $PSScriptRoot 'MMI-Interface.ps1'
        $p = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$self`" -Update" -NoNewWindow -PassThru `
            -RedirectStandardOutput $script:LogPath -RedirectStandardError "$($script:LogPath).err"
        $null = $p.Handle   # sans cela, ExitCode reste vide en PowerShell 5.1
        $script:Maj = $p
        Set-MmiStatus '⏳ Mise à jour en cours, patiente (la première fois, c''est long)...' '#C4B5FD'
        $script:Ui.Journal.Text = ''
        Update-MmiButtons
        $script:Timer.Start()
    } catch {
        Set-MmiStatus "❌ Mise à jour impossible : $($_.Exception.Message)" '#FB7185'
    }
}

function Complete-MmiUpdate([int]$Code) {
    $script:Maj = $null
    if ($Code -eq 0) {
        $suite = 'Tu peux jouer !'
        if ((Get-FileHash -LiteralPath $script:SelfPath).Hash -ne $script:SelfHash) { $suite = 'Ferme puis rouvre cette fenêtre pour avoir sa nouvelle version.' }
        Set-MmiStatus "✅ Tout est à jour. $suite" '#4ADE80'
        # Nouvelle liste des mods : celle du pack que setup.ps1 vient de telecharger
        $neuf = Get-Item (Join-Path $env:TEMP 'mmi-setup\pack\*\modpack.json') -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($neuf) {
            try {
                $script:Mods = @(Get-MmiMods -ModpackPath $neuf.FullName -ModInfosPath $script:ModInfosPath)
                Update-MmiList
                $script:VersionJeu = Get-MmiVersionJeu $neuf.FullName
            } catch { }
        }
    } elseif ($Code -eq 3) {
        Set-MmiStatus "📡 Pas d'internet : mise à jour reportée. Tu peux quand même utiliser la fenêtre." '#FBBF24'
    } else {
        Set-MmiStatus '❌ La mise à jour a échoué (détail ci-dessous). Tu peux quand même utiliser la fenêtre.' '#FB7185'
    }
    Update-MmiButtons
    Update-MmiActuel
}

function Update-MmiJournal {
    $texte = Get-Content -LiteralPath $script:LogPath -Raw -ErrorAction SilentlyContinue
    if ($texte -and $texte -ne $script:Ui.Journal.Text) {
        $script:Ui.Journal.Text = $texte
        $script:Ui.Journal.ScrollToEnd()
    }
}

function Build-MmiWindow {
    param($Mods, [string[]]$ProfilePaths, [string]$ServerPath, [string]$SettingsPath, [string]$ModInfosPath, [string]$VersionJeu)
    $script:Mods = @($Mods)
    $script:VersionJeu = $VersionJeu
    $script:ProfilePaths = $ProfilePaths
    $script:ServerPath = $ServerPath
    $script:SettingsPath = $SettingsPath
    $script:ModInfosPath = $ModInfosPath
    $script:VersionPath = Join-Path $env:APPDATA '.minecraft\modpacks\MMI\.mmi-version'
    $script:LogPath = Join-Path $env:TEMP 'mmi-interface-maj.log'
    $script:Maj = $null
    $script:Ram = Get-MmiRamGB
    # La mise a jour peut remplacer ce script : PowerShell l'a deja lu en entier, la fenetre continue
    $script:SelfPath = Join-Path $PSScriptRoot 'MMI-Interface.ps1'
    $script:SelfHash = (Get-FileHash -LiteralPath $script:SelfPath).Hash

    $fenetre = [Windows.Markup.XamlReader]::Parse($script:Xaml)
    $script:Ui = @{}
    foreach ($nom in 'BtnJouer', 'MajAuto', 'Statut', 'BtnMaj', 'Journal', 'Recherche', 'Compte', 'Liste', 'Description', 'Ouvrir',
        'PanneauTrouver', 'Trouver', 'BtnTrouver', 'SrcModrinth', 'SrcCurseForge', 'Pseudo', 'EtatTrouver', 'BtnPlus', 'Resultats',
        'TitreRam', 'R0', 'R4', 'R6', 'R10', 'Alerte', 'Actuel', 'BtnAppliquer', 'BtnReset', 'Etat') {
        $script:Ui[$nom] = $fenetre.FindName($nom)
    }
    $script:Ui.Radios = @($script:Ui.R0, $script:Ui.R4, $script:Ui.R6, $script:Ui.R10)
    $script:Ui.TitreRam.Text = "🧠 Mémoire réservée au jeu (ce PC : $($script:Ram) Go) :"
    $script:Ui.R0.Content = "✨ Automatique (recommandé, $(Get-MmiAutoGB $script:Ram) Go sur ce PC)"
    $script:Ui.MajAuto.IsChecked = Get-MmiAutoUpdate $SettingsPath

    $script:Ui.Recherche.Add_TextChanged({ Update-MmiList })
    $script:Ui.Liste.Add_SelectionChanged({
        $m = $script:Ui.Liste.SelectedItem
        if (-not $m) { $script:Ui.Description.Text = ''; $script:Ui.Ouvrir.IsEnabled = $false; return }
        $script:Ui.Description.Text = $(if ($m.Description) { $m.Description } else { '(pas de description)' })
        $script:Ui.Ouvrir.IsEnabled = [bool]$m.Url
    })
    $script:Ui.Liste.Add_MouseDoubleClick({ Open-MmiModPage })
    $script:Ui.Ouvrir.Add_Click({ Open-MmiModPage })
    foreach ($r in $script:Ui.Radios) { $r.Add_Checked({ Update-MmiAlerte }) }
    $script:Ui.BtnAppliquer.Add_Click({ Invoke-MmiApply })
    $script:Ui.BtnReset.Add_Click({ $script:Ui.R0.IsChecked = $true; Invoke-MmiApply })
    $script:Ui.BtnJouer.Add_Click({ Invoke-MmiPlay })
    $script:Ui.BtnMaj.Add_Click({ Start-MmiUpdate })
    $enregistrer = {
        try { Set-MmiAutoUpdate $script:SettingsPath ([bool]$script:Ui.MajAuto.IsChecked) }
        catch { Set-MmiStatus "Choix non mémorisé : $($_.Exception.Message)" '#FBBF24' }
    }
    $script:Ui.MajAuto.Add_Checked($enregistrer)
    $script:Ui.MajAuto.Add_Unchecked($enregistrer)

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $script:Http = New-Object Net.Http.HttpClient
    $script:Http.Timeout = [TimeSpan]::FromSeconds(20)
    $script:Requetes = New-Object Collections.ArrayList
    $script:TimerReseau = New-Object Windows.Threading.DispatcherTimer
    $script:TimerReseau.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:TimerReseau.Add_Tick({ Complete-MmiRequetes })
    $script:Recherche = $null
    $script:Proposes = @{}
    $script:Trouves = New-Object 'Collections.ObjectModel.ObservableCollection[object]'
    $script:Ui.Resultats.ItemsSource = $script:Trouves
    $script:Ui.Pseudo.Text = [string](Get-MmiReglage $SettingsPath 'pseudo')
    $script:Ui.BtnTrouver.Add_Click({ Start-MmiTrouver })
    $script:Ui.Trouver.Add_KeyDown({ if ($_.Key -eq 'Return') { Start-MmiTrouver } })
    $script:Ui.SrcModrinth.Add_Checked({ Start-MmiTrouver })
    $script:Ui.SrcCurseForge.Add_Checked({ Start-MmiTrouver })
    $script:Ui.BtnPlus.Add_Click({ Start-MmiTrouver -Suite })
    # 1re ouverture de l'onglet : mods populaires
    $script:Ui.PanneauTrouver.Add_IsVisibleChanged({ if ($script:Ui.PanneauTrouver.IsVisible -and -not $script:Recherche) { Start-MmiTrouver } })
    $script:Ui.Resultats.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($source, $clic)
        $bouton = $clic.OriginalSource
        if ($bouton.Tag -eq 'page') { Start-Process $bouton.DataContext.Lien } else { Send-MmiProposition $bouton.DataContext }
    })

    $script:Timer = New-Object Windows.Threading.DispatcherTimer
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $script:Timer.Add_Tick({
        $fini = $script:Maj -and $script:Maj.HasExited   # lu avant le journal : ne rate pas les dernieres lignes
        Update-MmiJournal
        if ($fini) {
            $script:Timer.Stop()
            Complete-MmiUpdate $script:Maj.ExitCode
        }
    })

    $fenetre.Add_ContentRendered({ if ($script:Ui.MajAuto.IsChecked) { Start-MmiUpdate } })
    # Fermer pendant la mise a jour laisserait setup.ps1 tourner sans affichage
    $fenetre.Add_Closing({
        if ($script:Maj -and -not $script:Maj.HasExited) {
            $_.Cancel = $true
            Set-MmiStatus '⏳ Attends la fin de la mise à jour avant de fermer.' '#FBBF24'
        }
    })

    Update-MmiList
    Update-MmiAlerte
    Update-MmiActuel
    Update-MmiButtons
    return $fenetre
}

# Ne s'execute que lancé directement (pas en « dot-source » depuis les tests)
if ($MyInvocation.InvocationName -ne '.') {
    try {
        $mods = @(Get-MmiMods -ModpackPath $ModpackPath -ModInfosPath $ModInfosPath)
        $fenetre = Build-MmiWindow -Mods $mods -ProfilePaths $ProfilePaths -ServerPath $ServerPath -SettingsPath $SettingsPath -ModInfosPath $ModInfosPath `
            -VersionJeu (Get-MmiVersionJeu $ModpackPath)
    } catch {
        if (-not $Test) { [void][Windows.MessageBox]::Show("Impossible d'ouvrir la fenêtre : $($_.Exception.Message)", 'MMI') }
        Write-Host "ERREUR : $($_.Exception.Message)"
        exit 1
    }
    if ($Test) {
        "Fenêtre construite sans erreur : $($mods.Count) mods."
        exit 0
    }
    $script:Downloads = Join-Path $env:USERPROFILE 'Downloads'
    [void]$fenetre.ShowDialog()
}
