# SafeDelete

Delete through the Recycle Bin, and refuse the targets that are almost always a mistake.

中文: [README.md](README.md)

`Remove-Item` deletes permanently - it never uses the Recycle Bin, with or without `-Force`. This module provides three functions that turn deletion into a reversible operation, and checks the result both before and after it runs.

## Install

```powershell
Import-Module .\SafeDelete\SafeDelete.psd1
```

Or drop `SafeDelete\` into any directory on `$env:PSModulePath` and run `Import-Module SafeDelete`. Works on Windows PowerShell 5.1 and PowerShell 7.

## Usage

```powershell
# Delete: goes to the Recycle Bin by default
Remove-Safely .\build
Remove-Safely .\a.log, .\b.log
Get-ChildItem .\temp | Remove-Safely

# Rehearse: prints what would happen, touches nothing
Remove-Safely .\build -WhatIf

# Look: original path + deletion time, newest first
Get-RecycledItem
Get-RecycledItem -Path D:\work

# Undo
Get-RecycledItem -Path D:\work | Restore-RecycledItem
Restore-RecycledItem -Path D:\work\notes.txt
```

If you alias `rm` to `Remove-Safely`, note that the parameters differ: there is no `-Recurse` (directories recurse by default), and `-Force` means something else here - it releases the guards, it is not "delete read-only items anyway".

## Guards

These targets are refused **unless `-Force` is given**, along with the reason:

| Target | Why it is dangerous |
|---|---|
| A volume root (`D:\`, `E:\`) | Wipes the volume, and such a command is nearly always a mangled path |
| A top-level directory of a volume (`D:\proj`) | On a data volume, top-level directories are usually project roots |
| A path containing `..` | Unnormalised; what it resolves to depends on context |
| A UNC / network path | No Recycle Bin exists there, so the delete would be permanent |
| A tree larger than `-MaxItemsWithoutForce` (1000 by default) | A magnitude check that forces a pause |

`-Force` releases all of the above; `-AllowTopLevel` and `-AllowNetwork` release them individually. `-Permanent` is an explicit opt-out that deletes through `Remove-Item`.

After a delete, the Recycle Bin is re-checked: if the target is gone from disk but never appeared in the bin (the volume has no bin, or the item exceeds the bin's size limit), a warning is raised. Asking for a reversible delete and silently getting an irreversible one is a failure that has to be reported.

## What was measured

Every item below was measured on Windows with both Windows PowerShell 5.1.26100 and PowerShell 7.6.6:

1. **`Remove-Item` never uses the Recycle Bin.** Plain, `-Force`, `-Recurse -Force` and read-only variants - none of them landed in the bin. As a positive control, `Microsoft.VisualBasic.FileIO.FileSystem::DeleteFile(..., SendToRecycleBin)` did. "Force bypasses the Recycle Bin" is a misattribution.
2. **`-Force` actually removes read-only/hidden obstacles and suppresses the confirmation prompt.** Measured in reverse: with a read-only file inside, a delete without `-Force` reports an access error and the read-only file *and its directory survive*.
3. **Dropping `-Force` does not prevent an accidental wipe.** A tree of ordinary files deleted with `Remove-Item -Recurse` (no `-Force`) is removed *silently, with no prompt at all*.
4. **A Recycle Bin entry's display name hides the extension.** `plain.txt` appears in the bin as `plain`; the extension comes separately from `System.FileExtension` (`.txt`), and `System.Recycle.DeletedFrom` gives only the containing directory. All three are needed to rebuild the original path - a name-only reconstruction loses the extension.
5. **`System.Recycle.DateDeleted` is returned in UTC.** The code converts and sanity-checks it (a deletion cannot lie in the future), so both timezone conventions self-correct.
6. **Restore does not depend on a localised verb name.** On a Chinese Windows the Recycle Bin verb is `还原(&E)`, and the widely circulated `InvokeVerb('ESTORE')` and `InvokeVerb('Restore')` *both fail to fire*. Restore therefore works on the bin's own layout: move the `$R` data item back to its original path, then remove the `$I` companion metadata file - exactly what the shell does itself. It works for files and directories and leaves no ghost entry.
7. **Never call `InvokeVerb()` with no argument.** That invokes the default verb and opens a modal dialog. Measured: it **hung the process** in a non-interactive run and had to be killed.

As a **complement** (not a replacement - deletion is still permanent):

```powershell
$PSDefaultParameterValues['Remove-Item:Confirm'] = $true
```

This confirms every `Remove-Item`, and **`-Force` cannot bypass it**; the only way around is writing `-Confirm:$false` explicitly. The cost: every non-interactive delete that loads that profile now fails closed - safe, but it will break unattended scripts.

## Limitations

- Windows only.
- The target volume must have a Recycle Bin; if it does not, the shell deletes permanently (the module warns).
- Items larger than the bin's size limit are deleted permanently too (the module warns).
- Bins are scoped per volume and per user SID: entries deleted by another user or on another machine cannot be restored from here.
- Restore depends on the `$R`/`$I` layout the Recycle Bin has had since Vista; if that layout does not match, the function errors out rather than silently reporting success.

## Tests

```powershell
powershell -NoProfile -File .\tests\Test-SafeDelete.ps1
```

- Precondition: `E:\_safedelete-test\run` must not exist (the suite aborts rather than reuse a directory it cannot account for).
- Everything happens inside `E:\_safedelete-test\run`; nothing outside it is ever a delete target.
- Guard cases run with `-WhatIf`, so even if a guard failed, nothing would be deleted.
- The suite leaves entries in the Recycle Bin on purpose - that is the evidence it collects.

## License

MIT, see `LICENSE`.
