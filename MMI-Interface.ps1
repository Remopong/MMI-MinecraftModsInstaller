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
function Get-MmiJavaArgs([int]$Gb) { "-Xms${Gb}G -Xmx${Gb}G -XX:+UseZGC -XX:+ZGenerational" }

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

# Adresse du serveur : 1re ligne non vide qui n'est pas un commentaire. '' = pas de connexion directe.
function Get-MmiServer([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    foreach ($l in Get-Content -LiteralPath $Path -Encoding UTF8) {
        $a = $l.Trim()
        if (-not $a -or $a.StartsWith('#')) { continue }
        if ($a -notmatch '^[A-Za-z0-9._\-]+(:\d{1,5})?$') { throw "Adresse invalide dans mmi_serveur.txt : $a" }
        return $a
    }
    return ''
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

# Case « mise a jour a l'ouverture » (decochee tant que le joueur n'a rien choisi)
function Get-MmiAutoUpdate([string]$Path) {
    try {
        if (Test-Path -LiteralPath $Path) { return [bool](Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).majAuto }
    } catch { }
    return $false
}
function Set-MmiAutoUpdate([string]$Path, [bool]$Actif) {
    [IO.File]::WriteAllText($Path, (@{ majAuto = $Actif } | ConvertTo-Json))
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

      <TabItem Header="⚙️ Réglages">
        <StackPanel Margin="8">
          <TextBlock x:Name="TitreRam" Margin="0,0,0,8"/>
          <RadioButton x:Name="R0" Tag="0" IsChecked="True"/>
          <RadioButton x:Name="R4" Tag="4" Content="🪶 Léger : 4 Go"/>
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
    param($Mods, [string[]]$ProfilePaths, [string]$ServerPath, [string]$SettingsPath, [string]$ModInfosPath)
    $script:Mods = @($Mods)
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
        $fenetre = Build-MmiWindow -Mods $mods -ProfilePaths $ProfilePaths -ServerPath $ServerPath -SettingsPath $SettingsPath -ModInfosPath $ModInfosPath
    } catch {
        if (-not $Test) { [void][Windows.MessageBox]::Show("Impossible d'ouvrir la fenêtre : $($_.Exception.Message)", 'MMI') }
        Write-Host "ERREUR : $($_.Exception.Message)"
        exit 1
    }
    if ($Test) {
        "Fenêtre construite sans erreur : $($mods.Count) mods."
        exit 0
    }
    [void]$fenetre.ShowDialog()
}
