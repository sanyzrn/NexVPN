# One-time owner-side NexVPN signing setup. Run locally on Windows.
# Creates persistent keys OUTSIDE the public repository; never prints a private key.
# Re-running reuses existing keys and refuses to replace a published identity.
param(
    [string]$BackupDirectory = (Join-Path $env:LOCALAPPDATA "NexVPN\Signing")
)
$ErrorActionPreference = "Stop"
$Repo = "sanyzrn/NexVPN"
$Environment = "android-signing"

function Resolve-Tool([string]$Name, [string[]]$Candidates) {
    $Command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($Command) { return $Command.Source }
    foreach ($Candidate in $Candidates) {
        if ($Candidate -and (Test-Path $Candidate -PathType Leaf)) { return $Candidate }
    }
    throw "$Name is required. Install the tool and run this script again."
}
$Gh = Resolve-Tool "gh.exe" @("$env:ProgramFiles\GitHub CLI\gh.exe")
$Keytool = Resolve-Tool "keytool.exe" @("$env:JAVA_HOME\bin\keytool.exe", "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe")
$OpenSSL = Resolve-Tool "openssl.exe" @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\OpenSSL-Win64\bin\openssl.exe")

& $Gh auth status --hostname github.com 2>$null
if ($LASTEXITCODE -ne 0) {
    & $Gh auth login --hostname github.com --web --git-protocol https
    if ($LASTEXITCODE -ne 0) { throw "GitHub authentication failed." }
}
$Login = (& $Gh api user --jq .login).Trim()
if ($LASTEXITCODE -ne 0 -or $Login -ne "sanyzrn") {
    throw "Sign in as the repository owner (sanyzrn) before continuing."
}
$SecretNames = @(& $Gh secret list --repo $Repo --env $Environment --json name --jq '.[].name')
if ($LASTEXITCODE -ne 0) { throw "Could not inspect protected environment secrets." }
$VarsJson = & $Gh variable list --repo $Repo --json name,value
if ($LASTEXITCODE -ne 0) { throw "Could not inspect the repository verification variables." }
$Vars = @{}
foreach ($Var in ($VarsJson | ConvertFrom-Json)) { $Vars[$Var.name] = $Var.value }

$BackupDirectory = [IO.Path]::GetFullPath($BackupDirectory)
$RepoRoot = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
if ((Test-Path (Join-Path $RepoRoot "app\pubspec.yaml")) -and ($BackupDirectory -eq $RepoRoot -or $BackupDirectory.StartsWith($RepoRoot + "\", [StringComparison]::OrdinalIgnoreCase))) {
    throw "Backups must be outside the repository."
}
$null = New-Item -ItemType Directory -Force -Path $BackupDirectory
$AndroidKey = Join-Path $BackupDirectory "nexvpn-release.p12"
$UpdateKey = Join-Path $BackupDirectory "nexvpn-update-private.pem"
$AndroidCert = Join-Path $BackupDirectory "nexvpn-release.cer"
$UpdatePub = Join-Path $BackupDirectory "nexvpn-update-public.der"
$ExistingAndroid = Test-Path $AndroidKey -PathType Leaf
$ExistingUpdate = Test-Path $UpdateKey -PathType Leaf
if ($ExistingAndroid -xor $ExistingUpdate) {
    throw "A partial key backup exists. Restore the missing original key; never regenerate it."
}
$ExistingSecurity = @($SecretNames | Where-Object { $_ -in @("NEXVPN_ANDROID_KEYSTORE_B64","NEXVPN_UPDATE_PRIVATE_KEY_B64","NEXVPN_SIGNING_PASSWORD") }).Count -gt 0
if (-not $ExistingAndroid -and ($ExistingSecurity -or $Vars.ContainsKey("NEXVPN_ANDROID_CERT_SHA256") -or $Vars.ContainsKey("NEXVPN_UPDATE_PUBLIC_KEY"))) {
    throw "The repository already has a signing identity. Restore your original backup instead of generating new keys."
}

$Secure = Read-Host "Enter your dedicated signing password (at least 20 characters; save it in your password manager)" -AsSecureString
$Bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
try { $Password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($Bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($Bstr) }
if ($Password.Length -lt 20 -or $Password.Contains("`r") -or $Password.Contains("`n")) {
    throw "Use a unique password of at least 20 characters, without newlines."
}

function Set-EnvSecret([string]$Name,[string]$Value) {
    # Supply via stdin, not the command line or terminal output.
    $Info = New-Object System.Diagnostics.ProcessStartInfo
    $Info.FileName = $Gh
    $Info.Arguments = "secret set $Name --repo $Repo --env $Environment"
    $Info.UseShellExecute = $false
    $Info.RedirectStandardInput = $true
    $Process = [System.Diagnostics.Process]::Start($Info)
    try {
        $Process.StandardInput.Write($Value)
        $Process.StandardInput.Close()
        $Process.WaitForExit()
        if ($Process.ExitCode -ne 0) { throw "Could not set secret $Name." }
    } finally { $Process.Dispose() }
}

try {
    $env:NEXVPN_SIGNING_PASSWORD = $Password
    if (-not $ExistingAndroid) {
        $TmpAndroid = "$AndroidKey.new"
        $TmpUpdate = "$UpdateKey.new"
        if ((Test-Path $TmpAndroid) -or (Test-Path $TmpUpdate)) {
            throw "Temporary key files already exist. Inspect or remove only those files before retrying."
        }
        try {
            & $Keytool -genkeypair -storetype PKCS12 -keystore $TmpAndroid -alias nexvpn -keyalg RSA -keysize 3072 -validity 10950 -dname "CN=NexVPN Release" -storepass:env NEXVPN_SIGNING_PASSWORD -keypass:env NEXVPN_SIGNING_PASSWORD
            if ($LASTEXITCODE -ne 0) { throw "Android key creation failed." }
            & $OpenSSL genpkey -algorithm ED25519 -aes-256-cbc -pass env:NEXVPN_SIGNING_PASSWORD -out $TmpUpdate
            if ($LASTEXITCODE -ne 0) { throw "Update signing key creation failed." }
            Move-Item $TmpAndroid $AndroidKey
            Move-Item $TmpUpdate $UpdateKey
        } finally {
            if (Test-Path $TmpAndroid) { Remove-Item -LiteralPath $TmpAndroid }
            if (Test-Path $TmpUpdate) { Remove-Item -LiteralPath $TmpUpdate }
        }
    }

    & $Keytool -exportcert -keystore $AndroidKey -storetype PKCS12 -alias nexvpn -storepass:env NEXVPN_SIGNING_PASSWORD -file $AndroidCert
    if ($LASTEXITCODE -ne 0) { throw "Could not verify the Android key or password." }
    & $OpenSSL pkey -in $UpdateKey -passin env:NEXVPN_SIGNING_PASSWORD -pubout -outform DER -out $UpdatePub
    if ($LASTEXITCODE -ne 0) { throw "Could not verify the update key or password." }
    $CertHash = (Get-FileHash $AndroidCert -Algorithm SHA256).Hash.ToLowerInvariant()
    $Der = [IO.File]::ReadAllBytes($UpdatePub)
    $Prefix = [BitConverter]::ToString($Der[0..11]).Replace("-","")
    if ($Der.Length -ne 44 -or $Prefix -ne "302A300506032B6570032100") {
        throw "Unexpected Ed25519 public key encoding."
    }
    $PublicKey = [Convert]::ToBase64String([byte[]]$Der[12..43])
    foreach ($Pair in @(@("NEXVPN_ANDROID_CERT_SHA256",$CertHash),@("NEXVPN_UPDATE_PUBLIC_KEY",$PublicKey))) {
        if ($Vars.ContainsKey($Pair[0]) -and $Vars[$Pair[0]] -ne $Pair[1]) {
            throw "Local key does not match the repository's existing verification identity."
        }
        if (-not $Vars.ContainsKey($Pair[0])) {
            & $Gh variable set $Pair[0] --repo $Repo --body $Pair[1]
            if ($LASTEXITCODE -ne 0) { throw "Could not save public verification variable $($Pair[0])." }
        }
    }

    Set-EnvSecret "NEXVPN_SIGNING_PASSWORD" $Password
    Set-EnvSecret "NEXVPN_ANDROID_KEYSTORE_B64" ([Convert]::ToBase64String([IO.File]::ReadAllBytes($AndroidKey)))
    Set-EnvSecret "NEXVPN_UPDATE_PRIVATE_KEY_B64" ([Convert]::ToBase64String([IO.File]::ReadAllBytes($UpdateKey)))
    $StoredNames = @(& $Gh secret list --repo $Repo --env $Environment --json name --jq '.[].name')
    if ($LASTEXITCODE -ne 0 -or @(@("NEXVPN_SIGNING_PASSWORD","NEXVPN_ANDROID_KEYSTORE_B64","NEXVPN_UPDATE_PRIVATE_KEY_B64") | Where-Object { $_ -notin $StoredNames }).Count -gt 0) {
        throw "Signing secret presence verification failed."
    }
    Write-Host "Signing identity configured successfully."
    Write-Host "Android certificate SHA-256: $CertHash"
    Write-Host "Encrypted backup directory: $BackupDirectory"
    Write-Host "Copy both encrypted private-key files to a safe offline backup; retain your password separately."
} finally {
    Remove-Item Env:NEXVPN_SIGNING_PASSWORD -ErrorAction SilentlyContinue
    $Password = $null
    $Secure.Dispose()
}
