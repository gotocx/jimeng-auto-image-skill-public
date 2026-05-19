param(
  [Parameter(Mandatory = $true)][string]$InputImage,
  [string]$OutputImage = "",
  [string]$ReportJson = "",
  [string]$PythonExe = "python",
  [Alias("Tolerance")][double]$ColorTolerance = 56,
  [Alias("EdgeFeather")][int]$Feather = 2,
  [double]$SoftStartDistance = 15,
  [double]$SoftEndDistance = 180,
  [double]$TargetWidthRatio = 0,
  [double]$TargetHeightRatio = 0,
  [switch]$ExportComponents,
  [string]$ComponentSpecFile = "",
  [double]$SubjectWidthRatio = 0,
  [double]$SubjectHeightRatio = 0,
  [int]$OutputWidth = 400,
  [int]$OutputHeight = 400,
  [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-AbsolutePath {
  param(
    [Parameter(Mandatory = $true)][string]$PathValue
  )

  return [System.IO.Path]::GetFullPath($PathValue)
}

function Resolve-ProjectRoot {
  param(
    [Parameter(Mandatory=$true)][string]$StartPath
  )

    $explicitRoot = [string]$env:AUTO_IMAGE_PROJECT_ROOT
    if ([string]::IsNullOrWhiteSpace($explicitRoot)) {
        $explicitRoot = [string]$env:WORKSPACE_ROOT
    }
  if (-not [string]::IsNullOrWhiteSpace($explicitRoot)) {
    return [System.IO.Path]::GetFullPath($explicitRoot.Trim())
  }

  $cursor = [System.IO.Path]::GetFullPath($StartPath)
  while ($true) {
    $marker = Join-Path $cursor ".trae"
    if (Test-Path -LiteralPath $marker) {
      return $cursor
    }

    $parent = Split-Path -Parent $cursor
    if (-not $parent -or $parent -eq $cursor) {
      return [System.IO.Path]::GetFullPath((Get-Location).Path)
    }
    $cursor = $parent
  }
}

function Get-SafeName {
  param(
    [Parameter(Mandatory = $true)][string]$Value
  )

  $invalidPattern = '[<>:"/\\|?*\x00-\x1F]'
  $safe = ($Value -replace $invalidPattern, '-').Trim()
  $safe = $safe -replace '\s+', '-'
  $safe = $safe.Trim('.- ')
  if (-not $safe) {
    return "job"
  }
  return $safe
}

function New-DefaultSessionPaths {
  param(
    [Parameter(Mandatory = $true)][string]$ProjectRoot,
    [Parameter(Mandatory = $true)][string]$ResolvedInput
  )

  $outputRoot = Join-Path $ProjectRoot ".auto-image-workflow-data\output"
  if (-not (Test-Path -LiteralPath $outputRoot)) {
    New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
  }

  $baseName = [System.IO.Path]::GetFileNameWithoutExtension($ResolvedInput)
  $safeName = Get-SafeName -Value $baseName
  $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
  $sessionDir = Join-Path $outputRoot ("{0}-{1}" -f $safeName, $timestamp)
  New-Item -ItemType Directory -Path $sessionDir -Force | Out-Null

  return @{
    OutputImage = Join-Path $sessionDir ("{0}-transparent.png" -f $safeName)
    ReportJson = Join-Path $sessionDir ("{0}-report.json" -f $safeName)
  }
}

$scriptRoot = $PSScriptRoot
$pythonScript = Join-Path $scriptRoot "cutout_cli.py"
if (-not (Test-Path -LiteralPath $pythonScript)) {
  throw "Missing transparent post-processing script: $pythonScript"
}

$resolvedInput = Resolve-AbsolutePath -PathValue $InputImage
if (-not (Test-Path -LiteralPath $resolvedInput)) {
  throw "Input image not found: $resolvedInput"
}

$projectRoot = Resolve-ProjectRoot -StartPath $scriptRoot
if (-not $OutputImage -and -not $ReportJson) {
  $sessionPaths = New-DefaultSessionPaths -ProjectRoot $projectRoot -ResolvedInput $resolvedInput
  $OutputImage = $sessionPaths.OutputImage
  $ReportJson = $sessionPaths.ReportJson
} elseif (-not $OutputImage) {
  $reportBaseDir = [System.IO.Path]::GetDirectoryName((Resolve-AbsolutePath -PathValue $ReportJson))
  $inputBaseName = Get-SafeName -Value ([System.IO.Path]::GetFileNameWithoutExtension($resolvedInput))
  $OutputImage = Join-Path $reportBaseDir ("{0}-transparent.png" -f $inputBaseName)
} elseif (-not $ReportJson) {
  $outputBaseDir = [System.IO.Path]::GetDirectoryName((Resolve-AbsolutePath -PathValue $OutputImage))
  $inputBaseName = Get-SafeName -Value ([System.IO.Path]::GetFileNameWithoutExtension($resolvedInput))
  $ReportJson = Join-Path $outputBaseDir ("{0}-report.json" -f $inputBaseName)
}

$resolvedOutput = Resolve-AbsolutePath -PathValue $OutputImage
$resolvedReport = Resolve-AbsolutePath -PathValue $ReportJson

$outputDir = [System.IO.Path]::GetDirectoryName($resolvedOutput)
$reportDir = [System.IO.Path]::GetDirectoryName($resolvedReport)
foreach ($dir in @($outputDir, $reportDir)) {
  if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
}

$hasTargetCrop = ($TargetWidthRatio -gt 0 -and $TargetHeightRatio -gt 0)
if (($TargetWidthRatio -gt 0 -and $TargetHeightRatio -le 0) -or ($TargetHeightRatio -gt 0 -and $TargetWidthRatio -le 0)) {
  throw "TargetWidthRatio and TargetHeightRatio must be provided together."
}

$hasComponentRatios = ($SubjectWidthRatio -gt 0 -and $SubjectHeightRatio -gt 0)
if (($SubjectWidthRatio -gt 0 -and $SubjectHeightRatio -le 0) -or ($SubjectHeightRatio -gt 0 -and $SubjectWidthRatio -le 0)) {
  throw "SubjectWidthRatio and SubjectHeightRatio must be provided together."
}
if ($ExportComponents -and -not $hasComponentRatios) {
  throw "ExportComponents requires SubjectWidthRatio and SubjectHeightRatio."
}
if ($ComponentSpecFile -and -not (Test-Path -LiteralPath $ComponentSpecFile)) {
  throw "ComponentSpecFile not found: $ComponentSpecFile"
}

$outputName = [System.IO.Path]::GetFileNameWithoutExtension($resolvedInput)
$args = @(
  $pythonScript,
  "--input", $resolvedInput,
  "--output-name", $outputName,
  "--transparent-output", $resolvedOutput,
  "--json-output", $resolvedReport,
  "--color-tolerance", [string]$ColorTolerance,
  "--feather", [string]$Feather,
  "--soft-start-distance", [string]$SoftStartDistance,
  "--soft-end-distance", [string]$SoftEndDistance,
  "--output-width", [string]$OutputWidth,
  "--output-height", [string]$OutputHeight
)

if ($ComponentSpecFile) {
  $resolvedComponentSpecFile = Resolve-AbsolutePath -PathValue $ComponentSpecFile
  $args += @("--component-specs-json", $resolvedComponentSpecFile)
}

if ($hasTargetCrop) {
  $args += @(
    "--target-width-ratio", [string]$TargetWidthRatio,
    "--target-height-ratio", [string]$TargetHeightRatio
  )
}

if ($ExportComponents) {
  $args += @(
    "--export-components",
    "--subject-width-ratio", [string]$SubjectWidthRatio,
    "--subject-height-ratio", [string]$SubjectHeightRatio
  )
}

Write-Host "[auto-image-workflow] transparent post-process"
Write-Host "  input   : $resolvedInput"
Write-Host "  output  : $resolvedOutput"
Write-Host "  report  : $resolvedReport"
Write-Host "  script  : $pythonScript"
Write-Host "  tolerance: $ColorTolerance"
Write-Host "  soft    : $SoftStartDistance -> $SoftEndDistance"
if ($ExportComponents -or $ComponentSpecFile) {
  Write-Host "  components: enabled"
  if ($ExportComponents) {
    Write-Host "  component-canvas: ${OutputWidth}x${OutputHeight}"
    Write-Host "  component-ratio : $SubjectWidthRatio / $SubjectHeightRatio"
  }
} else {
  Write-Host "  components: disabled"
}
if ($ComponentSpecFile) {
  Write-Host "  component-specs: $resolvedComponentSpecFile"
}
if ($hasTargetCrop) {
  Write-Host "  crop-ratio: $TargetWidthRatio / $TargetHeightRatio"
}

& $PythonExe @args
if ($LASTEXITCODE -ne 0) {
  throw "Transparent post-processing failed with exit code $LASTEXITCODE"
}

Write-Host "[auto-image-workflow] done"
Write-Host "  final   : $resolvedOutput"
Write-Host "  report  : $resolvedReport"
exit $LASTEXITCODE
