param(
    [Parameter(Mandatory = $true)][string]$GameScripts,
    [string]$Lua = 'lua',
    [string]$InsightScripts
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$resolvedScripts = (Resolve-Path -LiteralPath $GameScripts).Path
$resolvedInsight = if (-not [string]::IsNullOrWhiteSpace($InsightScripts)) {
    (Resolve-Path -LiteralPath $InsightScripts).Path
}
$fixturePath = $null
$archive = [IO.Compression.ZipFile]::OpenRead($resolvedScripts)
try {
    $fixturePath = Join-Path ([IO.Path]::GetTempPath()) ('nightsword-tests-' + [guid]::NewGuid())
    [IO.Directory]::CreateDirectory($fixturePath) | Out-Null
    # Read the installed game's implementation; no game files are modified or bundled.
    foreach ($name in @('class.lua', 'util/sourcemodifierlist.lua', 'components/armor.lua',
        'components/equippable.lua', 'components/finiteuses.lua', 'components/inventory.lua',
        'components/repairable.lua', 'components/repairer.lua', 'components/shadowlevel.lua',
        'components/weapon.lua', 'prefabs/player_common.lua', 'actions.lua', 'componentactions.lua')) {
        $entry = $archive.GetEntry('scripts/' + $name)
        if ($null -eq $entry) { throw "Missing game script: $name" }
        $destination = Join-Path $fixturePath $name
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination)
    }
    Push-Location -LiteralPath (Split-Path -LiteralPath $PSScriptRoot)
    try {
        $testArgs = @('tests/nightsword_spec.lua', $fixturePath)
        if ($null -ne $resolvedInsight) {
            $testArgs += $resolvedInsight
        }
        & $Lua @testArgs
        if ($LASTEXITCODE -ne 0) { throw "Lua tests failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }
} finally {
    $archive.Dispose()
    if ($null -ne $fixturePath -and (Test-Path -LiteralPath $fixturePath)) {
        # Delete only this run's freshly created fixture directory under the system temp path.
        $resolvedFixture = [IO.Path]::GetFullPath($fixturePath)
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if (-not $resolvedFixture.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to clean path outside temp: $resolvedFixture"
        }
        Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
    }
}
