$ErrorActionPreference = 'Stop'

$project = Join-Path $PSScriptRoot 'Dictator.Windows\Dictator.Windows.csproj'
$artifacts = Join-Path $PSScriptRoot 'artifacts'

foreach ($runtime in @('win-x64', 'win-arm64')) {
    $output = Join-Path $artifacts $runtime
    dotnet publish $project `
        --configuration Release `
        --runtime $runtime `
        --self-contained true `
        -p:PublishSingleFile=true `
        -p:IncludeNativeLibrariesForSelfExtract=true `
        --output $output
    if ($LASTEXITCODE -ne 0) {
        throw "Publishing for $runtime failed with exit code $LASTEXITCODE."
    }
}
