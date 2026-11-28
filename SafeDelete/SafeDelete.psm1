#Requires -Version 5.1
Set-StrictMode -Version 3.0

# SafeDelete - delete via the Recycle Bin, with guards against catastrophic targets.
# Design notes live in the project README; this file is the implementation.

$script:VbLoaded = $false

function Initialize-SdVb {
    if (-not $script:VbLoaded) {
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        $script:VbLoaded = $true
    }
}

function Get-SdTargetInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LiteralPath,
        [int]$Cap = 1000
    )
    $item = Get-Item -LiteralPath $LiteralPath -Force -ErrorAction Stop
    if ($item -is [System.IO.DirectoryInfo]) {
        $files = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -File -ErrorAction SilentlyContinue |
            Select-Object -First ($Cap + 1))
        $sum = [long]0
        foreach ($f in $files) { $sum += [long]$f.Length }
        [pscustomobject]@{
            Item        = $item
            Count       = $files.Count
            Bytes       = $sum
            CountCapped = ($files.Count -gt $Cap)
        }
    }
    else {
        [pscustomobject]@{
            Item        = $item
            Count       = 1
            Bytes       = [long]$item.Length
            CountCapped = $false
        }
    }
}

function Get-SdGuardReason {
    [CmdletBinding()]
    param(
        [string]$RawPath,
        [Parameter(Mandatory)][string]$FullPath,
        [switch]$AllowTopLevel,
        [switch]$AllowNetwork
    )
    $reasons = New-Object 'System.Collections.Generic.List[string]'
    if ($RawPath -match '\.\.') {
        $reasons.Add('a path containing ".." (not a literal path)')
    }
    if ($FullPath -match '^[A-Za-z]:\\?$') {
        $reasons.Add('a volume root')
    }
    elseif ($FullPath -match '^[A-Za-z]:\\[^\\]+\\?$') {
        if (-not $AllowTopLevel) { $reasons.Add('a top-level directory of a volume') }
    }
    if ($FullPath -like '\\*') {
        if (-not $AllowNetwork) { $reasons.Add('a UNC path, where no Recycle Bin exists and deletion would be permanent') }
    }
    return $reasons.ToArray()
}

function Get-SdOriginalName {
    # The Recycle Bin shows a display name with the extension hidden ('plain'), while
    # System.FileExtension carries it separately ('.txt'). Neither is the original name on its own.
    param([Parameter(Mandatory)]$ShellItem)
    $display = [string]$ShellItem.Name
    $ext = ''
    try { $ext = [string]$ShellItem.ExtendedProperty('System.FileExtension') } catch { }
    if (-not [string]::IsNullOrEmpty($ext) -and
        -not $display.EndsWith($ext, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $display + $ext
    }
    return $display
}

function Get-SdDeletedAt {
    param([Parameter(Mandatory)]$ShellItem)
    try {
        $raw = $ShellItem.ExtendedProperty('System.Recycle.DateDeleted')
        if (-not $raw) { return $null }
        $dt = [datetime]$raw
        # The shell hands this back as UTC on the machines measured so far, but rather than trust
        # that forever, convert and sanity-check: a deletion cannot lie in the future. If treating
        # the value as UTC lands in the future, the value was already local, so keep it as it came.
        $asLocal = [datetime]::SpecifyKind($dt, [System.DateTimeKind]::Utc).ToLocalTime()
        if ($asLocal -gt [datetime]::Now) { return $dt }
        return $asLocal
    }
    catch { }
    return $null
}

function Get-SdBinEntry {
    # One entry per item actually sitting in the Recycle Bin. Items that share an original path
    # (the same file deleted twice) stay separate - collapsing them loses information.
    [CmdletBinding()]
    param()
    $shell = New-Object -ComObject Shell.Application
    $bin = $shell.Namespace(10)
    if ($null -eq $bin) { return }
    foreach ($it in @($bin.Items())) {
        $from = $null
        try { $from = [string]$it.ExtendedProperty('System.Recycle.DeletedFrom') } catch { }
        if ([string]::IsNullOrWhiteSpace($from)) { continue }
        $size = 0
        try { $size = [long]$it.ExtendedProperty('System.Size') } catch { }
        [pscustomobject]@{
            ShellItem    = $it
            OriginalPath = (Join-Path $from (Get-SdOriginalName -ShellItem $it))
            DeletedAt    = Get-SdDeletedAt -ShellItem $it
            Size         = $size
            IsFolder     = [bool]$it.IsFolder
        }
    }
}

function Wait-SdPathReturn {
    param([Parameter(Mandatory)][string]$LiteralPath, [int]$Tries = 10, [int]$DelayMs = 150)
    for ($i = 0; $i -lt $Tries; $i++) {
        if (Test-Path -LiteralPath $LiteralPath) { return $true }
        Start-Sleep -Milliseconds $DelayMs
    }
    return $false
}

function Remove-Safely {
    <#
    .SYNOPSIS
        Deletes files and folders by sending them to the Recycle Bin, so the operation is reversible.
    .DESCRIPTION
        Remove-Item deletes permanently - it never uses the Recycle Bin, with or without -Force.
        Remove-Safely uses the Shell delete path instead, and refuses targets that are almost always
        a mistake: volume roots, top-level directories of a volume, paths containing '..', UNC paths
        (where no Recycle Bin exists), and trees larger than -MaxItemsWithoutForce.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'PSPath')]
        [string[]]$LiteralPath,

        [switch]$Force,
        [switch]$Permanent,
        [int]$MaxItemsWithoutForce = 1000,
        [switch]$AllowTopLevel,
        [switch]$AllowNetwork
    )
    begin {
        Initialize-SdVb
        $script:SdRecycled = New-Object 'System.Collections.Generic.List[string]'
    }
    process {
        foreach ($raw in $LiteralPath) {
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }

            $info = Get-SdTargetInfo -LiteralPath $raw -Cap $MaxItemsWithoutForce
            $full = $info.Item.FullName

            $reasons = @(Get-SdGuardReason -RawPath $raw -FullPath $full `
                    -AllowTopLevel: ($AllowTopLevel -or $Force) -AllowNetwork: ($AllowNetwork -or $Force))
            if ($info.CountCapped -and -not $Force) {
                $reasons += ('a tree holding more than {0} items (raise -MaxItemsWithoutForce, or add -Force)' -f $MaxItemsWithoutForce)
            }
            if ($reasons.Count -gt 0 -and -not $Force) {
                throw ("Refusing to delete '{0}': it is {1}. Add -Force if this really is intended." -f `
                        $full, ($reasons -join '; '))
            }

            $what = if ($Permanent) { 'Permanently delete' } else { 'Send to Recycle Bin' }
            if ($PSCmdlet.ShouldProcess($full, $what)) {
                if ($Permanent) {
                    Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop
                }
                elseif ($info.Item -is [System.IO.DirectoryInfo]) {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                        $full,
                        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                }
                else {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                        $full,
                        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                }
                Write-Verbose ("{0}: {1} ({2} item(s), {3} bytes)" -f $what, $full, $info.Count, $info.Bytes)
                if (-not $Permanent) { $script:SdRecycled.Add($full) }
            }
        }
    }
    end {
        # A Recycle Bin delete can silently degrade into a permanent one: some volumes have no bin,
        # and the Shell deletes permanently when an item exceeds the bin's size limit. Asking for a
        # reversible delete and quietly getting an irreversible one is the failure worth catching.
        if ($script:SdRecycled.Count -eq 0) { return }
        $names = @{}
        foreach ($e in @(Get-SdBinEntry)) { $names[$e.OriginalPath.ToLowerInvariant()] = $true }
        foreach ($p in $script:SdRecycled) {
            if (-not $names.ContainsKey($p.ToLowerInvariant())) {
                Write-Warning ("'{0}' is gone from disk but is NOT in the Recycle Bin - it was most likely deleted permanently (no bin on that volume, or the item exceeds the bin's size limit)." -f $p)
            }
        }
    }
}

function Get-RecycledItem {
    <#
    .SYNOPSIS
        Lists Recycle Bin entries with their original full path and deletion time.
    .DESCRIPTION
        Explorer shows a deletion timestamp but not where an item came from, which makes it impossible
        to tell "the thing I just deleted" from "something deleted weeks ago". This returns both, most
        recent first, and can filter by original-path prefix.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [string]$Path,
        [switch]$Raw
    )
    $prefix = $null
    if ($Path) { $prefix = [IO.Path]::GetFullPath($Path).TrimEnd('\').ToLowerInvariant() }

    $entries = @(Get-SdBinEntry)
    $entries = @($entries | Sort-Object -Property @{Expression = { if ($_.DeletedAt) { $_.DeletedAt } else { [datetime]::MinValue } } } -Descending)

    foreach ($e in $entries) {
        if ($prefix -and -not $e.OriginalPath.ToLowerInvariant().StartsWith($prefix)) { continue }
        $obj = [pscustomobject]@{
            OriginalPath = $e.OriginalPath
            DeletedAt    = $e.DeletedAt
            IsFolder     = $e.IsFolder
            Size         = $e.Size
        }
        if ($Raw) {
            $obj | Add-Member -NotePropertyName ShellItem -NotePropertyValue $e.ShellItem
        }
        $obj
    }
}

function Restore-RecycledItem {
    <#
    .SYNOPSIS
        Restores items from the Recycle Bin back to their original location.
    .DESCRIPTION
        When the same path was deleted more than once, the most recently deleted copy wins.
        Shell verb names are localised and InvokeVerb() fails silently for a name that does not
        exist, so success is decided by re-checking the original path, never by the absence of an error.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('OriginalPath')]
        [string[]]$Path
    )
    begin { $script:SdBinCache = @(Get-SdBinEntry) }
    process {
        foreach ($p in $Path) {
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            $orig = [IO.Path]::GetFullPath($p)
            $key = $orig.ToLowerInvariant()

            $cands = @($script:SdBinCache | Where-Object { $_.OriginalPath.ToLowerInvariant() -eq $key })
            if ($cands.Count -eq 0) {
                Write-Error ("No Recycle Bin entry found for '{0}'" -f $orig)
                continue
            }
            $entry = $cands[0]
            foreach ($c in $cands) {
                if ($c.DeletedAt -and (-not $entry.DeletedAt -or $c.DeletedAt -gt $entry.DeletedAt)) { $entry = $c }
            }
            if ($cands.Count -gt 1) {
                Write-Verbose ("{0} has {1} entries in the bin; restoring the newest ({2})" -f $orig, $cands.Count, $entry.DeletedAt)
            }
            if (-not $PSCmdlet.ShouldProcess($orig, 'Restore from Recycle Bin')) { continue }

            $item = $entry.ShellItem
            $restored = $false
            $how = ''

            # Route 1: undo it the way the shell itself does - move the $R data item back to its
            # original name, then drop the $I companion metadata. This is the primary route because
            # it needs no localised verb name and raises no UI. Measured on this machine: neither
            # InvokeVerb('ESTORE') nor InvokeVerb('Restore') fires on a zh-CN Windows, and
            # InvokeVerb() with no argument opens a modal dialog and hangs a non-interactive run.
            $raw = $null
            try { $raw = [string]$item.Path } catch { }
            if ($raw -and (Test-Path -LiteralPath $raw)) {
                $rawLeaf = Split-Path -Leaf $raw
                if ($rawLeaf.Length -gt 2 -and $rawLeaf.StartsWith('$R')) {
                    $rawDir = Split-Path -Parent $raw
                    $meta = Join-Path $rawDir ('$I' + $rawLeaf.Substring(2))
                    try {
                        Move-Item -LiteralPath $raw -Destination $orig -ErrorAction Stop
                        if (Test-Path -LiteralPath $meta) {
                            Remove-Item -LiteralPath $meta -Force -ErrorAction SilentlyContinue
                        }
                        $restored = Wait-SdPathReturn -LiteralPath $orig -Tries 5
                        if ($restored) { $how = 'moved the $R item back and dropped the $I metadata' }
                    }
                    catch { }
                }
            }

            # Route 2: the shell's verb interface, English names only, as a fallback for layouts
            # where the $R item is not where we expect it.
            if (-not $restored) {
                foreach ($verb in @('ESTORE', 'Restore')) {
                    try { $item.InvokeVerb($verb) } catch { }
                    $restored = Wait-SdPathReturn -LiteralPath $orig
                    if ($restored) { $how = ('InvokeVerb: ' + $verb); break }
                }
            }

            if (-not $restored) {
                Write-Error ("Restore failed for '{0}'. It is still in the Recycle Bin." -f $orig)
            }
            else {
                Write-Verbose ("Restored {0} via {1}" -f $orig, $how)
            }
        }
    }
}

Export-ModuleMember -Function 'Remove-Safely', 'Get-RecycledItem', 'Restore-RecycledItem'
