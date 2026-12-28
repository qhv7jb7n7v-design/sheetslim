# Tested on 28.12.2026: Windows 11 24H2, PowerShell 5.1, Office LTSC 2021. Not tested: a computer whose
# rules forbid something.
#
# HTTPS server for the panel on this computer: Windows PowerShell 5.1 and nothing else.
# Listens on 127.0.0.1 only and gives out plain files of one folder. Run install-windows.ps1
# first; stop with Q or Ctrl+C.
#
#   serve-windows.ps1 [-Root DIR] [-Port 3000]
#   serve-windows.ps1 -Steps steps.txt          the trial D0: see d0\README.txt
#
# With -Steps the page gets commands (GET /next) and may hand over its journal (POST /log) and
# exported test workbooks (POST /save). Only workbooks of the "books" folder get commands.
# Everything goes to the "result" folder and then into D0-result.zip, without the name of the
# user, of the computer, paths, and names of other workbooks.
[CmdletBinding()]
param(
    [string]$Root,
    [ValidateRange(1, 65535)][int]$Port = 3000,
    [string]$Steps
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'windows-common.ps1')
Assert-SheetSlimAllowed
if ($Host.Name -ne 'ConsoleHost') { Stop-SheetSlim 'Нужно обычное окно PowerShell, не ISE / Run it in a PowerShell window.' }

$paths = $ExecutionContext.SessionState.Path
$utf8 = New-Object System.Text.UTF8Encoding($false)
$ascii = [Text.Encoding]::ASCII
$ordinal = [StringComparison]::Ordinal
$site = "https://localhost:$Port"

$maxHeader = 32KB
$maxLog = 1MB
$maxSave = 200MB
$idleSeconds = 30
$commandSeconds = 240

$types = @{
    '.html' = 'text/html; charset=utf-8'; '.js' = 'text/javascript; charset=utf-8'; '.mjs' = 'text/javascript; charset=utf-8'
    '.css' = 'text/css; charset=utf-8'; '.json' = 'application/json; charset=utf-8'; '.txt' = 'text/plain; charset=utf-8'
    '.png' = 'image/png'; '.svg' = 'image/svg+xml'; '.wasm' = 'application/wasm'; '.gz' = 'application/gzip'
}
$reasons = @{
    200 = 'OK'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 405 = 'Method Not Allowed'
    413 = 'Payload Too Large'; 421 = 'Misdirected Request'; 500 = 'Internal Server Error'
}

if ($Root) {
    $folder = $paths.GetUnresolvedProviderPathFromPSPath($Root)
} elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'page') -PathType Container) {
    $folder = Join-Path $PSScriptRoot 'page'
} else {
    $folder = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist'
}
$folder = $folder.TrimEnd('\')
$pages = @(Get-ChildItem -LiteralPath $folder -Filter '*.html' -ErrorAction SilentlyContinue | Sort-Object -Property Name)
if ($pages.Count -eq 0) { Stop-SheetSlim "В папке нет страницы панели / no page in $folder" }
$start = $pages[0].Name
foreach ($page in $pages) { if ($page.Name -eq 'index.html') { $start = 'index.html' } }

$certificate = Get-SheetSlimCurrentCertificate
if ($null -eq $certificate) { Stop-SheetSlim 'Нет сертификата: сначала install-windows.ps1 / Run install-windows.ps1 first.' }
if (-not (Test-SheetSlimTrusted $certificate)) {
    Stop-SheetSlim ('Сертификат ещё не доверенный: откройте sheetslim-localhost.cer и следуйте инструкции. / ' +
        'The certificate is not trusted yet: open sheetslim-localhost.cer.')
}

# --- The trial: steps, journal, privacy ------------------------------------------------------

$plan = @()
$books = @()
$result = $null
$journal = $null
$script:stepIndex = -1
$script:step = $null
$script:commandText = $null
$script:commandId = 0
$script:commandSince = $null
$script:isHandedOut = $false
$script:isHinted = $false
$script:isFinished = $false
$script:isTlsFailureShown = $false

# What must not be in the journal: the names of the user and the computer.
$private = @()
foreach ($word in @($env:USERNAME, $env:COMPUTERNAME, $env:USERDOMAIN,
        (Get-RegistryValue 'HKCU:\Software\Microsoft\Office\Common\UserInfo' 'UserName'))) {
    if ($word -and "$word".Length -ge 3) { $private += [regex]::Escape("$word") }
}

function Hide-Words([string]$Text, [string]$Mark = '<user>') {
    foreach ($word in $private) { $Text = $Text -replace "(?<!\w)$word(?!\w)", $Mark }
    return $Text
}

function Hide-BookName([string]$Name) {
    if ($books -contains $Name) { return $Name }
    return '<other book>'
}

# Text of the page is JSON, where "\" is doubled and a quote is \" : a path ends before either.
function Hide-Private([string]$Text) {
    $tail = '(?:\\\\|[^"\\<>|*?\r\n])*'
    $Text = [regex]::Replace($Text, 'https?://(?!localhost[:/])(?![a-z0-9.-]+\.static\.microsoft/)[^\s"\\]+', '<url>', 'IgnoreCase')
    $Text = [regex]::Replace($Text, "(?<![A-Za-z])[A-Za-z]:(?:\\{1,2}|/(?!/))$tail", '<path>')
    $Text = [regex]::Replace($Text, "\\\\\\\\(?=[^\\""])$tail", '<path>')
    $Text = [regex]::Replace($Text, '("book"\s*:\s*")((?:[^"\\]|\\.)+)(")', {
            param($m) $m.Groups[1].Value + (Hide-BookName $m.Groups[2].Value) + $m.Groups[3].Value
        })
    $Text = [regex]::Replace($Text, '[^"\\/<>|:*?\r\n]+\.xl[a-z]{1,2}\b', {
            param($m) if ($m.Value -ceq 'book.xlsx') { $m.Value } else { Hide-BookName $m.Value }
        }, 'IgnoreCase')
    return (Hide-Words $Text)
}

# A message of Windows is plain text: double the "\" as JSON does, and the rules above fit.
function Hide-Message([string]$Text) {
    return (Hide-Private ($Text -replace '\\', '\\'))
}

function Write-Journal([string]$Who, [string]$Text) {
    if (-not $journal) { return }
    $line = '{0}{1}{2}{1}{3}' -f (Get-Date).ToString('HH:mm:ss.fff'), "`t", $Who, ($Text -replace '[\r\n]+', ' ')
    [IO.File]::AppendAllText($journal, $line + "`r`n", $utf8)
}

function Write-Machine {
    $windows = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $office = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
    $webView = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $excel = Get-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\excel.exe' ''
    $excelVersion = 'not found'
    if ($excel) {
        try { $excelVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo("$excel".Trim('"')).FileVersion } catch { }
    }
    $memory = '?'
    try { $memory = [Math]::Round((Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory / 1GB) } catch { }
    $facts = [ordered]@{
        windows = "$(Get-RegistryValue $windows 'ProductName') $(Get-RegistryValue $windows 'DisplayVersion') $([Environment]::OSVersion.Version)"
        powershell = "$($PSVersionTable.PSVersion)"
        net = "$(Get-RegistryValue 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' 'Release')"
        excel = "$excelVersion"
        office = "$(Get-RegistryValue $office 'ProductReleaseIds') $(Get-RegistryValue $office 'Platform') $(Get-RegistryValue $office 'VersionToReport')"
        webview2 = "$(Get-RegistryValue "HKLM:\SOFTWARE\WOW6432Node\$webView" 'pv') $(Get-RegistryValue "HKCU:\Software\$webView" 'pv')"
        culture = "$([Globalization.CultureInfo]::CurrentCulture.Name) $([Globalization.CultureInfo]::CurrentUICulture.Name)"
        memoryGB = $memory
        processors = [Environment]::ProcessorCount
    }
    Write-Journal 'machine' (Hide-Words (ConvertTo-Json -InputObject $facts -Compress))
}

if ($Steps) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stepsFile = $paths.GetUnresolvedProviderPathFromPSPath($Steps)
    if (-not (Test-Path -LiteralPath $stepsFile -PathType Leaf)) { Stop-SheetSlim "Нет файла шагов / no such file: $stepsFile" }
    $books = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'books') -ErrorAction SilentlyContinue |
            Where-Object { -not $_.PSIsContainer } | ForEach-Object { $_.Name })
    if ($books.Count -eq 0) { Stop-SheetSlim 'Нет папки books с тестовыми книгами / no test workbooks in "books"' }
    foreach ($line in [IO.File]::ReadAllLines($stepsFile, $utf8)) {
        $line = $line.Trim()
        if ($line -eq '' -or $line.StartsWith('#', $ordinal)) { continue }
        if ($line.StartsWith('??', $ordinal)) {
            $plan += [pscustomobject]@{ Kind = 'ask'; Text = $line.Substring(2).Trim() }
        } elseif ($line.StartsWith('?', $ordinal)) {
            $plan += [pscustomobject]@{ Kind = 'wait'; Text = $line.Substring(1).Trim() }
        } elseif ($line.StartsWith('!', $ordinal) -and $books -contains $line.Substring(1).Trim()) {
            $plan += [pscustomobject]@{ Kind = 'keep'; Text = $line.Substring(1).Trim() }
        } elseif ($line.StartsWith('{"', $ordinal) -and $line.EndsWith('}', $ordinal)) {
            try { ConvertFrom-Json -InputObject $line | Out-Null } catch { Stop-SheetSlim "Ошибка в steps.txt: $line" }
            $plan += [pscustomobject]@{ Kind = 'do'; Text = $line }
        } else {
            Stop-SheetSlim "Ошибка в steps.txt: $line"
        }
    }
    $result = Join-Path $PSScriptRoot 'result'
    if (Test-Path -LiteralPath $result) {
        $old = "$result-" + (Get-Date).ToString('HHmmss')
        Rename-Item -LiteralPath $result -NewName (Split-Path -Leaf $old)
        Write-Host "Прежний результат отложен / The previous result is now: $old"
    }
    New-Item -ItemType Directory -Path $result | Out-Null
    $journal = Join-Path $result 'journal.txt'
    Write-Machine
}

# A test workbook the person has saved in Excel: did Excel leave a record of the panel in it?
function Save-Book([string]$Name) {
    $target = Join-Path $result "saved-$Name"
    try {
        [IO.File]::Copy((Join-Path (Join-Path $PSScriptRoot 'books') $Name), $target, $true)
        $zip = [IO.Compression.ZipFile]::OpenRead($target)
        try {
            $parts = @($zip.Entries | Where-Object { $_.FullName -match '\Axl/webextensions/' } | ForEach-Object { $_.FullName })
        } finally {
            $zip.Dispose()
        }
        Write-Journal 'server' "saved workbook $Name, webextensions: $($parts.Count) $($parts -join ', ')"
    } catch {
        Write-Journal 'server' "saved workbook $Name not read: $(Hide-Message $_.Exception.Message)"
        Write-Host '      книгу прочитать не вышло, идём дальше'
    }
}

function Step-Next {
    $script:stepIndex++
    $script:isHandedOut = $false
    $script:isHinted = $false
    $script:commandText = $null
    if ($script:stepIndex -ge $plan.Count) {
        $script:step = $null
        $script:isFinished = $true
        return
    }
    $script:step = $plan[$script:stepIndex]
    $number = "[$($script:stepIndex + 1)/$($plan.Count)]"
    if ($script:step.Kind -eq 'do') {
        $script:commandId = 1000 + $script:stepIndex
        $text = $script:step.Text
        $script:commandText = $text.Substring(0, $text.Length - 1) + ",""id"":$($script:commandId)}"
        $script:commandSince = [DateTime]::UtcNow
        Write-Host "$number панель работает, ждите..."
        return
    }
    if ($script:step.Kind -eq 'keep') {
        Write-Host "$number смотрим сохранённую книгу"
        Save-Book $script:step.Text
        Step-Next
        return
    }
    Write-Host ''
    Write-Host "$number $($script:step.Text)" -ForegroundColor Yellow
    if ($script:step.Kind -eq 'ask') {
        Write-Host '    Ответ: 1 - да, 2 - нет' -ForegroundColor Yellow
    } else {
        Write-Host '    Сделали - нажмите Enter в этом окне' -ForegroundColor Yellow
    }
}

# The page has written a line; is it the answer to the command it was given?
function Step-Answer([string]$Line) {
    if (-not $script:isHandedOut) { return }
    if ($Line -notmatch '\A\{"cmd":\{[^{}]*"id":([0-9]+)[,}]' -or [int]$Matches[1] -ne $script:commandId) { return }
    $seconds = [Math]::Round(([DateTime]::UtcNow - $script:commandSince).TotalSeconds, 1)
    if ($Line -match '"result":\{("error"|"ok":false)') {
        Write-Host "      ответ с замечанием, $seconds с. Это не ваша ошибка, идём дальше"
    } else {
        Write-Host "      готово, $seconds с"
    }
    Step-Next
}

function Step-Clock {
    if ($null -eq $script:step -or $script:step.Kind -ne 'do') { return }
    $seconds = ([DateTime]::UtcNow - $script:commandSince).TotalSeconds
    if ($script:isHandedOut) {
        if ($seconds -gt $commandSeconds) {
            Write-Journal 'server' "no answer to $($script:commandId) in $commandSeconds s"
            Write-Host "      ответа нет $commandSeconds с, идём дальше"
            Step-Next
        }
    } elseif ($seconds -gt 40 -and -not $script:isHinted) {
        $script:isHinted = $true
        Write-Host '      Панель не отвечает. Открыта ли она в нужной книге? Если открыть не выходит, нажмите Enter: шаг пропустим' -ForegroundColor Yellow
    }
}

function Read-Keys {
    while ([Console]::KeyAvailable) {
        $key = [Console]::ReadKey($true).Key
        if ($key -eq [ConsoleKey]::Q) {
            Write-Journal 'server' 'stopped by the user'
            $script:isFinished = $true
            return
        }
        if ($null -eq $script:step) { continue }
        $isYes = $key -eq [ConsoleKey]::D1 -or $key -eq [ConsoleKey]::NumPad1
        $isNo = $key -eq [ConsoleKey]::D2 -or $key -eq [ConsoleKey]::NumPad2
        $kind = $script:step.Kind
        if ($kind -eq 'wait' -and $key -eq [ConsoleKey]::Enter) {
            Write-Journal 'person' "done: $($script:step.Text)"
            Step-Next
        } elseif ($kind -eq 'ask' -and ($isYes -or $isNo)) {
            $answer = if ($isYes) { 'yes' } else { 'no' }
            Write-Journal 'person' "${answer}: $($script:step.Text)"
            Step-Next
        } elseif ($kind -eq 'do' -and $script:isHinted -and $key -eq [ConsoleKey]::Enter) {
            Write-Journal 'server' "skipped $($script:commandId)"
            Step-Next
        }
    }
}

# --- Requests --------------------------------------------------------------------------------

function Send-Answer($Connection, [int]$Status, [string]$Type = 'text/plain; charset=utf-8', [byte[]]$Body, [bool]$IsHead) {
    if ($null -eq $Body) { $Body = $ascii.GetBytes("$Status") }
    # Office may fail to show ribbon icons sent with no-store.
    $cache = if ($Type -eq 'image/png') { 'max-age=600' } else { 'no-store' }
    $head = "HTTP/1.1 $Status $($reasons[$Status])`r`nContent-Type: $Type`r`nContent-Length: $($Body.Length)`r`n" +
        "X-Content-Type-Options: nosniff`r`nCache-Control: $cache`r`nConnection: close`r`n`r`n"
    $bytes = $ascii.GetBytes($head)
    $Connection.Ssl.Write($bytes, 0, $bytes.Length)
    if (-not $IsHead -and $Body.Length -gt 0) { $Connection.Ssl.Write($Body, 0, $Body.Length) }
    $Connection.Ssl.Flush()
}

# The full path of a file that may be given out, or nothing.
function Find-File([string]$Path) {
    if (-not $Path.StartsWith('/', $ordinal)) { return $null }
    if ($Path -ceq '/') { $Path = '/index.html' }
    $current = $folder
    foreach ($name in $Path.Substring(1).Split('/')) {
        # Plain names only: no "..", hidden files, "\", ":", "~", nor names of devices.
        if ($name -cnotmatch '\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z') { return $null }
        if ($name -match '\A(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|\z)') { return $null }
        $current = Join-Path $current $name
        try { $attributes = [IO.File]::GetAttributes($current) } catch { return $null }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return $null }
    }
    if ($attributes -band [IO.FileAttributes]::Directory) { return $null }
    if (-not $types.ContainsKey([IO.Path]::GetExtension($current))) { return $null }
    return $current
}

function Get-QueryValue([string]$Query, [string]$Name) {
    foreach ($pair in $Query.Split('&')) {
        $parts = $pair.Split([char[]]'=', 2)
        if ($parts.Length -eq 2 -and $parts[0] -ceq $Name) { return [Uri]::UnescapeDataString($parts[1].Replace('+', ' ')) }
    }
    return ''
}

function Invoke-Request($Connection) {
    $method = $Connection.Method
    $headers = $Connection.Headers
    $target = $Connection.Target.Split([char[]]'?', 2)
    $path = [Uri]::UnescapeDataString($target[0])
    $query = if ($target.Length -eq 2) { $target[1] } else { '' }
    $isHead = $method -ceq 'HEAD'

    if ($method -ceq 'POST') {
        if (-not $journal) { return (Send-Answer $Connection 405) }
        if ($headers['origin'] -cne $site) { return (Send-Answer $Connection 403) }
        if ($path -ceq '/log') {
            $text = $utf8.GetString($Connection.In.GetBuffer(), $Connection.BodyStart, $Connection.BodyLength)
            Write-Journal 'page' (Hide-Private $text)
            Send-Answer $Connection 200
            return (Step-Answer $text)
        }
        if ($path -ceq '/save') {
            $name = Get-QueryValue $query 'name'
            $extension = Get-QueryValue $query 'ext'
            if ($name -cnotmatch '\A[a-z0-9-]{1,40}\z' -or $extension -cnotmatch '\A(xlsx|json)\z') { return (Send-Answer $Connection 400) }
            $file = New-Object System.IO.FileStream((Join-Path $result "$name.$extension"), [IO.FileMode]::Create)
            try { $file.Write($Connection.In.GetBuffer(), $Connection.BodyStart, $Connection.BodyLength) } finally { $file.Dispose() }
            Write-Journal 'server' "saved $name.$extension, $($Connection.BodyLength) bytes"
            return (Send-Answer $Connection 200)
        }
        return (Send-Answer $Connection 404)
    }
    if (-not $isHead -and $method -cne 'GET') { return (Send-Answer $Connection 405) }

    if ($journal -and $path -ceq '/next') {
        $from = $headers['sec-fetch-site']
        if ($from -and $from -cne 'same-origin') { return (Send-Answer $Connection 403) }
        $text = ''
        $book = Get-QueryValue $query 'book'
        # A workbook that is not from the kit gets no commands, so nothing of it is read.
        if ($script:commandText -and -not $script:isHandedOut -and $books -contains $book) {
            $asked = ConvertFrom-Json -InputObject $script:step.Text
            $wanted = if ($asked.PSObject.Properties['book']) { $asked.book } else { $book }
            if ($wanted -eq $book) {
                $text = $script:commandText
                $script:isHandedOut = $true
                $script:commandSince = [DateTime]::UtcNow
            }
        }
        return (Send-Answer $Connection 200 'application/json; charset=utf-8' $utf8.GetBytes($text))
    }

    $found = Find-File $path
    if (-not $found) { return (Send-Answer $Connection 404 -IsHead $isHead) }
    $body = [IO.File]::ReadAllBytes($found)
    Send-Answer $Connection 200 $types[[IO.Path]::GetExtension($found)] $body $isHead
}

# Reads the head of a request once it is complete. A status other than 0: refuse.
function Read-Head($Connection) {
    $length = [int]$Connection.In.Length
    $text = $ascii.GetString($Connection.In.GetBuffer(), 0, [Math]::Min($length, $maxHeader))
    $end = $text.IndexOf("`r`n`r`n", $ordinal)
    if ($end -lt 0) { if ($length -ge $maxHeader) { return 400 } else { return 0 } }
    $lines = $text.Substring(0, $end).Split([string[]]@("`r`n"), [StringSplitOptions]::None)
    if ($lines[0] -cnotmatch '\A([A-Z]{1,10}) (\S{1,8000}) HTTP/1\.1\z') { return 400 }
    $Connection.Method = $Matches[1]
    $Connection.Target = $Matches[2]
    $headers = @{}
    for ($i = 1; $i -lt $lines.Length; $i++) {
        $colon = $lines[$i].IndexOf(':')
        if ($colon -lt 1) { return 400 }
        $name = $lines[$i].Substring(0, $colon).ToLowerInvariant()
        if ($headers.ContainsKey($name) -and @('host', 'origin', 'content-length') -contains $name) { return 400 }
        $headers[$name] = $lines[$i].Substring($colon + 1).Trim()
    }
    $Connection.Headers = $headers
    # A page of another site cannot reach the server under a name of its own.
    if ($headers['host'] -cne "localhost:$Port") { return 421 }
    if ($headers.ContainsKey('transfer-encoding')) { return 400 }
    $wanted = 0
    if ($headers.ContainsKey('content-length')) {
        if ($headers['content-length'] -notmatch '\A[0-9]{1,9}\z') { return 413 }
        $wanted = [int]$headers['content-length']
    }
    $limit = 0
    if ($journal -and $Connection.Method -ceq 'POST') {
        $limit = if ($Connection.Target.StartsWith('/save?', $ordinal)) { $maxSave } else { $maxLog }
    }
    if ($wanted -gt $limit) { return 413 }
    $Connection.BodyStart = $end + 4
    $Connection.BodyLength = $wanted
    $Connection.HasHead = $true
    return 0
}

function Close-Connection($Connection) {
    try { $Connection.Ssl.Dispose() } catch { }
    try { $Connection.Client.Close() } catch { }
    [void]$connections.Remove($Connection)
}

# One turn for one connection. True: something has moved.
function Step-Connection($Connection) {
    $task = $Connection.Task
    if (-not $task.IsCompleted) {
        if ([DateTime]::UtcNow -gt $Connection.Deadline) { Close-Connection $Connection }
        return $false
    }
    if ($task.IsFaulted -or $task.IsCanceled) {
        if (-not $Connection.IsOpen -and $task.IsFaulted -and -not $script:isTlsFailureShown) {
            $script:isTlsFailureShown = $true
            $why = $task.Exception.GetBaseException().Message
            Write-Journal 'server' "TLS failed: $(Hide-Message $why)"
            Write-Host "      Защищённое соединение не принято / TLS failed: $why"
        }
        Close-Connection $Connection
        return $true
    }
    if ($Connection.IsOpen) {
        $count = $task.Result
        if ($count -le 0) { Close-Connection $Connection; return $true }
        $Connection.In.Write($Connection.Buffer, 0, $count)
        $status = 0
        if (-not $Connection.HasHead) { $status = Read-Head $Connection }
        if ($status -ne 0) {
            Send-Answer $Connection $status
            Close-Connection $Connection
            return $true
        }
        if ($Connection.HasHead -and $Connection.In.Length -ge $Connection.BodyStart + $Connection.BodyLength) {
            Invoke-Request $Connection | Out-Null
            Close-Connection $Connection
            return $true
        }
    }
    $Connection.IsOpen = $true
    $Connection.Deadline = [DateTime]::UtcNow.AddSeconds($idleSeconds)
    $Connection.Task = $Connection.Ssl.ReadAsync($Connection.Buffer, 0, $Connection.Buffer.Length)
    return $true
}

# --- The result ------------------------------------------------------------------------------

# Excel writes the name of the user and the path of the workbook into every export.
function Clear-Workbook([string]$Path) {
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Update)
    try {
        foreach ($entry in @($zip.Entries)) {
            $name = $entry.FullName
            if ($name -notmatch '\A(docProps/(core|app|custom)\.xml|xl/workbook\.xml|xl/persons/.*|xl/webextensions/.*)\z') { continue }
            $reader = New-Object System.IO.StreamReader($entry.Open(), $utf8)
            try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $clean = $text -replace '(<(?:dc:creator|cp:lastModifiedBy|Manager|Company)(?:\s[^>]*)?>)[^<]*(</)', '$1$2'
            $clean = $clean -replace '(<[A-Za-z0-9]+:absPath\s[^>]*?\burl=")[^"]*', '${1}C:\D0\'
            if ($name -notmatch '\Axl/workbook') {
                $clean = $clean -replace '(?<![A-Za-z])[A-Za-z]:[\\/][^"<]*', 'path' -replace '\\\\[^"<]+', 'path'
                $clean = Hide-Words $clean 'user'
            }
            if ($clean -ceq $text) { continue }
            $entry.Delete()
            $writer = New-Object System.IO.StreamWriter($zip.CreateEntry($name).Open(), $utf8)
            try { $writer.Write($clean) } finally { $writer.Dispose() }
        }
    } finally {
        $zip.Dispose()
    }
}

function Save-Result {
    $target = Join-Path $PSScriptRoot 'D0-result.zip'
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target }
    $ready = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $result | Where-Object { @('.xlsx', '.json') -contains $_.Extension })) {
        try {
            # The bytes as they came, before the names are taken out.
            Write-Journal 'server' "sha256 $($file.Name) $((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash)"
            if ($file.Extension -eq '.xlsx') { Clear-Workbook $file.FullName }
            $ready += $file.FullName
        } catch {
            # Not cleaned means not sent.
            Write-Journal 'server' "left out $($file.Name): $(Hide-Message $_.Exception.Message)"
        }
    }
    $zip = [IO.Compression.ZipFile]::Open($target, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($path in @($ready) + @($journal)) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $path, [IO.Path]::GetFileName($path))
        }
    } finally {
        $zip.Dispose()
    }
    Write-Host ''
    Write-Host "Готово. Пришлите этот файл: $target" -ForegroundColor Green
}

# --- The loop --------------------------------------------------------------------------------

$connections = New-Object 'System.Collections.Generic.List[object]'
$listener = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
$listener.ExclusiveAddressUse = $true
try {
    $listener.Start()
} catch {
    Stop-SheetSlim "Порт $Port занят или запрещён / cannot listen on 127.0.0.1:$Port"
}
try {
    Write-Host "Папка / Folder: $folder"
    Write-Host "$site/$start  (127.0.0.1, Q - остановить / stop)"
    Write-Host 'Не щёлкайте мышью внутри этого окна: PowerShell замрёт, пока не нажать Esc / Do not click inside this window.'
    if ($plan.Count -gt 0) { Step-Next }
    while (-not $script:isFinished) {
        $hasMoved = $false
        while ($listener.Pending()) {
            $hasMoved = $true
            $client = $listener.AcceptTcpClient()
            try {
                $client.NoDelay = $true
                $client.SendTimeout = 30000
                $ssl = New-Object System.Net.Security.SslStream($client.GetStream(), $false)
                $task = $ssl.AuthenticateAsServerAsync($certificate, $false, [Security.Authentication.SslProtocols]::Tls12, $false)
            } catch {
                $client.Close() # gone before we answered
                continue
            }
            $connections.Add([pscustomobject]@{
                    Client = $client; Ssl = $ssl; Buffer = (New-Object byte[] 65536); In = (New-Object System.IO.MemoryStream)
                    Task = $task; Deadline = [DateTime]::UtcNow.AddSeconds($idleSeconds); IsOpen = $false; HasHead = $false
                    Method = ''; Target = ''; Headers = $null; BodyStart = 0; BodyLength = 0
                })
        }
        foreach ($connection in $connections.ToArray()) {
            try {
                if (Step-Connection $connection) { $hasMoved = $true }
            } catch {
                Write-Journal 'server' "request failed: $(Hide-Message $_.Exception.Message)"
                Close-Connection $connection
            }
        }
        Read-Keys
        Step-Clock
        if (-not $hasMoved) { Start-Sleep -Milliseconds 15 }
    }
} finally {
    $listener.Stop()
    foreach ($connection in $connections.ToArray()) { Close-Connection $connection }
}
if ($journal) { Save-Result }
