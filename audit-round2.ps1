$BaseUrl   = "http://127.0.0.1:8000"
$AdminUser = "Eze23"
$AdminPass = "Eza23@"

function Invoke-HttpProbe {
    param(
        [string]$Method,
        [string]$Path,
        [hashtable]$FormBody = $null,
        [System.Net.CookieContainer]$Cookies = $null,
        [string]$CustomHost = $null
    )

    $req = [System.Net.HttpWebRequest]::Create("$BaseUrl$Path")
    $req.Method = $Method
    $req.AllowAutoRedirect = $false
    $req.Timeout = 10000
    if ($null -ne $Cookies) { $req.CookieContainer = $Cookies }
    if ($CustomHost) { $req.Host = $CustomHost }

    if ($Method -eq "POST" -and $null -ne $FormBody) {
        $payload = ($FormBody.GetEnumerator() | ForEach-Object {
            "$([System.Uri]::EscapeDataString([string]$_.Key))=$([System.Uri]::EscapeDataString([string]$_.Value))"
        }) -join "&"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
        $req.ContentType = "application/x-www-form-urlencoded"
        $req.ContentLength = $bytes.Length
        $s = $req.GetRequestStream()
        $s.Write($bytes, 0, $bytes.Length)
        $s.Close()
    }

    try { $resp = $req.GetResponse() }
    catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) {
            return [PSCustomObject]@{ StatusCode = 0; Location = ""; Body = $_.Exception.Message }
        }
    }

    $httpResp = [System.Net.HttpWebResponse]$resp
    $reader = New-Object System.IO.StreamReader($httpResp.GetResponseStream())
    $body = $reader.ReadToEnd()
    $reader.Close()

    $out = [PSCustomObject]@{
        StatusCode = [int]$httpResp.StatusCode
        Location   = $httpResp.Headers["Location"]
        Body       = $body
    }
    $httpResp.Close()
    return $out
}

function Extract-Csrf {
    param([string]$Html)
    return ([regex]::Match($Html, 'name="_csrf_token"\s+value="([^"]+)"')).Groups[1].Value
}

Write-Host "`n=== [A] LOGOUT METHOD & CSRF ENFORCEMENT ===" -ForegroundColor Cyan
$jarA = New-Object System.Net.CookieContainer
$getLogout = Invoke-HttpProbe -Method "GET" -Path "/logout" -Cookies $jarA
Write-Host ("GET /logout (should be 405 Method Not Allowed) -> HTTP {0}" -f $getLogout.StatusCode)

$badPostLogout = Invoke-HttpProbe -Method "POST" -Path "/logout" -FormBody @{ _csrf_token = "bad_token" } -Cookies $jarA
Write-Host ("POST /logout (bad CSRF) -> HTTP {0} | Location: {1}" -f $badPostLogout.StatusCode, $badPostLogout.Location)

Write-Host "`n=== [B] ADMIN -> GUEST SESSION TRANSITION ===" -ForegroundColor Cyan
$jarB = New-Object System.Net.CookieContainer
$accGet = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarB
$tokB = Extract-Csrf -Html $accGet.Body

$adminIn = Invoke-HttpProbe -Method "POST" -Path "/access" -Cookies $jarB -FormBody @{
    _csrf_token = $tokB
    mode        = "login"
    identifier  = $AdminUser
    password    = $AdminPass
}
Write-Host ("Admin login -> HTTP {0} | Location: {1}" -f $adminIn.StatusCode, $adminIn.Location)

$adminCheck1 = Invoke-HttpProbe -Method "GET" -Path "/admin" -Cookies $jarB
Write-Host ("GET /admin as admin -> HTTP {0}" -f $adminCheck1.StatusCode)

# Attempt guest login on the same session jar
$accGet2 = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarB
$tokB2 = Extract-Csrf -Html $accGet2.Body
$guestIn = Invoke-HttpProbe -Method "POST" -Path "/access" -Cookies $jarB -FormBody @{
    _csrf_token = $tokB2
    mode        = "login"
    identifier  = "b7mid"
    password    = "WrongGuestPass"
}
$adminCheck2 = Invoke-HttpProbe -Method "GET" -Path "/admin" -Cookies $jarB
Write-Host ("GET /admin after failed guest attempt on same jar -> HTTP {0} | Location: {1}" -f $adminCheck2.StatusCode, $adminCheck2.Location)

Write-Host "`n=== [C] LOCKOUT BYPASS CHECK (CASE VARIATION) ===" -ForegroundColor Cyan
$jarC = New-Object System.Net.CookieContainer
$cPage = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarC
$cTok = Extract-Csrf -Html $cPage.Body
for ($i = 1; $i -le 5; $i++) {
    Invoke-HttpProbe -Method "POST" -Path "/access" -Cookies $jarC -FormBody @{
        _csrf_token = $cTok
        mode        = "login"
        identifier  = $AdminUser
        password    = "Bad_$i"
    } | Out-Null
    $cPage = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarC
    $cTok = Extract-Csrf -Html $cPage.Body
}
$caseProbe = Invoke-HttpProbe -Method "POST" -Path "/access" -Cookies $jarC -FormBody @{
    _csrf_token = $cTok
    mode        = "login"
    identifier  = "eze23"
    password    = $AdminPass
}
$cAfter = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarC
Write-Host ("Lowercase 'eze23' with valid pass during lock -> POST HTTP {0} | Loc: {1} | LockMsg: {2}" -f $caseProbe.StatusCode, $caseProbe.Location, ($cAfter.Body -match "Too many failed attempts"))

Write-Host "`n=== [D] TRAVERSAL & OVERSIZED INPUT ON /jobs/5/apply ===" -ForegroundColor Cyan
$jarD = New-Object System.Net.CookieContainer
$dAcc = Invoke-HttpProbe -Method "GET" -Path "/access" -Cookies $jarD
$dTok = Extract-Csrf -Html $dAcc.Body
$dEmail = "sec_check_$(Get-Random -Minimum 1000 -Maximum 9999)@example.com"
Invoke-HttpProbe -Method "POST" -Path "/access" -Cookies $jarD -FormBody @{
    _csrf_token = $dTok
    mode        = "register"
    identifier  = $dEmail
    password    = "StrongPass123!"
} | Out-Null

$job5 = Invoke-HttpProbe -Method "GET" -Path "/jobs/5" -Cookies $jarD
if ($job5.StatusCode -eq 200) {
    $jTok = Extract-Csrf -Html $job5.Body
    $longNote = ("A" * 2500) + '<img src=x onerror=alert(9)>'
    $applyD = Invoke-HttpProbe -Method "POST" -Path "/jobs/5/apply" -Cookies $jarD -FormBody @{
        _csrf_token = $jTok
        note        = $longNote
        cv_filename = "..\..\..\..\secret\resume.pdf"
    }
    $job5Reload = Invoke-HttpProbe -Method "GET" -Path "/jobs/5" -Cookies $jarD
    Write-Host ("POST /jobs/5/apply (long note + traversal CV) -> HTTP {0} | Loc: {1}" -f $applyD.StatusCode, $applyD.Location)
    Write-Host ("Unescaped <img src=x onerror=...> present: {0}" -f ($job5Reload.Body -match '<img src=x onerror=alert\(9\)>'))
}
else {
    Write-Host ("/jobs/5 returned HTTP {0}" -f $job5.StatusCode)
}

Write-Host "`n=== [E] HOST HEADER CHECK ===" -ForegroundColor Cyan
$hostProbe = Invoke-HttpProbe -Method "GET" -Path "/admin" -CustomHost "evil.example"
Write-Host ("GET /admin with Host: evil.example -> HTTP {0} | Location: {1}" -f $hostProbe.StatusCode, $hostProbe.Location)
