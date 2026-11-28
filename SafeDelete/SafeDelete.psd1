@{
    RootModule        = 'SafeDelete.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '3db052b1-fe5f-46e7-b0a8-fb44ae4d6875'
    Author            = 'Elysia-laoda'
    Copyright         = '(c) 2026 Elysia-laoda'
    Description       = 'Delete via the Recycle Bin, with guards against catastrophic targets. Remove-Item is permanent and never uses the Recycle Bin; this module makes deletion reversible and refuses targets that are almost always a mistake.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Remove-Safely', 'Get-RecycledItem', 'Restore-RecycledItem')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('RecycleBin', 'Delete', 'Safety', 'Undo', 'Windows')
            ProjectUri = ''
            LicenseUri = ''
        }
    }
}
