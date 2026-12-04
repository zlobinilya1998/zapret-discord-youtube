# Offline regression test: never starts winws2, changes network settings or installs a service.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File "utils\test wow profiles.ps1"
param(
    [string]$TempRoot = $(if (Test-Path "G:\TMP\opencode") { "G:\TMP\opencode" } else { $env:TEMP })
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

# Reuse the actual install parser and subroutines, but bypass the menu and stop before sc/net.
$parserMatch = [regex]::Match($service, '(?s):: Parsing args\r?\n(.*?):: Creating service')
Assert-True $parserMatch.Success "Cannot locate the service argument parser"
$parser = $parserMatch.Groups[1].Value -replace '(?m)^    pause\r?$', '    exit /b 1'
$strategies = @(Get-ChildItem -LiteralPath $rootDir -Filter "general*.bat")
Assert-True ($strategies.Count -gt 0) "No strategies found"
$wowUdpPorts = "1119,3724,8085,8086"
$wowTcpPorts = "$wowUdpPorts,40002"

New-Item -ItemType Directory -Path (Join-Path $sandbox "utils") | Out-Null
try {
    Copy-Item -LiteralPath $servicePath -Destination (Join-Path $sandbox "service.bat")
    $gameModes = @("disabled", "tcp", "udp", "all")
    $youtubeModes = @("disabled", "ws-fake", "ws-disorder", "ws-disorder2")
    $checks = 0
    foreach ($gameMode in $gameModes) {
        [IO.File]::WriteAllText((Join-Path $sandbox "utils\game_filter.enabled"),
            "mode=$gameMode`r`ntcp=2000-2100`r`nudp=3000-3100`r`n", $utf8)
        $tcpRange = if ($gameMode -in @("tcp", "all")) { "2000-2100" } else { "12" }
        $udpRange = if ($gameMode -in @("udp", "all")) { "3000-3100" } else { "12" }

        foreach ($youtubeMode in $youtubeModes) {
            [IO.File]::WriteAllText((Join-Path $sandbox "utils\youtube_ws.enabled"),
                "mode=$youtubeMode`r`n", $utf8)
            foreach ($strategy in $strategies) {
                $context = "$($strategy.Name), GameFilter=$gameMode, YouTube=$youtubeMode"
                $source = [IO.File]::ReadAllText($strategy.FullName)
                Assert-True ($source.Contains("call service.bat load_game_filter`r`ncall service.bat load_wow") -or
                    $source.Contains("call service.bat load_game_filter`ncall service.bat load_wow")) "Loader order: $context"
                Assert-True ([regex]::Matches($source, '(?m)^%WoWProfile% \^\r?$').Count -eq 1) "Profile insertion: $context"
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
                Assert-True ($launchArgs -ceq $serviceArgs) "Launch/service mismatch: $context`nLaunch: $launchArgs`nService: $serviceArgs"
                Assert-True (-not ($serviceArgs -match '%\w+%')) "Unexpanded variable: $context"
                Assert-True ($serviceArgs.Length + $rootDir.Length + 100 -lt 8191) "cmd length limit: $context"
                Assert-True ($serviceArgs.Contains("--wf-tcp-out=80,443,2053,2083,2087,2096,8443,$wowTcpPorts,$tcpRange ")) "TCP capture ports: $context"
                Assert-True ($serviceArgs.Contains("--wf-udp-out=443,19294-19344,50000-50100,$wowUdpPorts,$udpRange ")) "UDP capture ports: $context"
                Assert-True ([regex]::Matches($serviceArgs, '--name="Whitemane WoW TCP"').Count -eq 1) "WoW TCP count: $context"
                Assert-True ([regex]::Matches($serviceArgs, '--name="Whitemane WoW UDP"').Count -eq 1) "WoW UDP count: $context"
                Assert-True ($serviceArgs.Contains('--name="Whitemane WoW TCP" --filter-tcp=' + $wowTcpPorts + ' --import=i --out-range=-n4 --payload=unknown ')) "WoW TCP settings: $context"
                Assert-True ($serviceArgs.Contains('--name="Whitemane WoW UDP" --filter-udp=' + $wowUdpPorts + ' --import=i --out-range=-n4 --payload=all --lua-desync=fake:blob=ACTIVE_GAME:repeats=10:payload=all --new')) "WoW UDP settings: $context"
                Assert-True ($serviceArgs.IndexOf('--name="Whitemane WoW TCP"') -lt $serviceArgs.IndexOf('--name="Whitemane WoW UDP"')) "WoW profile order: $context"
                Assert-True ($serviceArgs.IndexOf('--name="Whitemane WoW UDP"') -lt $serviceArgs.IndexOf('--name="GameFilter TCP"')) "GameFilter priority: $context"
                $checks++
            }
        }
    }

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
    Write-Host "PASS: $($strategies.Count) strategies, $checks launch/service comparisons, missing/zero GameFilter values"
} finally {
    # Only delete this test's unique sandbox, never the caller's temp root.
    Remove-Item -LiteralPath $sandbox -Recurse -Force
}
