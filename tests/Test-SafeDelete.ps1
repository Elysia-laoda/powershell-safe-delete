# End-to-end tests for the SafeDelete module.
# Everything happens inside E:\_safedelete-test\run\ - nothing outside it is ever a delete target.
# Guard tests deliberately run with -WhatIf: if a guard ever fails, nothing is deleted.
# Precondition: E:\_safedelete-test\run must not already exist (abort rather than reuse a dir we
# cannot account for). The suite leaves files in E:\_safedelete-test\run and entries in E:'s
# Recycle Bin on purpose - that is the evidence it collects.
# ASCII labels on purpose. Assertions are locale-independent.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\SafeDelete\SafeDelete.psd1') -Force

$scratch = 'E:\_safedelete-test\run'
if (Test-Path $scratch) { throw "scratch dir already exists: $scratch" }
New-Item -ItemType Directory -Path $scratch | Out-Null

$pass = 0; $fail = 0
function Check($name, $ok, $detail) {
    if ($ok) { $script:pass++; Write-Output ("PASS  " + $name) }
    else { $script:fail++; Write-Output ("FAIL  " + $name + "  -> " + $detail) }
}

# ---------------- fixtures ----------------
Set-Content -LiteralPath 'E:\_safedelete-test\run\plain.txt' -Value 'hello-one'
New-Item -ItemType Directory -Path (Join-Path $scratch 'tree') | Out-Null
Set-Content -LiteralPath 'E:\_safedelete-test\run\tree\a.txt' -Value 'A'
Set-Content -LiteralPath 'E:\_safedelete-test\run\tree\b.txt' -Value 'B'
Set-Content -LiteralPath 'E:\_safedelete-test\run\tree\ro.txt' -Value 'RO'
Set-ItemProperty -LiteralPath 'E:\_safedelete-test\run\tree\ro.txt' -Name IsReadOnly -Value $true
New-Item -ItemType Directory -Path (Join-Path $scratch 'many') | Out-Null
1..5 | ForEach-Object { Set-Content -LiteralPath ('E:\_safedelete-test\run\many\f' + $_ + '.txt') -Value ('v' + $_) }
Set-Content -LiteralPath 'E:\_safedelete-test\run\probe.txt' -Value 'probe'
Set-Content -LiteralPath 'E:\_safedelete-test\run\perm.txt' -Value 'perm'
Set-Content -LiteralPath 'E:\_safedelete-test\run\whatif.txt' -Value 'whatif'
Set-Content -LiteralPath 'E:\_safedelete-test\run\quiet.txt' -Value 'quiet'

# ---------------- T1: a file goes to the Recycle Bin, and we can find it ----------------
# The regression this guards: the bin reports the display name ('plain'), not the original
# name ('plain.txt'), so reconstructing a path from Name alone loses the extension.
$w = $null
Remove-Safely 'E:\_safedelete-test\run\plain.txt' -WarningVariable w -WarningAction SilentlyContinue
Check 'T1a file gone from disk' (-not (Test-Path 'E:\_safedelete-test\run\plain.txt'))
$hit = @(Get-RecycledItem -Path $scratch | Where-Object { $_.OriginalPath -eq 'E:\_safedelete-test\run\plain.txt' })
Check 'T1b bin entry carries the full original path WITH extension' ($hit.Count -ge 1) ("matches=" + $hit.Count + " (a name-only reconstruction yields '...\plain', which matches nothing)")
# Get-RecycledItem lists newest first, so $hit[0] is the delete we just performed. Earlier runs
# that recycled the same path leave extra entries on purpose - they are not a failure.
$fresh = ($hit.Count -ge 1 -and $null -ne $hit[0].DeletedAt -and ([datetime]::Now - $hit[0].DeletedAt).TotalMinutes -lt 10)
Check 'T1c newest entry is this run, with a deletion time' $fresh ("DeletedAt=" + $(if ($hit.Count) { $hit[0].DeletedAt } else { '<none>' }))
Check 'T1d no permanent-delete warning was raised' (@($w).Count -eq 0) ("warnings=" + (@($w).Count))

# ---------------- T2: restore brings it back byte-for-byte ----------------
Restore-RecycledItem -Path 'E:\_safedelete-test\run\plain.txt'
$back = Test-Path 'E:\_safedelete-test\run\plain.txt'
Check 'T2a file restored to original location' $back
Check 'T2b content intact' ($back -and ((Get-Content -LiteralPath 'E:\_safedelete-test\run\plain.txt' -Raw).Trim() -eq 'hello-one'))

# ---------------- T2c: which restore route works on this (zh-CN) system ----------------
Remove-Safely 'E:\_safedelete-test\run\probe.txt'
$probeItem = (Get-RecycledItem -Path $scratch -Raw | Where-Object { $_.OriginalPath -eq 'E:\_safedelete-test\run\probe.txt' })[0].ShellItem
$verbNames = @($probeItem.Verbs() | ForEach-Object { $_.Name }) -join ' | '
$rawHits = @()
foreach ($v in @('ESTORE', 'Restore')) {
    try { $probeItem.InvokeVerb($v) } catch { }
    Start-Sleep -Milliseconds 400
    if (Test-Path 'E:\_safedelete-test\run\probe.txt') { $rawHits += $v }
}
Write-Output ("INFO  verbs this system exposes: " + $verbNames)
Write-Output ("INFO  raw InvokeVerb with English names worked? " + ($rawHits.Count -gt 0) + " (tried: ESTORE, Restore)")
if ($rawHits.Count -eq 0) { Restore-RecycledItem -Path 'E:\_safedelete-test\run\probe.txt' }
Check 'T2c module still restores when the English verb names do not' (Test-Path 'E:\_safedelete-test\run\probe.txt')

# ---------------- T3: a folder containing a read-only file ----------------
Remove-Safely 'E:\_safedelete-test\run\tree'
Check 'T3a folder recycled (no -Force needed despite the read-only file)' (-not (Test-Path 'E:\_safedelete-test\run\tree'))
Restore-RecycledItem -Path 'E:\_safedelete-test\run\tree'
$treeFiles = @(Get-ChildItem -LiteralPath 'E:\_safedelete-test\run\tree' -Recurse -File -Force -ErrorAction SilentlyContinue)
Check 'T3b folder restored with all 3 files' ($treeFiles.Count -eq 3) ("count=" + $treeFiles.Count)

# ---------------- T4-T7: the guards ----------------
function ExpectRefusal($name, [scriptblock]$action, $mustMention) {
    try {
        & $action
        Check $name $false 'no exception thrown'
    }
    catch {
        $ok = $_.Exception.Message -like ('*' + $mustMention + '*')
        Check $name $ok ("message: " + $_.Exception.Message)
    }
}

ExpectRefusal 'T4 volume root refused' { Remove-Safely 'E:\' -WhatIf } 'volume root'
ExpectRefusal 'T5 top-level directory of a volume refused' { Remove-Safely 'E:\_safedelete-test' -WhatIf } 'top-level directory'
ExpectRefusal 'T6 path containing ".." refused' { Remove-Safely 'E:\_safedelete-test\run\..\run' -WhatIf } '..'
ExpectRefusal 'T7 nonexistent path errors' { Remove-Safely 'E:\_safedelete-test\run\nope.txt' -WhatIf } 'nope.txt'
ExpectRefusal 'T8 oversized tree refused without -Force' { Remove-Safely 'E:\_safedelete-test\run\many' -MaxItemsWithoutForce 3 -WhatIf } 'MaxItemsWithoutForce'Check 'T8b test root survived the guard tests' (Test-Path 'E:\_safedelete-test\run')

# ---------------- T9: -WhatIf is a no-op ----------------
Remove-Safely 'E:\_safedelete-test\run\whatif.txt' -WhatIf | Out-Null
Check 'T9a -WhatIf left the file in place' (Test-Path 'E:\_safedelete-test\run\whatif.txt')
$wbin = @(Get-RecycledItem -Path $scratch | Where-Object { $_.OriginalPath -eq 'E:\_safedelete-test\run\whatif.txt' })
Check 'T9b -WhatIf put nothing in the bin' ($wbin.Count -eq 0) ("bin hits=" + $wbin.Count)

# ---------------- T10: the -Permanent escape hatch ----------------
Remove-Safely 'E:\_safedelete-test\run\perm.txt' -Permanent
$pbin = @(Get-RecycledItem -Path $scratch | Where-Object { $_.OriginalPath -eq 'E:\_safedelete-test\run\perm.txt' })
Check 'T10a -Permanent deleted it' (-not (Test-Path 'E:\_safedelete-test\run\perm.txt'))
Check 'T10b -Permanent did NOT go to the bin' ($pbin.Count -eq 0) ("bin hits=" + $pbin.Count)

# ---------------- T11: pipeline input, and the post-delete verification pass ----------------
$w2 = $null
Get-Item -LiteralPath 'E:\_safedelete-test\run\quiet.txt' | Remove-Safely -WarningVariable w2 -WarningAction SilentlyContinue
Check 'T11a pipeline input worked' (-not (Test-Path 'E:\_safedelete-test\run\quiet.txt'))
Check 'T11b verification raised no warning for a normal recycle' (@($w2).Count -eq 0) ("warnings=" + (@($w2).Count))
$qbin = @(Get-RecycledItem -Path $scratch | Where-Object { $_.OriginalPath -eq 'E:\_safedelete-test\run\quiet.txt' })
Check 'T11c it is in the bin' ($qbin.Count -ge 1) ("bin hits=" + $qbin.Count + " (an earlier run that recycled the same path leaves a second entry - that is the intended behaviour)")

Write-Output ""
Write-Output ("RESULT  pass=" + $pass + "  fail=" + $fail)
