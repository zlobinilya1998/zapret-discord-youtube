# Offline regression test: never starts winws2, changes network settings or installs a service.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File "utils\test wow profiles.ps1"
param(
    [string]$TempRoot = $(if (Test-Path "G:\TMP\opencode") { "G:\TMP\opencode" } else { $env:TEMP }),
    [switch]$Quick
)

$ErrorActionPreference = "Stop"
$rootDir = Split-Path $PSScriptRoot
$servicePath = Join-Path $rootDir "service.bat"
$service = [IO.File]::ReadAllText($servicePath)
$sandbox = Join-Path $TempRoot ("wow profiles " + [guid]::NewGuid().ToString("N"))
$utf8 = New-Object Text.UTF8Encoding($false)

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Write-Batch {
    param([string]$Path, [string]$Text)
    [IO.File]::WriteAllText($Path, ($Text -replace "\r?\n", "`r`n"), $utf8)
}

function Normalize-Args {
    param([string]$Text)
    return ($Text -replace '\s+', ' ').Trim()
}

function Get-RealmActions {
    param([string]$Mode)
    switch ($Mode) {
        "passthrough" { return "" }
        "syndata" { return "--lua-desync=syndata:blob=tls_4pda" }
        "fake" { return "--out-range=-n4 --payload=unknown --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=8:payload=all --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=8:payload=all --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum:payload=all" }
        default { throw "Unknown expected realm mode: $Mode" }
    }
}

function Get-ExpectedRealmProfile {
    param([string]$Realm, [string]$Mode)
    $endpoint = $realmEndpoints[$Realm]
    return Normalize-Args ('--name="' + $endpoint.Name + '" --filter-tcp=' + $endpoint.Ports + ' --ipset="..\lists\ipset-wow-' + $Realm + '.txt" --import=i ' + (Get-RealmActions $Mode) + ' --new')
}

# Reuse the actual install parser and subroutines, but bypass the menu and stop before sc/net.
$parserMatch = [regex]::Match($service, '(?s):: Parsing args\r?\n(.*?):: Creating service')
Assert-True $parserMatch.Success "Cannot locate the service argument parser"
$parser = $parserMatch.Groups[1].Value -replace '(?m)^    pause\r?$', '    exit /b 1'
$strategies = @(Get-ChildItem -LiteralPath $rootDir -Filter "general*.bat")
Assert-True ($strategies.Count -gt 0) "No strategies found"
if ($Quick) { $strategies = @($strategies | Where-Object { $_.Name -in @("general.bat", "general (ALT11).bat") }) }
$wowUdpPorts = "1119,3724,8085,8086"
$wowRealmTcpPorts = "1024-65535"
$wowTcpPorts = "$wowUdpPorts,$wowRealmTcpPorts"
$realmEndpoints = [ordered]@{
    gilneas = @{ Name = "Whitemane Gilneas TCP"; Ports = $wowRealmTcpPorts; IP = "51.255.74.57" }
    frostmourne = @{ Name = "Whitemane Frostmourne TCP"; Ports = $wowRealmTcpPorts; IP = "51.77.216.61" }
    "stormstout-auth" = @{ Name = "Whitemane Stormstout Auth TCP"; Ports = "1118,8081"; IP = "51.255.87.230" }
    stormstout = @{ Name = "Whitemane Stormstout World TCP"; Ports = "8092"; IP = "37.187.147.93" }
}

New-Item -ItemType Directory -Path (Join-Path $sandbox "utils") | Out-Null
try {
    Copy-Item -LiteralPath $servicePath -Destination (Join-Path $sandbox "service.bat")
    New-Item -ItemType Directory -Path (Join-Path $sandbox "lists") | Out-Null
    foreach ($realm in $realmEndpoints.Keys) {
        $listPath = Join-Path $rootDir "lists\ipset-wow-$realm.txt"
        $ips = @(Get-Content -LiteralPath $listPath | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") })
        Assert-True ($ips.Count -eq 1 -and $ips[0] -eq $realmEndpoints[$realm].IP) "Endpoint list must contain only the observed exact IP: $realm"
        Copy-Item -LiteralPath $listPath -Destination (Join-Path $sandbox "lists")
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $rootDir "bin\tls_clienthello_4pda_to.bin")) "Missing syndata blob"
    $gameModes = @("disabled", "tcp", "udp", "all")
    $youtubeModes = @("disabled", "ws-fake", "ws-disorder", "ws-disorder2")
    if ($Quick) {
        $gameModes = @("disabled", "tcp", "all")
        $youtubeModes = @("disabled", "ws-fake", "ws-disorder")
    }
    $realmModes = @("passthrough", "syndata", "fake")
    $settingsPath = Join-Path $sandbox "utils\wow_realms.enabled"
    $realmPairs = New-Object 'Collections.Generic.HashSet[string]'
    $stormstoutModes = New-Object 'Collections.Generic.HashSet[string]'
    $scenario = 0
    $checks = 0
    foreach ($gameMode in $gameModes) {
        [IO.File]::WriteAllText((Join-Path $sandbox "utils\game_filter.enabled"),
            "mode=$gameMode`r`ntcp=2000-2100`r`nudp=3000-3100`r`n", $utf8)
        $tcpRange = if ($gameMode -in @("tcp", "all")) { "2000-2100" } else { "12" }
        $udpRange = if ($gameMode -in @("udp", "all")) { "3000-3100" } else { "12" }

        foreach ($youtubeMode in $youtubeModes) {
            # Cover all nine independent realm-mode pairs without multiplying the entire matrix by nine.
            $pair = $scenario % 9
            $gilneasMode = $realmModes[[int][Math]::Floor($pair / 3)]
            $frostmourneMode = $realmModes[$pair % 3]
            $stormstoutMode = $realmModes[($pair + 1) % 3]
            # Also exercise the longest profiles together with the longest YouTube mode.
            if ($gameMode -eq "all" -and $youtubeMode -eq "ws-fake") {
                $gilneasMode = "fake"
                $frostmourneMode = "fake"
                $stormstoutMode = "fake"
            } elseif ($Quick -and $gameMode -eq "all" -and $youtubeMode -eq "ws-disorder") {
                $gilneasMode = "fake"
                $frostmourneMode = "syndata"
            }
            [void]$realmPairs.Add("$gilneasMode/$frostmourneMode")
            [void]$stormstoutModes.Add($stormstoutMode)
            $scenario++
            $expectedRealmProfiles = @(
                Get-ExpectedRealmProfile "gilneas" $gilneasMode
                Get-ExpectedRealmProfile "frostmourne" $frostmourneMode
                Get-ExpectedRealmProfile "stormstout-auth" $stormstoutMode
                Get-ExpectedRealmProfile "stormstout" $stormstoutMode
            ) -join " "
            [IO.File]::WriteAllText($settingsPath,
                "gilneas=$gilneasMode`r`nfrostmourne=$frostmourneMode`r`nstormstout=$stormstoutMode`r`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $sandbox "utils\youtube_ws.enabled"),
                "mode=$youtubeMode`r`n", $utf8)
            foreach ($strategy in $strategies) {
                $context = "$($strategy.Name), GameFilter=$gameMode, YouTube=$youtubeMode, Gilneas=$gilneasMode, Frostmourne=$frostmourneMode, Stormstout=$stormstoutMode"
                $source = [IO.File]::ReadAllText($strategy.FullName)
                Assert-True ($source.Contains("call service.bat load_game_filter`r`ncall service.bat load_wow") -or
                    $source.Contains("call service.bat load_game_filter`ncall service.bat load_wow")) "Loader order: $context"
                Assert-True ([regex]::Matches($source, '(?m)^%WoWProfile% \^\r?$').Count -eq 1) "Profile insertion: $context"
                Assert-True ([regex]::Matches($source, '(?m)^%WoWRealmProfile% \^\r?$').Count -eq 1) "Realm profile insertion: $context"
                Assert-True ($source.IndexOf("%WoWRealmProfile%") -lt $source.IndexOf("%YoutubeWSProfile%")) "Realms must precede all general profiles: $context"
                Assert-True (-not $source.Contains('set "WOW_PORTS=')) "Duplicated settings: $context"
                $commandMatch = [regex]::Match($source,
                    '(?s)start "zapret: %~n0" /min "%BIN%winws2.exe" (.*)')
                Assert-True $commandMatch.Success "Cannot locate launch command: $context"

                # SET instead of START exercises cmd.exe's real multiline expansion without launching anything.
                $direct = "set args=" + $commandMatch.Groups[1].Value.TrimEnd()
                $harness = @'
@echo off
goto wow_profile_test
'@ + "`r`n" + $service + "`r`n" + @'
:wow_profile_test
setlocal DisableDelayedExpansion
set "BIN=.\"
set "LISTS=..\lists\"
set "LUA=..\lua\"
call "%~dp0service.bat" load_game_filter
call "%~dp0service.bat" load_wow
call "%~dp0service.bat" load_youtube_ws
'@ + "`r`n" + $direct + "`r`n" + @'
echo WOW_LAUNCH_BEGIN
set args
echo WOW_LAUNCH_END
endlocal
setlocal EnableDelayedExpansion
set "selectedFile=%~dp0strategy.bat"
'@ + "`r`n" + $parser + "`r`necho WOW_SERVICE_BEGIN`r`nset args`r`necho WOW_SERVICE_END`r`nexit /b 0`r`n"
                # Exercise the actual absolute paths used by direct launch, not shorter test aliases.
                $harness = $harness.Replace('set "BIN=.\"', 'set "BIN=' + $rootDir + '\bin\"')
                $harness = $harness.Replace('set "LISTS=..\lists\"', 'set "LISTS=' + $rootDir + '\lists\"')
                $harness = $harness.Replace('set "LUA=..\lua\"', 'set "LUA=' + $rootDir + '\lua\"')
                $harnessPath = Join-Path $sandbox "harness.bat"
                Write-Batch $harnessPath $harness
                Write-Batch (Join-Path $sandbox "strategy.bat") $source
                $output = @(& $env:ComSpec /d /c "call `"$harnessPath`"" 2>&1)
                Assert-True ($LASTEXITCODE -eq 0) "cmd failed: $context`n$($output -join "`n")"
                $outputText = $output -join "`n"
                $launchMatch = [regex]::Match($outputText, '(?is)WOW_LAUNCH_BEGIN\nargs=(.*?)\nWOW_LAUNCH_END')
                $serviceMatch = [regex]::Match($outputText, '(?is)WOW_SERVICE_BEGIN\nargs=(.*?)\nWOW_SERVICE_END')
                Assert-True ($launchMatch.Success -and $serviceMatch.Success) "Missing launch/service arguments: $context`n$outputText"
                $launchArgs = Normalize-Args $launchMatch.Groups[1].Value
                $serviceArgs = Normalize-Args ($serviceMatch.Groups[1].Value.Replace('\"', '"') -replace '^--chdir\s+', '')
                $relativeLaunchArgs = $launchArgs.Replace($rootDir + '\bin\', '.\').Replace($rootDir + '\lists\', '..\lists\').Replace($rootDir + '\lua\', '..\lua\')
                Assert-True ($relativeLaunchArgs -ceq $serviceArgs) "Launch/service mismatch: $context`nLaunch: $launchArgs`nService: $serviceArgs"
                Assert-True (-not ($serviceArgs -match '%\w+%')) "Unexpanded variable: $context"
                Assert-True ($launchArgs.Length + $rootDir.Length + 100 -lt 8191) "Direct launch cmd length limit: $context"
                Assert-True ($serviceArgs.Length + $rootDir.Length + 100 -lt 8191) "Service cmd length limit: $context"
                Assert-True ($serviceArgs.Contains("--wf-tcp-out=80,443,2053,2083,2087,2096,8443,$wowTcpPorts,$tcpRange ")) "TCP capture ports: $context"
                Assert-True ($serviceArgs.Contains("--wf-udp-out=443,19294-19344,50000-50100,$wowUdpPorts,$udpRange ")) "UDP capture ports: $context"
                Assert-True ([regex]::Matches($serviceArgs, '--name="Whitemane WoW TCP"').Count -eq 1) "WoW TCP count: $context"
                Assert-True ([regex]::Matches($serviceArgs, '--name="Whitemane WoW UDP"').Count -eq 1) "WoW UDP count: $context"
                foreach ($endpoint in $realmEndpoints.Values) {
                    $profile = [regex]::Escape('--name="' + $endpoint.Name + '"')
                    Assert-True ([regex]::Matches($serviceArgs, $profile).Count -eq 1) "$($endpoint.Name) profile count: $context"
                }
                Assert-True ($serviceArgs.Contains($expectedRealmProfiles)) "Realm IP/port/mode settings and order: $context"
                Assert-True ($serviceArgs.Contains('--name="Whitemane WoW TCP" --filter-tcp=' + $wowUdpPorts + ' --import=i --out-range=-n4 --payload=unknown --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=8:payload=all --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=8:payload=all --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum:payload=all --new')) "WoW auth TCP settings: $context"
                Assert-True ($serviceArgs.Contains('--name="Whitemane WoW UDP" --filter-udp=' + $wowUdpPorts + ' --import=i --out-range=-n4 --payload=all --lua-desync=fake:blob=ACTIVE_GAME:repeats=10:payload=all --new')) "WoW UDP settings: $context"
                Assert-True ($serviceArgs.IndexOf($expectedRealmProfiles) -lt $serviceArgs.IndexOf('--name="Domain Quic"')) "Realm/general profile priority: $context"
                Assert-True ($serviceArgs.IndexOf('--name="Whitemane WoW TCP"') -lt $serviceArgs.IndexOf('--name="Whitemane WoW UDP"')) "WoW profile order: $context"
                Assert-True ($serviceArgs.IndexOf('--name="Whitemane WoW UDP"') -lt $serviceArgs.IndexOf('--name="GameFilter TCP"')) "GameFilter priority: $context"
                $checks++
            }
        }
    }

    Assert-True ($realmPairs.Count -eq 9) "Not all independent realm-mode pairs were tested"
    Assert-True ($stormstoutModes.Count -eq 3) "Not all Stormstout modes were tested"

    # Missing/zero GameFilter values must not produce trailing commas or stale capture ports.
    $probePath = Join-Path $sandbox "probe.bat"
    Write-Batch $probePath @'
@echo off
set "GameFilterTCP="
set "GameFilterUDP="
call "%~dp0service.bat" load_wow
set WF_
set "GameFilterTCP=0"
set "GameFilterUDP=0"
call "%~dp0service.bat" load_wow
set WF_
exit /b 0
'@
    $probe = @(& $env:ComSpec /d /c "call `"$probePath`"" 2>&1)
    Assert-True ($LASTEXITCODE -eq 0) "Missing/zero GameFilter probe failed"
    $expectedProbe = @(
        "WF_TCP=80,443,2053,2083,2087,2096,8443,$wowTcpPorts",
        "WF_UDP=443,19294-19344,50000-50100,$wowUdpPorts"
    )
    Assert-True (($probe -join "`n") -ceq (($expectedProbe + $expectedProbe) -join "`n")) "Invalid missing/zero GameFilter capture ports"

    Write-Batch $probePath @'
@echo off
cd /d "%~dp0"
set "WowGilneasMode=fake"
set "WowFrostmourneMode=fake"
set "WowStormstoutMode=fake"
call "%~dp0service.bat" load_wow
set WowGilneasMode
set WowFrostmourneMode
set WowStormstoutMode
set WoWRealmProfile
exit /b 0
'@
    $settingsCases = @(
        @{ Name = "missing"; Text = $null; Gilneas = "passthrough"; Frostmourne = "passthrough"; Stormstout = "passthrough" },
        @{ Name = "invalid"; Text = "gilneas=unknown`r`nfrostmourne=`r`nstormstout=unknown`r`n"; Gilneas = "passthrough"; Frostmourne = "passthrough"; Stormstout = "passthrough" },
        @{ Name = "partial"; Text = "gilneas=syndata`r`nfrostmourne=unknown`r`n"; Gilneas = "syndata"; Frostmourne = "passthrough"; Stormstout = "passthrough" },
        @{ Name = "legacy"; Text = "gilneas=syndata`r`nfrostmourne=fake`r`n"; Gilneas = "syndata"; Frostmourne = "fake"; Stormstout = "passthrough" },
        @{ Name = "uppercase"; Text = "GILNEAS=SYNDATA`r`nFROSTMOURNE=FAKE`r`nSTORMSTOUT=SYNDATA`r`n"; Gilneas = "SYNDATA"; Frostmourne = "FAKE"; Stormstout = "SYNDATA" },
        @{ Name = "metacharacters"; Text = "gilneas=syndata&echo unsafe>injected.txt`r`nfrostmourne=%PATH%`r`nstormstout=fake&echo unsafe>injected.txt`r`n"; Gilneas = "passthrough"; Frostmourne = "passthrough"; Stormstout = "passthrough" }
    )
    foreach ($case in $settingsCases) {
        if ($null -eq $case.Text) {
            Remove-Item -LiteralPath $settingsPath -ErrorAction SilentlyContinue
        } else {
            [IO.File]::WriteAllText($settingsPath, $case.Text, $utf8)
        }
        $probe = @(& $env:ComSpec /d /c "call `"$probePath`"" 2>&1)
        Assert-True ($LASTEXITCODE -eq 0) "Settings probe failed: $($case.Name)"
        Assert-True ($probe -contains "WowGilneasMode=$($case.Gilneas)") "Gilneas settings fallback: $($case.Name)"
        Assert-True ($probe -contains "WowFrostmourneMode=$($case.Frostmourne)") "Frostmourne settings fallback: $($case.Name)"
        Assert-True ($probe -contains "WowStormstoutMode=$($case.Stormstout)") "Stormstout settings fallback: $($case.Name)"
        $profiles = @($probe | Where-Object { $_ -like "WoWRealmProfile=*" })
        Assert-True ($profiles.Count -eq 1) "Missing realm profiles: $($case.Name)"
        $expected = @(
            Get-ExpectedRealmProfile "gilneas" $case.Gilneas
            Get-ExpectedRealmProfile "frostmourne" $case.Frostmourne
            Get-ExpectedRealmProfile "stormstout-auth" $case.Stormstout
            Get-ExpectedRealmProfile "stormstout" $case.Stormstout
        ) -join " "
        Assert-True ((Normalize-Args $profiles[0].Substring("WoWRealmProfile=".Length)) -ceq $expected) "Realm settings leak/stale profile: $($case.Name)"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $sandbox "injected.txt"))) "Unsafe settings executed"
    }

    # Drive the actual menu with redirected file input, in the sandbox only.
    # A timeout prevents an accidental menu loop from blocking an offline test.
    $menuInput = Join-Path $sandbox "menu-input.txt"
    $selections = @(
        @{ Input = "1`r`n2`r`n`r`n0`r`n"; Frostmourne = "passthrough"; Stormstout = "passthrough" },
        @{ Input = "2`r`n3`r`n`r`n0`r`n"; Frostmourne = "fake"; Stormstout = "passthrough" },
        @{ Input = "3`r`n3`r`n`r`n0`r`n"; Frostmourne = "fake"; Stormstout = "fake" }
    )
    foreach ($selection in $selections) {
        [IO.File]::WriteAllText($menuInput, $selection.Input, $utf8)
        $startInfo = New-Object Diagnostics.ProcessStartInfo
        $startInfo.FileName = $env:ComSpec
        $startInfo.Arguments = '/d /c call "' + (Join-Path $sandbox "service.bat") + '" wow_realms < "' + $menuInput + '"'
        $startInfo.WorkingDirectory = $sandbox
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($startInfo)
        try {
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(5000)) {
                $process.Kill()
                $process.WaitForExit()
                $tail = $stdout.Result
                if ($tail.Length -gt 1500) { $tail = $tail.Substring($tail.Length - 1500) }
                throw "WoW realm menu did not exit after saving. Last output:`n$tail"
            }
            Assert-True ($process.ExitCode -eq 0) "WoW realm menu failed: $($stderr.Result)"
            $saved = [IO.File]::ReadAllText($settingsPath)
            Assert-True ($saved -match '(?m)^gilneas=syndata\r?$') "Menu did not save/preserve Gilneas mode"
            Assert-True ($saved -match "(?m)^frostmourne=$($selection.Frostmourne)\r?$") "Menu did not save/preserve Frostmourne mode"
            Assert-True ($saved -match "(?m)^stormstout=$($selection.Stormstout)\r?$") "Menu did not save/preserve Stormstout mode"
        } finally {
            $process.Dispose()
        }
    }
    # Empty/missing lists must not turn a realm strategy into an any-IP rule.
    $savedModes = [ordered]@{ gilneas = "syndata"; frostmourne = "fake"; "stormstout-auth" = "fake"; stormstout = "fake" }
    foreach ($realm in $realmEndpoints.Keys) {
        $listPath = Join-Path $sandbox "lists\ipset-wow-$realm.txt"
        if ($realm -in @("gilneas", "stormstout-auth")) {
            [IO.File]::WriteAllText($listPath, "# no endpoint addresses`r`n", $utf8)
        } else {
            Remove-Item -LiteralPath $listPath
        }
        $probe = @(& $env:ComSpec /d /c "call `"$probePath`"" 2>&1)
        Assert-True ($LASTEXITCODE -eq 0) "Empty/missing list probe failed: $realm"
        $profiles = @($probe | Where-Object { $_ -like "WoWRealmProfile=*" })
        Assert-True ($profiles.Count -eq 1) "Missing remaining profiles: $realm"
        $expected = @(
            foreach ($otherRealm in $savedModes.Keys) {
                if ($otherRealm -ne $realm) { Get-ExpectedRealmProfile $otherRealm $savedModes[$otherRealm] }
            }
        ) -join " "
        Assert-True ((Normalize-Args $profiles[0].Substring("WoWRealmProfile=".Length)) -ceq $expected) "Empty/missing list was not skipped: $realm"
        Copy-Item -LiteralPath (Join-Path $rootDir "lists\ipset-wow-$realm.txt") -Destination $listPath -Force
    }
    Write-Host "PASS: $($strategies.Count) strategies, $checks launch/service comparisons, 9 Gilneas/Frostmourne mode pairs, all Stormstout modes, missing/zero GameFilter, $($settingsCases.Count) settings fallback cases, menu persistence and empty/missing list guards"
} finally {
    # Only delete this test's unique sandbox, never the caller's temp root.
    Remove-Item -LiteralPath $sandbox -Recurse -Force
}
