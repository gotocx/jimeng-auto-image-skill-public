param(
  [ValidateSet("chatgpt", "jimeng")][string]$Provider = "",
  [string]$ConversationUrl,
  [string]$ConversationId,
  [string]$ProfileDir,
  [string]$Browser,
  [string]$QueueFile = "",
  [string]$Manifest = "",
  [string]$WorkspacePoolFile = "",
  [string]$OutDir = "",
  [string]$LogDir = "",
  [int]$Concurrency = 0,
  [switch]$LoginOnly,
  [switch]$ScanOnly
)

$ErrorActionPreference = "Stop"

function Resolve-ProjectRoot {
  param(
    [Parameter(Mandatory = $true)][string]$StartPath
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

function Get-ObjectPropertyValue {
  param(
    $Object,
    [Parameter(Mandatory = $true)][string]$Name
  )

  if ($null -eq $Object) {
    return $null
  }

  $property = $Object.PSObject.Properties[$Name]
  if ($null -eq $property) {
    return $null
  }

  return $property.Value
}

function Normalize-ConfigPath {
  param(
    [string]$PathValue
  )

  if ([string]::IsNullOrWhiteSpace($PathValue)) {
    return ""
  }

  return [System.IO.Path]::GetFullPath($PathValue.Trim())
}

function Normalize-ProviderName {
  param(
    [string]$ProviderName,
    [string]$Fallback = "chatgpt"
  )

  $normalized = [string]$ProviderName
  if ([string]::IsNullOrWhiteSpace($normalized)) {
    return $Fallback
  }

  $lower = $normalized.Trim().ToLowerInvariant()
  if ($lower -in @("chatgpt", "jimeng")) {
    return $lower
  }

  throw "Unsupported provider: $ProviderName"
}

function Convert-ConversationIdToUrl {
  param(
    [string]$Value
  )

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  $trimmed = $Value.Trim()
  if ($trimmed -match '^https://chatgpt\.com/c/[^/\s]+$') {
    return $trimmed
  }

  return "https://chatgpt.com/c/$trimmed"
}

function Convert-JimengConversationIdToUrl {
  param(
    [string]$Value
  )

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  $trimmed = $Value.Trim()
  if ($trimmed -match 'workspace=(\d{1,20})') {
    return "https://jimeng.jianying.com/ai-tool/generate?type=image&workspace=$($Matches[1])"
  }
  if ($trimmed -match '^\d{1,20}$') {
    return "https://jimeng.jianying.com/ai-tool/generate?type=image&workspace=$trimmed"
  }

  return $trimmed
}

function Get-JimengWorkspaceId {
  param(
    [string]$Value
  )

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  $normalized = Convert-JimengConversationIdToUrl -Value $Value
  if ($normalized -match 'workspace=(\d{1,20})') {
    return $Matches[1]
  }

  return ""
}

function Load-JsonConfig {
  param(
    [Parameter(Mandatory = $true)][string]$ConfigFile
  )

  if (-not (Test-Path -LiteralPath $ConfigFile)) {
    return $null
  }

  $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
  if ([string]::IsNullOrWhiteSpace($raw)) {
    return $null
  }

  return $raw | ConvertFrom-Json
}

function Save-JsonConfig {
  param(
    [Parameter(Mandatory = $true)][string]$ConfigFile,
    [Parameter(Mandatory = $true)]$ConfigObject
  )

  $ConfigObject.updatedAt = (Get-Date).ToString("o")
  $configJson = $ConfigObject | ConvertTo-Json -Depth 6
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($ConfigFile, $configJson + [Environment]::NewLine, $utf8NoBom)
}

function Test-IsLegacyUnifiedWorkflowConfig {
  param(
    $RawConfig
  )

  if ($null -eq $RawConfig) {
    return $false
  }

  if ($null -ne (Get-ObjectPropertyValue -Object $RawConfig -Name "providers")) {
    return $true
  }

  foreach ($fieldName in @("browser", "profileDir", "conversationUrl", "manifest", "workspacePoolFile", "outDir", "logDir")) {
    $value = [string](Get-ObjectPropertyValue -Object $RawConfig -Name $fieldName)
    if (-not [string]::IsNullOrWhiteSpace($value)) {
      return $true
    }
  }

  return $false
}

function Normalize-WorkflowMetaConfig {
  param(
    $RawMetaConfig
  )

  $normalized = [ordered]@{
    lastProvider = ""
    updatedAt = ""
  }

  if ($null -eq $RawMetaConfig) {
    return $normalized
  }

  $normalized.updatedAt = [string](Get-ObjectPropertyValue -Object $RawMetaConfig -Name "updatedAt")
  $normalized.lastProvider = Normalize-ProviderName -ProviderName ([string](Get-ObjectPropertyValue -Object $RawMetaConfig -Name "lastProvider")) -Fallback ""

  return $normalized
}

function Get-LegacyWorkflowProviderObject {
  param(
    $LegacyUnifiedConfig,
    [Parameter(Mandatory = $true)][string]$ProviderName
  )

  if ($null -eq $LegacyUnifiedConfig) {
    return $null
  }

  $providers = Get-ObjectPropertyValue -Object $LegacyUnifiedConfig -Name "providers"
  if ($null -ne $providers) {
    $providerConfig = Get-ObjectPropertyValue -Object $providers -Name $ProviderName
    if ($null -ne $providerConfig) {
      return $providerConfig
    }
  }

  if ($ProviderName -eq "chatgpt") {
    foreach ($fieldName in @("browser", "profileDir", "conversationUrl")) {
      $value = [string](Get-ObjectPropertyValue -Object $LegacyUnifiedConfig -Name $fieldName)
      if (-not [string]::IsNullOrWhiteSpace($value)) {
        return $LegacyUnifiedConfig
      }
    }
  }

  return $null
}

function Get-PreferredObjectPropertyValue {
  param(
    $PrimaryObject,
    [Parameter(Mandatory = $true)][string]$Name,
    $FallbackObject
  )

  $primaryValue = [string](Get-ObjectPropertyValue -Object $PrimaryObject -Name $Name)
  if (-not [string]::IsNullOrWhiteSpace($primaryValue)) {
    return $primaryValue
  }

  return [string](Get-ObjectPropertyValue -Object $FallbackObject -Name $Name)
}

function Normalize-WorkflowProviderConfig {
  param(
    [Parameter(Mandatory = $true)][string]$ProviderName,
    $RawProviderConfig,
    $LegacyUnifiedConfig
  )

  $legacyProviderConfig = Get-LegacyWorkflowProviderObject -LegacyUnifiedConfig $LegacyUnifiedConfig -ProviderName $ProviderName

  switch ($ProviderName) {
    "chatgpt" {
      $normalized = [ordered]@{
        provider = "chatgpt"
        updatedAt = ""
        browser = ""
        profileDir = ""
        conversationUrl = ""
      }

      $normalized.updatedAt = [string](Get-ObjectPropertyValue -Object $RawProviderConfig -Name "updatedAt")
      if (-not $normalized.updatedAt) {
        $normalized.updatedAt = [string](Get-ObjectPropertyValue -Object $legacyProviderConfig -Name "updatedAt")
      }
      $normalized.browser = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "browser" -FallbackObject $legacyProviderConfig)
      $normalized.profileDir = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "profileDir" -FallbackObject $legacyProviderConfig)
      $normalized.conversationUrl = Convert-ConversationIdToUrl -Value (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "conversationUrl" -FallbackObject $legacyProviderConfig)
      return $normalized
    }

    "jimeng" {
      $normalized = [ordered]@{
        provider = "jimeng"
        updatedAt = ""
        browser = ""
        profileDir = ""
        conversationUrl = ""
        manifest = ""
        workspacePoolFile = ""
        outDir = ""
        logDir = ""
      }

      $normalized.updatedAt = [string](Get-ObjectPropertyValue -Object $RawProviderConfig -Name "updatedAt")
      if (-not $normalized.updatedAt) {
        $normalized.updatedAt = [string](Get-ObjectPropertyValue -Object $legacyProviderConfig -Name "updatedAt")
      }
      $normalized.browser = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "browser" -FallbackObject $legacyProviderConfig)
      $normalized.profileDir = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "profileDir" -FallbackObject $legacyProviderConfig)

      $rawConversationUrl = [string](Get-ObjectPropertyValue -Object $RawProviderConfig -Name "conversationUrl")
      if (-not $rawConversationUrl) {
        $rawConversationUrl = [string](Get-ObjectPropertyValue -Object $RawProviderConfig -Name "workspaceUrl")
      }
      if (-not $rawConversationUrl) {
        $rawConversationUrl = [string](Get-ObjectPropertyValue -Object $legacyProviderConfig -Name "conversationUrl")
      }
      if (-not $rawConversationUrl) {
        $rawConversationUrl = [string](Get-ObjectPropertyValue -Object $legacyProviderConfig -Name "workspaceUrl")
      }

      $normalized.conversationUrl = Convert-JimengConversationIdToUrl -Value $rawConversationUrl
      $normalized.manifest = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "manifest" -FallbackObject $legacyProviderConfig)
      $normalized.workspacePoolFile = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "workspacePoolFile" -FallbackObject $legacyProviderConfig)
      $normalized.outDir = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "outDir" -FallbackObject $legacyProviderConfig)
      $normalized.logDir = Normalize-ConfigPath -PathValue (Get-PreferredObjectPropertyValue -PrimaryObject $RawProviderConfig -Name "logDir" -FallbackObject $legacyProviderConfig)
      return $normalized
    }
  }

  throw "Unsupported provider: $ProviderName"
}

function Test-WorkflowProviderConfigHasData {
  param(
    [Parameter(Mandatory = $true)][string]$ProviderName,
    [Parameter(Mandatory = $true)]$ProviderConfig
  )

  switch ($ProviderName) {
    "chatgpt" {
      return [bool]($ProviderConfig.browser -or $ProviderConfig.profileDir -or $ProviderConfig.conversationUrl)
    }
    "jimeng" {
      return [bool]($ProviderConfig.browser -or $ProviderConfig.profileDir -or $ProviderConfig.conversationUrl -or $ProviderConfig.manifest -or $ProviderConfig.workspacePoolFile -or $ProviderConfig.outDir -or $ProviderConfig.logDir)
    }
  }

  return $false
}

function Initialize-WorkflowConfigState {
  param(
    [Parameter(Mandatory = $true)][string]$MetaConfigFile,
    [Parameter(Mandatory = $true)][string]$ChatGptConfigFile,
    [Parameter(Mandatory = $true)][string]$JimengConfigFile
  )

  $rawMetaConfig = Load-JsonConfig -ConfigFile $MetaConfigFile
  $rawChatGptConfig = Load-JsonConfig -ConfigFile $ChatGptConfigFile
  $rawJimengConfig = Load-JsonConfig -ConfigFile $JimengConfigFile
  $legacyUnifiedConfig = if (Test-IsLegacyUnifiedWorkflowConfig -RawConfig $rawMetaConfig) { $rawMetaConfig } else { $null }

  $metaConfig = Normalize-WorkflowMetaConfig -RawMetaConfig $rawMetaConfig
  $chatgptConfig = Normalize-WorkflowProviderConfig -ProviderName "chatgpt" -RawProviderConfig $rawChatGptConfig -LegacyUnifiedConfig $legacyUnifiedConfig
  $jimengConfig = Normalize-WorkflowProviderConfig -ProviderName "jimeng" -RawProviderConfig $rawJimengConfig -LegacyUnifiedConfig $legacyUnifiedConfig

  if (-not $metaConfig.lastProvider) {
    if (Test-WorkflowProviderConfigHasData -ProviderName "chatgpt" -ProviderConfig $chatgptConfig) {
      $metaConfig.lastProvider = "chatgpt"
    } elseif (Test-WorkflowProviderConfigHasData -ProviderName "jimeng" -ProviderConfig $jimengConfig) {
      $metaConfig.lastProvider = "jimeng"
    }
  }

  if ($null -ne $legacyUnifiedConfig -or -not (Test-Path -LiteralPath $MetaConfigFile)) {
    Save-JsonConfig -ConfigFile $MetaConfigFile -ConfigObject $metaConfig
  }
  if ($null -ne $legacyUnifiedConfig -or -not (Test-Path -LiteralPath $ChatGptConfigFile)) {
    Save-JsonConfig -ConfigFile $ChatGptConfigFile -ConfigObject $chatgptConfig
  }
  if ($null -ne $legacyUnifiedConfig -or -not (Test-Path -LiteralPath $JimengConfigFile)) {
    Save-JsonConfig -ConfigFile $JimengConfigFile -ConfigObject $jimengConfig
  }

  return [ordered]@{
    meta = $metaConfig
    providers = [ordered]@{
      chatgpt = $chatgptConfig
      jimeng = $jimengConfig
    }
  }
}

function Stop-BrowserProcesses {
  param(
    [Parameter(Mandatory = $true)][string]$BrowserPath,
    [Parameter(Mandatory = $true)][string]$ProviderName
  )

  $browserName = [System.IO.Path]::GetFileName($BrowserPath)
  if (-not $browserName) {
    return
  }

  $taskListExe = Join-Path $env:SystemRoot "System32\tasklist.exe"
  $taskKillExe = Join-Path $env:SystemRoot "System32\taskkill.exe"

  if (-not (Test-Path -LiteralPath $taskListExe) -or -not (Test-Path -LiteralPath $taskKillExe)) {
    return
  }

  $taskListOutput = & $taskListExe /FO CSV /NH /FI "IMAGENAME eq $browserName" 2>$null
  if ($LASTEXITCODE -ne 0) {
    return
  }

  $joinedOutput = ($taskListOutput | Out-String).Trim()
  if (-not $joinedOutput -or $joinedOutput -match 'INFO:\s+No tasks are running') {
    return
  }

  Write-Host "[$ProviderName] detected running browser process: $browserName"
  Write-Host "[$ProviderName] stopping browser via taskkill.exe /F /T /IM $browserName"
  & $taskKillExe /F /T /IM $browserName | Out-Host
  Start-Sleep -Seconds 2
}

$ProjectRoot = Resolve-ProjectRoot -StartPath $PSScriptRoot
$DefaultWorkRoot = Join-Path $ProjectRoot ".auto-image-workflow-data"
$DefaultQueueDir = Join-Path $DefaultWorkRoot "queues"
$DefaultOutDir = Join-Path $DefaultWorkRoot "output"
$DefaultLogDir = Join-Path $DefaultWorkRoot "logs"
$MetaConfigFile = Join-Path $DefaultWorkRoot "workflow-config.json"
$ChatGptConfigFile = Join-Path $DefaultWorkRoot "workflow-config.chatgpt.json"
$JimengConfigFile = Join-Path $DefaultWorkRoot "workflow-config.jimeng.json"
$ChatGptRoot = Join-Path $PSScriptRoot "providers\chatgpt"
$DefaultChatGptQueueFile = Join-Path $ChatGptRoot "queues\all.template.json"
$ChatGptScript = Join-Path $ChatGptRoot "scripts\chatgptConversationGenerate.mjs"
$JimengRoot = Join-Path $PSScriptRoot "providers\jimeng"
$JimengScript = Join-Path $JimengRoot "scripts\jimengBatchGenerate.mjs"
$DefaultJimengManifest = Join-Path $DefaultQueueDir "image-manifest.json"
$DefaultJimengWorkspacePoolFile = Join-Path $DefaultQueueDir "workspace-pool.json"

foreach ($dir in @($DefaultWorkRoot, $DefaultQueueDir, $DefaultOutDir, $DefaultLogDir)) {
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
}

if ($ConversationUrl -and $ConversationId) {
  throw "Provide either -ConversationId or -ConversationUrl, but not both."
}

$configState = Initialize-WorkflowConfigState -MetaConfigFile $MetaConfigFile -ChatGptConfigFile $ChatGptConfigFile -JimengConfigFile $JimengConfigFile
$config = $configState.meta
$providerConfigs = $configState.providers
$selectedProvider = if ($Provider) {
  Normalize-ProviderName -ProviderName $Provider
} elseif ($config.lastProvider) {
  Normalize-ProviderName -ProviderName $config.lastProvider
} else {
  "chatgpt"
}

switch ($selectedProvider) {
  "chatgpt" {
    $providerConfig = $providerConfigs.chatgpt
    if (-not (Test-Path -LiteralPath $ChatGptScript)) {
      throw "ChatGPT script not found: $ChatGptScript"
    }

    $resolvedConversationUrl = ""
    if ($ConversationId) {
      $resolvedConversationUrl = Convert-ConversationIdToUrl -Value $ConversationId
    } elseif ($ConversationUrl) {
      $resolvedConversationUrl = Convert-ConversationIdToUrl -Value $ConversationUrl
    } elseif ($providerConfig.conversationUrl) {
      $resolvedConversationUrl = Convert-ConversationIdToUrl -Value $providerConfig.conversationUrl
    }

    if (-not $Browser -and $providerConfig.browser) {
      $Browser = [string]$providerConfig.browser
    }
    if (-not $ProfileDir -and $providerConfig.profileDir) {
      $ProfileDir = [string]$providerConfig.profileDir
    }
    if (-not $QueueFile) {
      $QueueFile = $DefaultChatGptQueueFile
    }
    if (-not $OutDir) {
      $OutDir = $DefaultOutDir
    }
    if (-not $LogDir) {
      $LogDir = $DefaultLogDir
    }

    if (-not $Browser) {
      throw "Missing ChatGPT browser path. Provide -Browser or set browser in $ChatGptConfigFile"
    }
    if (-not $ProfileDir) {
      throw "Missing ChatGPT profile directory. Provide -ProfileDir or set profileDir in $ChatGptConfigFile"
    }

    $resolvedBrowser = Normalize-ConfigPath -PathValue $Browser
    $resolvedProfileDir = Normalize-ConfigPath -PathValue $ProfileDir
    $resolvedQueueFile = Normalize-ConfigPath -PathValue $QueueFile
    $resolvedOutDir = Normalize-ConfigPath -PathValue $OutDir
    $resolvedLogDir = Normalize-ConfigPath -PathValue $LogDir

    foreach ($dir in @($resolvedOutDir, $resolvedLogDir)) {
      if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
      }
    }

    $config.lastProvider = "chatgpt"
    $providerConfig.browser = $resolvedBrowser
    $providerConfig.profileDir = $resolvedProfileDir
    $providerConfig.conversationUrl = $resolvedConversationUrl
    Save-JsonConfig -ConfigFile $MetaConfigFile -ConfigObject $config
    Save-JsonConfig -ConfigFile $ChatGptConfigFile -ConfigObject $providerConfig
    Write-Host "[chatgpt] meta config file: $MetaConfigFile"
    Write-Host "[chatgpt] provider config file: $ChatGptConfigFile"

    $args = @(
      $ChatGptScript,
      "--profile-dir", $resolvedProfileDir,
      "--browser", $resolvedBrowser
    )

    $sessionFile = Join-Path $resolvedLogDir ("session-" + [Guid]::NewGuid().ToString("N") + ".json")
    $args += @("--session-out", $sessionFile)

    Stop-BrowserProcesses -BrowserPath $resolvedBrowser -ProviderName "chatgpt"

    if ($resolvedConversationUrl) {
      $args += @("--conversation-url", $resolvedConversationUrl)
    }
    if ($resolvedQueueFile) {
      $args += @("--queue-file", $resolvedQueueFile)
    }
    if ($resolvedOutDir) {
      $args += @("--out-dir", $resolvedOutDir)
    }
    if ($resolvedLogDir) {
      $args += @("--log-dir", $resolvedLogDir)
    }
    if ($LoginOnly) {
      $args += "--login-only"
    } else {
      $args += "--force"
    }

    node @args
    $exitCode = $LASTEXITCODE

    try {
      $finalConversationUrl = $resolvedConversationUrl
      if (Test-Path -LiteralPath $sessionFile) {
        $sessionMetaRaw = [System.IO.File]::ReadAllText($sessionFile, [System.Text.Encoding]::UTF8)
        if (-not [string]::IsNullOrWhiteSpace($sessionMetaRaw)) {
          $sessionMeta = $sessionMetaRaw | ConvertFrom-Json
          if ($sessionMeta.conversationUrl) {
            $finalConversationUrl = Convert-ConversationIdToUrl -Value ([string]$sessionMeta.conversationUrl)
          }
        }
      }

      $config.lastProvider = "chatgpt"
      $providerConfig.browser = $resolvedBrowser
      $providerConfig.profileDir = $resolvedProfileDir
      $providerConfig.conversationUrl = $finalConversationUrl
      Save-JsonConfig -ConfigFile $MetaConfigFile -ConfigObject $config
      Save-JsonConfig -ConfigFile $ChatGptConfigFile -ConfigObject $providerConfig
    } finally {
      if (Test-Path -LiteralPath $sessionFile) {
        Remove-Item -LiteralPath $sessionFile -Force -ErrorAction SilentlyContinue
      }
    }

    exit $exitCode
  }

  "jimeng" {
    if ($LoginOnly) {
      throw "Provider 'jimeng' does not support -LoginOnly. Use -ScanOnly for login and workspace scan."
    }

    if (-not (Test-Path -LiteralPath $JimengScript)) {
      throw "Jimeng script not found: $JimengScript"
    }

    $providerConfig = $providerConfigs.jimeng

    if (-not $Browser -and $providerConfig.browser) {
      $Browser = [string]$providerConfig.browser
    }
    if (-not $ProfileDir -and $providerConfig.profileDir) {
      $ProfileDir = [string]$providerConfig.profileDir
    }
    $resolvedConversationUrl = ""
    if ($ConversationId) {
      $resolvedConversationUrl = Convert-JimengConversationIdToUrl -Value $ConversationId
    } elseif ($ConversationUrl) {
      $resolvedConversationUrl = Convert-JimengConversationIdToUrl -Value $ConversationUrl
    } elseif ($providerConfig.conversationUrl) {
      $resolvedConversationUrl = Convert-JimengConversationIdToUrl -Value $providerConfig.conversationUrl
    }
    if (-not $Manifest) {
      if ($providerConfig.manifest) {
        $Manifest = [string]$providerConfig.manifest
      } elseif (Test-Path -LiteralPath $DefaultJimengManifest) {
        $Manifest = $DefaultJimengManifest
      }
    }
    if (-not $WorkspacePoolFile) {
      if ($providerConfig.workspacePoolFile) {
        $WorkspacePoolFile = [string]$providerConfig.workspacePoolFile
      } elseif (Test-Path -LiteralPath $DefaultJimengWorkspacePoolFile) {
        $WorkspacePoolFile = $DefaultJimengWorkspacePoolFile
      }
    }
    if (-not $OutDir) {
      $OutDir = if ($providerConfig.outDir) { [string]$providerConfig.outDir } else { $DefaultOutDir }
    }
    if (-not $LogDir) {
      $LogDir = if ($providerConfig.logDir) { [string]$providerConfig.logDir } else { $DefaultLogDir }
    }

    if (-not $Browser) {
      throw "Missing 即梦 browser path. Provide -Browser or set browser in $JimengConfigFile"
    }
    if (-not $ProfileDir) {
      throw "Missing 即梦 profile directory. Provide -ProfileDir or set profileDir in $JimengConfigFile"
    }
    if (-not $Manifest) {
      throw "Missing 即梦 manifest. Provide -Manifest or set manifest in $JimengConfigFile"
    }

    $resolvedBrowser = Normalize-ConfigPath -PathValue $Browser
    $resolvedProfileDir = Normalize-ConfigPath -PathValue $ProfileDir
    $resolvedManifest = Normalize-ConfigPath -PathValue $Manifest
    $resolvedWorkspacePoolFile = Normalize-ConfigPath -PathValue $WorkspacePoolFile
    $resolvedOutDir = Normalize-ConfigPath -PathValue $OutDir
    $resolvedLogDir = Normalize-ConfigPath -PathValue $LogDir

    foreach ($dir in @($resolvedOutDir, $resolvedLogDir)) {
      if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
      }
    }

    $config.lastProvider = "jimeng"
    $providerConfig.browser = $resolvedBrowser
    $providerConfig.profileDir = $resolvedProfileDir
    $providerConfig.conversationUrl = $resolvedConversationUrl
    $providerConfig.manifest = $resolvedManifest
    $providerConfig.workspacePoolFile = $resolvedWorkspacePoolFile
    $providerConfig.outDir = $resolvedOutDir
    $providerConfig.logDir = $resolvedLogDir
    Save-JsonConfig -ConfigFile $MetaConfigFile -ConfigObject $config
    Save-JsonConfig -ConfigFile $JimengConfigFile -ConfigObject $providerConfig
    Write-Host "[jimeng] meta config file: $MetaConfigFile"
    Write-Host "[jimeng] provider config file: $JimengConfigFile"
    Write-Host "[jimeng] live progress files: $(Join-Path $resolvedLogDir '*.progress.json')"

    $args = @(
      $JimengScript,
      "--manifest", $resolvedManifest,
      "--profile-dir", $resolvedProfileDir,
      "--browser", $resolvedBrowser
    )

    $sessionFile = Join-Path $resolvedLogDir ("session-" + [Guid]::NewGuid().ToString("N") + ".json")
    $args += @("--session-out", $sessionFile)

    Stop-BrowserProcesses -BrowserPath $resolvedBrowser -ProviderName "jimeng"

    if ($resolvedOutDir) {
      $args += @("--out-dir", $resolvedOutDir)
    }
    if ($resolvedLogDir) {
      $args += @("--log-dir", $resolvedLogDir)
    }
    if ($resolvedWorkspacePoolFile) {
      $args += @("--workspace-pool-file", $resolvedWorkspacePoolFile)
    }
    $resolvedWorkspaceId = Get-JimengWorkspaceId -Value $resolvedConversationUrl
    if ($resolvedWorkspaceId) {
      $args += @("--workspace-id", $resolvedWorkspaceId)
    }
    if ($Concurrency -gt 0) {
      $args += @("--concurrency", [string]$Concurrency)
    }
    if ($ScanOnly) {
      $args += "--scan-only"
    }

    node @args
    $exitCode = $LASTEXITCODE

    try {
      $finalConversationUrl = $resolvedConversationUrl
      if (Test-Path -LiteralPath $sessionFile) {
        $sessionMetaRaw = [System.IO.File]::ReadAllText($sessionFile, [System.Text.Encoding]::UTF8)
        if (-not [string]::IsNullOrWhiteSpace($sessionMetaRaw)) {
          $sessionMeta = $sessionMetaRaw | ConvertFrom-Json
          if ($sessionMeta.conversationUrl) {
            $finalConversationUrl = Convert-JimengConversationIdToUrl -Value ([string]$sessionMeta.conversationUrl)
          } elseif ($sessionMeta.workspaceUrl) {
            $finalConversationUrl = Convert-JimengConversationIdToUrl -Value ([string]$sessionMeta.workspaceUrl)
          } elseif ($sessionMeta.workspaceId) {
            $finalConversationUrl = Convert-JimengConversationIdToUrl -Value ([string]$sessionMeta.workspaceId)
          }
        }
      }

      $config.lastProvider = "jimeng"
      $providerConfig.browser = $resolvedBrowser
      $providerConfig.profileDir = $resolvedProfileDir
      $providerConfig.conversationUrl = $finalConversationUrl
      $providerConfig.manifest = $resolvedManifest
      $providerConfig.workspacePoolFile = $resolvedWorkspacePoolFile
      $providerConfig.outDir = $resolvedOutDir
      $providerConfig.logDir = $resolvedLogDir
      Save-JsonConfig -ConfigFile $MetaConfigFile -ConfigObject $config
      Save-JsonConfig -ConfigFile $JimengConfigFile -ConfigObject $providerConfig
    } finally {
      if (Test-Path -LiteralPath $sessionFile) {
        Remove-Item -LiteralPath $sessionFile -Force -ErrorAction SilentlyContinue
      }
    }

    exit $exitCode
  }
}
