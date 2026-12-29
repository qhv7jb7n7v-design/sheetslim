# Tested on 28.12.2026: Windows 11 24H2, PowerShell 5.1, Office LTSC 2021. Not tested: a computer whose
# rules forbid something; the removal as it is now: without the manifest, from every store.
#
# Connects the SheetSlim panel to Excel for the current user, or takes it away again.
#
#   install-windows.ps1 [-Manifest FILE] [-WhatIf]
#   install-windows.ps1 -Remove [-Manifest FILE] [-WhatIf]
#
# Makes three things: a certificate for "localhost" in the personal store of the user (30 days,
# the key cannot be exported), its public part as a file next to this script, and one value in
# the registry key of the user where Office looks for add-ins under development. Needs no
# administrator, downloads nothing. It does NOT make the certificate trusted: that is a step
# for the owner, in the windows of Windows itself. Where a rule of the computer forbids
# something, it stops and says so.
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Manifest,
    [switch]$Remove
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'windows-common.ps1')
Assert-SheetSlimAllowed

# The key used by office-addin-dev-settings of Microsoft: value name = id, data = manifest path.
$developerKey = 'HKCU:\Software\Microsoft\Office\16.0\WEF\Developer'
$certificateFile = Join-Path $PSScriptRoot 'sheetslim-localhost.cer'
$days = 30
# The ids of make-manifests.mjs: they never change, so -Remove takes them from here and not from a manifest.
$ids = '6027a991-2c5f-496c-ae95-e3a3abed723d', '4c6af8d2-ae76-4245-a46c-b726bcdefed9'
$trialId = 'a8192eec-43ba-4b66-81c3-46849973b803' # of the trial D0
$ownAddress = '\A(https://localhost(:[0-9]+)?/\S*|https://github\.com/qhv7jb7n7v-design/sheetslim)\z'

function Get-ManifestInfo([string]$Path) {
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($Path)
    $app = $xml.DocumentElement
    $id = $app['Id'].InnerText.Trim()
    $page = $app['DefaultSettings']['SourceLocation'].GetAttribute('DefaultValue')
    # The page of the button is named apart from the first one. As parsed, so no spelling hides an address.
    if ($null -ne $xml.DocumentType) { throw 'DOCTYPE' }
    $foreign = ''
    foreach ($node in $xml.SelectNodes('//@* | //text()')) {
        if ($node.Value -match '//' -and $node.Value -notmatch $ownAddress) { $foreign = $node.Value }
    }
    if ($id -notmatch '\A[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z') { throw 'Id' }
    return [pscustomobject]@{ Path = $Path; Id = $id; Page = $page; Foreign = $foreign; Name = $app['DisplayName'].GetAttribute('DefaultValue') }
}

# Which manifests: the given one; the one of a page put next to the script; the built panel
# of the repository, Addin\dist. To remove, a given one is only checked to be ours.
$beside = Join-Path $PSScriptRoot 'page\manifest.xml'
$addin = Split-Path -Parent $PSScriptRoot
if ($Manifest) {
    $files = @($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Manifest))
} elseif ($Remove) {
    $files = @()
} elseif (Test-Path -LiteralPath $beside -PathType Leaf) {
    $files = @($beside)
} else {
    $files = @(Join-Path $addin 'dist\manifest.xml')
    if (-not (Test-Path -LiteralPath $files[0] -PathType Leaf)) {
        Stop-SheetSlim 'Нет собранной панели: сначала Addin\build.mjs / No built panel: run Addin\build.mjs first.'
    }
}
$manifests = @()
foreach ($file in $files) {
    try {
        $manifests += Get-ManifestInfo $file
    } catch {
        $said = "Не прочитать описание / cannot read the manifest: $file"
        # Nothing may keep the trust in the certificate from being taken back.
        if ($Remove) { Write-Warning $said } else { Stop-SheetSlim $said }
    }
}

$known = @($ids) + $trialId
foreach ($one in $manifests) {
    if ($known -notcontains $one.Id) {
        Stop-SheetSlim ('Это не описание SheetSlim, ничего не сделано. Чтобы убрать панель: install-windows.ps1 -Remove, без -Manifest. / ' +
            "Not a manifest of SheetSlim, nothing was done: $($one.Path)")
    }
}

if ($Remove) {
    $failed = $false

    foreach ($id in $known) {
        if ($null -eq (Get-RegistryValue $developerKey $id)) { continue }
        if (-not $PSCmdlet.ShouldProcess("$developerKey, $id", 'Remove the value')) { continue }
        try {
            Remove-ItemProperty -LiteralPath $developerKey -Name $id -Confirm:$false
            Write-Host "Отключено от Excel / Disconnected: $id"
        } catch {
            $failed = $true
            Write-Warning "Не удалить из реестра / still in the registry: $developerKey, $id"
        }
    }

    # Every store of the user: the window of Windows lets a person choose any, and Windows itself puts a copy
    # among the intermediate authorities. Trust goes first: it is worse to leave behind than an unused key.
    $stores = @('Root', 'My', 'CA')
    try {
        $stores += @(Get-ChildItem -Path 'Cert:\CurrentUser' | ForEach-Object { $_.Name } | Where-Object { $stores -notcontains $_ })
    } catch {
        Write-Warning 'Проверены только главные хранилища сертификатов / Only the main certificate stores were checked.'
    }
    foreach ($store in $stores) {
        try {
            $found = @(Get-SheetSlimCertificate $store)
        } catch {
            if (@('Root', 'My', 'CA') -contains $store) { $failed = $true }
            Write-Warning "Не прочитать хранилище / cannot read the store: $store"
            continue
        }
        foreach ($certificate in $found) {
            $path = "Cert:\CurrentUser\$store\$($certificate.Thumbprint)"
            if (-not $PSCmdlet.ShouldProcess($path, 'Remove the certificate')) { continue }
            if ($store -eq 'Root') {
                Write-Host 'Windows спросит, удалить ли доверенный сертификат: ответьте «Да» / Windows will ask: answer Yes.'
            }
            try {
                if ($store -eq 'My') { Remove-Item -Path $path -DeleteKey -Confirm:$false } else { Remove-Item -Path $path -Confirm:$false }
            } catch { }
            if (Test-Path -Path $path) {
                $failed = $true
                Write-Warning ("Сертификат остался. Удалите сами: certmgr.msc, хранилище $store, localhost, отпечаток / " +
                    "still there, remove by hand: $path")
            } else {
                Write-Host "Удалён сертификат / Certificate removed: $path"
            }
        }
    }
    if ((Test-Path -LiteralPath $certificateFile) -and $PSCmdlet.ShouldProcess($certificateFile, 'Remove the file')) {
        Remove-Item -LiteralPath $certificateFile -Confirm:$false
    }

    if ($WhatIfPreference) { return }
    if ($failed) { Stop-SheetSlim 'Убрано не всё, см. выше / Something is left, see above.' }
    Write-Host 'Готово: наших записей в реестре и сертификатов нет. Папку удалите сами. Перезапустите Excel.'
    Write-Host 'Done: no values and no certificates of ours are left. Delete the folder yourself. Restart Excel.'
    Write-Host 'В кэше надстроек Office остаётся код панели, книг в нём нет. Как очистить – README, «Убрать».'
    Write-Host 'The add-in cache of Office still holds the code of the panel, no workbooks. To clear it, see README.'
    return
}

# --- Rules of the computer -------------------------------------------------------------------

foreach ($hive in 'HKCU:', 'HKLM:') {
    $policy = "$hive\Software\Policies\Microsoft\Office\16.0\WEF\TrustedCatalogs"
    if ((Get-RegistryValue $policy 'DisableAllCatalogs') -eq 1) {
        Stop-SheetSlim ('Правила этого компьютера запрещают надстройки Office. Запрет не обходим, напишите об этом. / ' +
            'Office add-ins are forbidden on this computer.')
    }
}
$rootFlags = Get-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\SystemCertificates\Root\ProtectedRoots' 'Flags'
if ($null -ne $rootFlags -and ($rootFlags -band 1)) {
    Stop-SheetSlim ('Правила этого компьютера не дают вам самому доверять сертификатам. Запрет не обходим, напишите об этом. / ' +
        'You may not trust certificates of your own on this computer.')
}
$one = $manifests[0]
if ($one.Page -notmatch '\Ahttps://localhost(:[0-9]+)?/') {
    Stop-SheetSlim "Описание ведёт не на этот компьютер / the manifest leads to another computer: $($one.Page)"
}
if ($one.Foreign) {
    Stop-SheetSlim "В описании чужой адрес / an address of another site in the manifest: $($one.Foreign)"
}

# --- Certificate -----------------------------------------------------------------------------

$certificate = Get-SheetSlimCurrentCertificate
if ($null -eq $certificate) {
    if ($PSCmdlet.ShouldProcess('Cert:\CurrentUser\My', "Create a certificate for localhost, $days days")) {
        try {
            $certificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject $SheetSlimSubject `
                -DnsName 'localhost' -FriendlyName 'SheetSlim local panel' -CertStoreLocation 'Cert:\CurrentUser\My' `
                -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable `
                -NotAfter (Get-Date).AddDays($days) -Confirm:$false
        } catch {
            Stop-SheetSlim "Windows не создала сертификат / no certificate: $($_.Exception.Message)"
        }
        Write-Host "Создан сертификат / Certificate created: $($certificate.Thumbprint)"
    }
} else {
    Write-Host "Сертификат уже есть / Using the certificate: $($certificate.Thumbprint)"
}
if ($null -ne $certificate -and $PSCmdlet.ShouldProcess($certificateFile, 'Write the public part of the certificate')) {
    [IO.File]::WriteAllBytes($certificateFile,
        $certificate.Export([Security.Cryptography.X509Certificates.X509ContentType]::Cert))
}

# --- Excel -----------------------------------------------------------------------------------

if ($PSCmdlet.ShouldProcess("$developerKey, $($one.Id)", "Set to $($one.Path)")) {
    try {
        # Never New-Item -Force on a key that exists: it would wipe the values of others.
        if (-not (Test-Path -LiteralPath $developerKey)) { New-Item -Path $developerKey -Force | Out-Null }
        New-ItemProperty -LiteralPath $developerKey -Name $one.Id -Value $one.Path -PropertyType String -Force | Out-Null
    } catch {
        Stop-SheetSlim ('Windows не дала записать ключ реестра. Запрет не обходим, напишите об этом. ' +
            'Сертификат уберёт install-windows.ps1 -Remove. / The registry key was refused.')
    }
}

Write-Host ''
Write-Host "Панель / Panel:         $($one.Name), $($one.Page)"
Write-Host "Описание / Manifest:    $($one.Path)"
Write-Host "Реестр / Registry:      $developerKey"
Write-Host "Сертификат / For trust: $certificateFile"
if ($WhatIfPreference) { return }
if (Test-SheetSlimTrusted $certificate) {
    Write-Host 'Сертификат уже доверенный. Дальше: serve-windows.ps1 / Already trusted. Next: serve-windows.ps1'
} else {
    Write-Host 'Дальше сделайте сертификат доверенным сами: откройте этот файл .cer и следуйте инструкции.' -ForegroundColor Yellow
    Write-Host 'Next, trust the certificate yourself: open the .cer file and follow the instructions.' -ForegroundColor Yellow
}
