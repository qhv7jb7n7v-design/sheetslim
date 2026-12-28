# Tested on 28.12.2026: Windows 11 24H2, PowerShell 5.1, Office LTSC 2021. Not tested: a computer whose
# rules forbid something.
#
# What install-windows.ps1 and serve-windows.ps1 share. Windows PowerShell 5.1.

# The organization in the subject tells our certificates from everybody else's.
$SheetSlimSubject = 'CN=localhost, O=SheetSlim local panel'

# A message for a person instead of a stack trace. Nothing below tries another way in.
function Stop-SheetSlim([string]$Message) {
    Write-Host ''
    Write-Host 'СТОП / STOPPED' -ForegroundColor Red
    Write-Host $Message
    exit 1
}

function Get-RegistryValue([string]$Path, [string]$Name) {
    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        return $item.GetValue($Name, $null)
    } catch {
        return $null
    }
}

function Assert-SheetSlimAllowed {
    if ($PSVersionTable.PSVersion.Major -ne 5) {
        Stop-SheetSlim 'Нужен Windows PowerShell 5.1: команда powershell, а не pwsh / Windows PowerShell 5.1 is needed.'
    }
    if ("$($ExecutionContext.SessionState.LanguageMode)" -ne 'FullLanguage') {
        Stop-SheetSlim ('Правила этого компьютера ограничивают PowerShell. Запрет не обходим, напишите об этом. / ' +
            'PowerShell is restricted by the rules of this computer.')
    }
}

# The certificates made by install-windows.ps1 in a store of the current user: My, Root or CA.
function Get-SheetSlimCertificate([string]$Store) {
    $wanted = ($SheetSlimSubject -split ', ' | Sort-Object) -join '|'
    foreach ($certificate in @(Get-ChildItem -Path "Cert:\CurrentUser\$Store")) {
        $subject = ($certificate.Subject -split ', ' | Sort-Object) -join '|'
        if ($subject -ceq $wanted -and $certificate.Issuer -ceq $certificate.Subject) { $certificate }
    }
}

# The newest one that is good for another day, or nothing.
function Get-SheetSlimCurrentCertificate {
    Get-SheetSlimCertificate 'My' |
        Where-Object { $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(1) } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1
}

function Test-SheetSlimTrusted($Certificate) {
    foreach ($trusted in @(Get-SheetSlimCertificate 'Root')) {
        if ($trusted.Thumbprint -eq $Certificate.Thumbprint) { return $true }
    }
    return $false
}
