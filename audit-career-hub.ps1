$BaseUrl   = "http://127.0.0.1:8000"
$AdminUser = "Eze23"
$AdminPass = "Eza23@"

$CookieJar = New-Object System.Net.CookieContainer

function Send-RawRequest {
    param(
        [string]$Method,
        [string]$Path,
        [hashtable]$FormBody = $null,
        [switch]$FollowRedirects
    )

    $req = [System.Net.HttpWebRequest]::Create("$BaseUrl$Path")
    $req.Method = $Method
    $req.CookieContainer = $CookieJar
    $req.AllowAutoRedirect = [bool]$FollowRedirects
    $req.Timeout = 10000

    if ($Method -eq "POST" -and $null -ne $FormBody) {
        $pairs = @()
        foreach ($k in $FormBody.Keys) {
            $encKey = [System.Uri]::EscapeDataString([string]$k)
            $encVal = [System.Uri]::EscapeDataString([string]$FormBody[$k])
            $pairs += "$encKey=$encVal"
        }
        $payload = $pairs -join "&"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
        $req.ContentType = "application/x-www-form-urlencoded"
        $req.ContentLength = $bytes.Length
        $stream = $req.GetRequestStream()
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Close()
    }

    try {
        $resp = $req.GetResponse()
    }
    catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) {
            return [PSCustomObject]@{
                StatusCode = 0
                Location   = ""
                SetCookie  = ""
                Headers    = @{}
                Body       = $_.Exception.Message
            }
        }
    }

    $httpResp = [System.Net.HttpWebResponse]$resp
    $reader = New-Object System.IO.StreamReader($httpResp.GetResponseStream())
    $body = $reader.ReadToEnd()
    $reader.Close()

    $hdrMap = @{}
    foreach ($h in $httpResp.Headers.AllKeys) {
        $hdrMap[$h] = $httpResp.Headers[$h]
    }

    $result = [PSCustomObject]@{
        StatusCode = [int]$httpResp.StatusCode
        Location   = $httpResp.Headers["Location"]
        SetCookie  = $httpResp.Headers["Set-Cookie"]
        Headers    = $hdrMap
        Body       = $body
    }
    $httpResp.Close()
    return $result
}

function Get-CsrfToken {
    param([string]$Html, [string]$FieldName = "_csrf_token")
    $m = [regex]::Match($Html, "name=""$FieldName""\s+value=""([^""]+)""")
    return $m.Groups[1].Value
}

Write-Host "`n=== [1] BROKEN ACCESS CONTROL (Unauthenticated) ===" -ForegroundColor Cyan
foreach ($route in @("/admin", "/admin/candidates", "/candidate", "/candidate/1", "/candidate/99999")) {
    $r = Send-RawRequest -Method "GET" -Path $route
    $leaked = ($r.Body -match "b7mid|ROLE_USER|Talent-Dossier")
    Write-Host ("GET {0,-22} -> HTTP {1,-3} | Location: {2,-12} | DataLeaked: {3}" -f $route, $r.StatusCode, $r.Location, $leaked)
}

Write-Host "`n=== [2] CSRF & METHOD CHECKS ===" -ForegroundColor Cyan
$badCsrf = Send-RawRequest -Method "POST" -Path "/jobs/1/apply" -FormBody @{ _csrf_token = "invalid_token" }
Write-Host ("POST /jobs/1/apply (bad CSRF) -> HTTP {0} | Location: {1}" -f $badCsrf.StatusCode, $badCsrf.Location)

Write-Host "`n=== [3] BRUTE-FORCE & 30s LOCKOUT CHECK ===" -ForegroundColor Cyan
$CookieJar = New-Object System.Net.CookieContainer
$accessPage = Send-RawRequest -Method "GET" -Path "/access"
$token = Get-CsrfToken -Html $accessPage.Body

for ($i = 1; $i -le 6; $i++) {
    $attempt = Send-RawRequest -Method "POST" -Path "/access" -FormBody @{
        _csrf_token = $token
        mode        = "login"
        identifier  = $AdminUser
        password    = "WrongPass_$i"
    }
    $follow = Send-RawRequest -Method "GET" -Path "/access"
    $lockedMsg = ($follow.Body -match "Too many failed attempts")
    $token = Get-CsrfToken -Html $follow.Body
    Write-Host ("Attempt #{0}: POST HTTP {1} -> LockoutMessageActive: {2}" -f $i, $attempt.StatusCode, $lockedMsg)
}

Write-Host "`n=== [4] VALID ADMIN LOGIN & SESSION HARDENING ===" -ForegroundColor Cyan
$CookieJar = New-Object System.Net.CookieContainer
$loginGet = Send-RawRequest -Method "GET" -Path "/access"
$preCookie = $loginGet.SetCookie
$adminToken = Get-CsrfToken -Html $loginGet.Body

$loginPost = Send-RawRequest -Method "POST" -Path "/access" -FormBody @{
    _csrf_token = $adminToken
    mode        = "login"
    identifier  = $AdminUser
    password    = $AdminPass
}
Write-Host ("Admin Login POST -> HTTP {0} | Location: {1}" -f $loginPost.StatusCode, $loginPost.Location)
Write-Host ("Pre-auth Set-Cookie  : {0}" -f $preCookie)
Write-Host ("Post-auth Set-Cookie : {0}" -f $loginPost.SetCookie)

$adminPage = Send-RawRequest -Method "GET" -Path "/admin"
Write-Host ("GET /admin -> HTTP {0}" -f $adminPage.StatusCode)
foreach ($hdr in @("X-Frame-Options", "X-Content-Type-Options", "Referrer-Policy", "Permissions-Policy")) {
    Write-Host ("  {0,-24}: {1}" -f $hdr, $adminPage.Headers[$hdr])
}

Write-Host "`n=== [5] GUEST FLOW & STORED XSS PAYLOAD CHECK ===" -ForegroundColor Cyan
$CookieJar = New-Object System.Net.CookieContainer
$gGet = Send-RawRequest -Method "GET" -Path "/access"
$gToken = Get-CsrfToken -Html $gGet.Body
$guestLogin = Send-RawRequest -Method "POST" -Path "/access" -FormBody @{
    _csrf_token = $gToken
    mode        = "login"
    identifier  = "b7mid"
    password    = "test1234"
}
Write-Host ("Guest login (b7mid) -> HTTP {0} | Location: {1}" -f $guestLogin.StatusCode, $guestLogin.Location)

$jobPage = Send-RawRequest -Method "GET" -Path "/jobs/1"
if ($jobPage.StatusCode -eq 200) {
    $applyToken = Get-CsrfToken -Html $jobPage.Body
    $xssNote = '<script>alert("xss")</script>" onmouseover="alert(1)'
    $applyPost = Send-RawRequest -Method "POST" -Path "/jobs/1/apply" -FormBody @{
        _csrf_token = $applyToken
        note        = $xssNote
        cv_filename = "../../etc/passwd"
    }
    Write-Host ("POST /jobs/1/apply -> HTTP {0} | Location: {1}" -f $applyPost.StatusCode, $applyPost.Location)
}
else {
    Write-Host ("GET /jobs/1 returned HTTP {0} (adjust job ID if needed)" -f $jobPage.StatusCode)
}
