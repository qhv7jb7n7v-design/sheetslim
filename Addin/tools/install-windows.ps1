# NOT TESTED ON WINDOWS: written without access to Windows or PowerShell.
# НЕ ПРОВЕРЕНО НА WINDOWS.
#
# Makes a folder with the manifest of the SheetSlim add-in, shares it for reading with the
# current user and adds it to the trusted add-in catalogs of Excel. -Remove undoes all three.
#
#   install-windows.ps1 [-Dev] [-Url https://...] [-WhatIf]
#   install-windows.ps1 -Remove [-WhatIf]
#
# Making or removing a network share needs PowerShell run as administrator, by the same
# user who runs Excel. Changes nothing else, downloads nothing, does not touch certificates.
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Dev,
    [string]$Url,
    [switch]$Remove
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$catalogId = '{ac9596a5-bb8c-4428-abbc-323db1a306e1}'
$shareName = 'SheetSlimAddin'
$folder = Join-Path $env:LOCALAPPDATA 'SheetSlimAddin'
$key = "HKCU:\Software\Microsoft\Office\16.0\WEF\TrustedCatalogs\$catalogId"
$addin = Split-Path -Parent $PSScriptRoot
$names = 'manifest.xml', 'manifest.dev.xml'

function Get-ManifestId([string]$Path) {
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($Path)
    return $xml.DocumentElement['Id'].InnerText
}

# A file is ours only when both its name and its id are.
function Test-Ours([string]$Name) {
    try {
        return (Get-ManifestId (Join-Path $folder "sheetslim-$Name")) -eq (Get-ManifestId (Join-Path $addin $Name))
    } catch {
        return $false
    }
}

if ($Remove -and ($Dev -or $Url)) { throw '-Remove: без других ключей / no other keys' }

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = ([Security.Principal.WindowsPrincipal]$identity).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

# Never touch a share of the same name that leads somewhere else.
$share = Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue
if ($share -and $share.Path -ne $folder) {
    throw "Общая папка $shareName ведёт в другое место / the share leads elsewhere: $($share.Path)"
}
if (-not $isAdmin -and -not $WhatIfPreference -and ([bool]$share -eq [bool]$Remove)) {
    throw 'Нужен PowerShell от администратора / run PowerShell as administrator'
}

if ($Remove) {
    if ($share -and $PSCmdlet.ShouldProcess("\\$env:COMPUTERNAME\$shareName", 'Remove the share')) {
        Remove-SmbShare -Name $shareName -Force -Confirm:$false
        Write-Host "Убрана общая папка / Share removed: $shareName"
    }
    if ((Test-Path -LiteralPath $key) -and $PSCmdlet.ShouldProcess($key, 'Remove the trusted catalog')) {
        Remove-Item -LiteralPath $key -Confirm:$false
        Write-Host "Убран каталог / Catalog removed: $key"
    }
    foreach ($name in $names) {
        $file = Join-Path $folder "sheetslim-$name"
        if (-not (Test-Path -LiteralPath $file)) { continue }
        if (-not (Test-Ours $name)) {
            Write-Warning "Не трогаю, это не наш файл / Left alone, not our file: $file"
        } elseif ($PSCmdlet.ShouldProcess($file, 'Remove the file')) {
            Remove-Item -LiteralPath $file -Confirm:$false
            Write-Host "Удалён / Removed: $file"
        }
    }
    if ((Test-Path -LiteralPath $folder) -and -not (Get-ChildItem -LiteralPath $folder -Force) -and
        $PSCmdlet.ShouldProcess($folder, 'Remove the empty folder')) {
        Remove-Item -LiteralPath $folder -Confirm:$false
    }
    Write-Host 'Закройте Office и очистите кэш, см. Addin/README.md / Close Office and clear the cache.'
    return
}

$name = if ($Dev) { 'manifest.dev.xml' } else { 'manifest.xml' }
$source = Join-Path $addin $name
$target = Join-Path $folder "sheetslim-$name"
$text = [IO.File]::ReadAllText($source)
if ($text -notmatch '<SourceLocation DefaultValue="(https://[^"]+)/index\.html"/>') {
    throw "Не разобрать / cannot read $source"
}
$site = $Matches[1]
if ($Url) {
    if ($Url -cnotmatch '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~-]+)*\z') {
        throw 'Нужен адрес https без косой черты в конце / an https address with no slash at the end'
    }
    $text = $text.Replace("`"$site/", "`"$Url/")
} else {
    $Url = $site
}
if ((Test-Path -LiteralPath $target) -and -not (Test-Ours $name)) {
    throw "Под этим именем лежит чужой файл / not our file under this name: $target"
}
$catalog = "\\$env:COMPUTERNAME\$shareName"

Write-Host "Описание / Manifest: $source"
Write-Host "Id:                  $(Get-ManifestId $source)"
Write-Host "Панель / Panel:      $Url/index.html"
Write-Host "Куда / To:           $target"
Write-Host "Общая папка / Share: $catalog ($($identity.Name), только чтение / read only)"
Write-Host "Реестр / Registry:   $key"

if ($PSCmdlet.ShouldProcess($target, 'Write the manifest')) {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    # UTF-8 without a byte order mark, as in the repository.
    [IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding($false)))
}
if (-not $share -and $PSCmdlet.ShouldProcess($catalog, 'Share the folder')) {
    New-SmbShare -Name $shareName -Path $folder -ReadAccess $identity.Name -Confirm:$false | Out-Null
}
if ($PSCmdlet.ShouldProcess($key, 'Add the trusted catalog')) {
    New-Item -Path $key -Force | Out-Null
    New-ItemProperty -LiteralPath $key -Name 'Id' -Value $catalogId -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $key -Name 'Url' -Value $catalog -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $key -Name 'Flags' -Value 1 -PropertyType DWord -Force | Out-Null
}
Write-Host 'Готово. Закройте и откройте Excel: Главная - Надстройки - Дополнительно - Общая папка.'
Write-Host 'Done. Restart Excel: Home - Add-ins - Advanced - Shared Folder.'
