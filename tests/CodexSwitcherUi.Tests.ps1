function Assert-CodexUi([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "UI regression: $Message" }
}

function Invoke-CodexUiClick($Control) {
    if (-not $Control) { throw "UI regression: controle não encontrado ($script:LastFindTag)." }
    $args = New-Object System.Windows.RoutedEventArgs
    $args.RoutedEvent = [System.Windows.Controls.Primitives.ButtonBase]::ClickEvent
    $args.Source = $Control
    try { $Control.RaiseEvent($args) } catch { throw "Click '$($Control.Tag)' failed: $($_.Exception.Message) $($_.ScriptStackTrace) Portable detail: $script:PortableUiError" }
    $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
}

function Find-CodexUiButton($Root, [string]$Tag) {
    $script:LastFindTag = $Tag
    if ($Root -is [System.Windows.Controls.Button] -and ([string]$Root.Tag -eq $Tag -or [string]$Root.Content -eq $Tag)) { return $Root }
    if ($Root -is [System.Windows.DependencyObject]) {
        if ($Root -is [System.Windows.Media.Visual] -or $Root -is [System.Windows.Media.Media3D.Visual3D]) {
            $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($Root)
            for ($index = 0; $index -lt $count; $index++) {
                $found = Find-CodexUiButton ([System.Windows.Media.VisualTreeHelper]::GetChild($Root, $index)) $Tag
                if ($found) { return $found }
            }
        }
        foreach ($child in [System.Windows.LogicalTreeHelper]::GetChildren($Root)) {
            if ($child -is [System.Windows.DependencyObject]) { $found = Find-CodexUiButton $child $Tag; if ($found) { return $found } }
        }
    }
    return $null
}

function Invoke-CodexSwitcherUiTests {
    $window.Show()
    $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    Assert-CodexUi $window.IsVisible 'a janela integrada abre e permanece visível'

    Invoke-CodexUiClick (F AddButton)
    $script:AddField.Text = ''
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi ($popup.IsOpen -and $script:AddErrorText.Text -match 'Digite') 'nome vazio mostra erro sem fechar a janela'
    Invoke-CodexUiClick $script:PopoverCloseButton
    Assert-CodexUi ($window.IsVisible -and $script:Accounts.Count -eq 2) 'cancelar cadastro fecha apenas o popover'

    Invoke-CodexUiClick (F AddButton)
    $script:AddField.Text = 'Trabalho'
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi ($popup.IsOpen -and $script:AddErrorText.Text -match 'Já existe') 'nome duplicado é rejeitado no popover'
    Invoke-CodexUiClick $script:PopoverCloseButton

    Invoke-CodexUiClick (F AddButton)
    $script:AddField.Text = 'Teste UI'
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi ($script:Accounts.Count -eq 3 -and @($script:Accounts | Where-Object Name -EQ 'Teste UI').Count -eq 1) 'cadastro válido persiste pela UI integrada'
    Assert-CodexUi $window.IsVisible 'fechar o popover de cadastro mantém a janela principal aberta'

    Invoke-CodexUiClick (F ManageButton)
    $key = [string](@($script:Accounts | Where-Object Name -EQ 'Teste UI')[0].Key)
    Invoke-CodexUiClick $script:Rows[$key].Manage
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Renomear')
    $script:RenameField.Text = 'Conta de Teste'
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi (@($script:Accounts | Where-Object Name -EQ 'Conta de Teste').Count -eq 1) 'renomeação persiste pela UI integrada'

    Invoke-CodexUiClick $script:Rows[$key].Manage
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Refazer login')
    Assert-CodexUi $popup.IsOpen 'Refazer login abre seu popover contextual'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Cancelar')
    Assert-CodexUi (@($script:Accounts | Where-Object Key -EQ $key).Count -eq 1 -and $window.IsVisible) 'cancelar Refazer login preserva conta e janela'

    Invoke-CodexUiClick (F BackButton)
    $personal = @($script:Accounts | Where-Object Key -EQ 'pessoal')[0]
    Invoke-CodexUiClick $script:Rows[$personal.Key].Home
    Assert-CodexUi ((Get-CodexSwitcherState -StoreRoot $profilesRoot).preparedProfile -eq 'pessoal') 'alternância integrada prepara o estado sintético sem iniciar o app real'

    $syntheticAuth = Join-Path (Split-Path -Parent $sharedAuth) 'auth.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $syntheticAuth) -Force | Out-Null
    [IO.File]::WriteAllText($syntheticAuth, '{"synthetic":"ui-test-only"}', (New-Object System.Text.UTF8Encoding($false)))
    $identityTimer = New-Object System.Windows.Threading.DispatcherTimer
    $identityTimer.Interval = [TimeSpan]::FromMilliseconds(100)
    $identityTimer.Add_Tick({
        if ($script:IdentityDialog) {
            $identityButton = Find-CodexUiButton $script:IdentityDialog.Content 'pessoal'
            if ($identityButton) { Invoke-CodexUiClick $identityButton; $identityTimer.Stop() }
        }
    })
    $identityTimer.Start()
    $selectedIdentity = Get-CurrentAccountKey
    $identityTimer.Stop()
    Assert-CodexUi ($selectedIdentity -eq 'pessoal') 'WPF identity chooser associates the selected synthetic account without inferring from matching files'
    Invoke-CodexUiClick (F ManageButton)
    Invoke-CodexUiClick $script:Rows[$personal.Key].Manage
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Salvar login atual')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Salvar login')
    Assert-CodexUi (Test-Path -LiteralPath (Join-Path (Join-Path $profilesRoot 'pessoal') 'auth.json')) 'salvar login atual grava somente no diretório sintético da conta selecionada'

    $renamedPortableAccount = Rename-CodexAccountRecord -Path $accountsPath -Key $key -Name 'Férias da Júlia'
    $renamedPortableAuth = Join-Path (Join-Path $profilesRoot $renamedPortableAccount.Key) 'auth.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $renamedPortableAuth) -Force | Out-Null
    [IO.File]::WriteAllText($renamedPortableAuth, '{"fixture":"RENAMED_UI_ONLY"}', (New-Object System.Text.UTF8Encoding($false)))
    Set-CodexSecretAcl -Path $renamedPortableAuth
    $accentedPortableAccount = Add-CodexAccountRecord -Path $accountsPath -Name 'Conta Pública'
    $accentedPortableAuth = Join-Path (Join-Path $profilesRoot $accentedPortableAccount.Key) 'auth.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $accentedPortableAuth) -Force | Out-Null
    [IO.File]::WriteAllText($accentedPortableAuth, '{"fixture":"ACCENTED_UI_ONLY"}', (New-Object System.Text.UTF8Encoding($false)))
    Set-CodexSecretAcl -Path $accentedPortableAuth
    Assert-CodexUi ($renamedPortableAccount.Key -eq $key -and $renamedPortableAccount.Name -eq 'Férias da Júlia' -and $accentedPortableAccount.Key -ne $accentedPortableAccount.Name) 'portable export fixtures have display names with spaces/accents distinct from stable keys'
    $script:Accounts = @(Get-CodexAccounts -Path $accountsPath)
    Render-Rows

    $uiStateBeforePortable = (Get-CodexSwitcherState -StoreRoot $profilesRoot | ConvertTo-Json -Compress)
    Invoke-CodexUiClick (F ExportAccountsButton)
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'portable:Férias da Júlia')
    Invoke-CodexUiClick $script:PopupSaveButton
    Invoke-CodexUiClick $script:PopupSaveButton
    $script:ExportPasswordOne.Password = 'synthetic-ui-export-passphrase-2026'
    $script:ExportPasswordTwo.Password = 'synthetic-ui-export-passphrase-2026'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Exportar')
    $singleRenamedPreview = @(Get-CodexPortableAccountPreview -Path $script:PortableTestExportPath -Password (ConvertTo-SecureString 'synthetic-ui-export-passphrase-2026' -AsPlainText -Force))
    Assert-CodexUi ($singleRenamedPreview.Count -eq 1 -and $singleRenamedPreview[0].Name -eq 'Férias da Júlia') 'individual export resolves the selected display name to its internal key after account rename'

    Invoke-CodexUiClick (F ExportAccountsButton)
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Todas')
    Assert-CodexUi (@($script:PortableSelection.Keys | Where-Object { $script:PortableSelection[$_] }).Count -gt 0) 'select-all marks the portable export choices'
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi ($popup.IsOpen -and $script:ExportProtectWithPassword) 'password protection is enabled by default in export options'
    Invoke-CodexUiClick $script:PopupSaveButton
    $script:ExportPasswordOne.Password = 'synthetic-ui-export-passphrase-2026'
    $script:ExportPasswordTwo.Password = 'synthetic-ui-export-passphrase-2026'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Exportar')
    Assert-CodexUi (Test-Path -LiteralPath $script:PortableTestExportPath -PathType Leaf) 'export WPF flow creates a portable file from selected saved accounts'
    Assert-CodexUi (-not ([IO.File]::ReadAllText($script:PortableTestExportPath).Contains('ui-test-only'))) 'UI export does not write fixture auth in plaintext'
    $multiplePortablePreview = @(Get-CodexPortableAccountPreview -Path $script:PortableTestExportPath -Password (ConvertTo-SecureString 'synthetic-ui-export-passphrase-2026' -AsPlainText -Force))
    Assert-CodexUi ($multiplePortablePreview.Count -eq 3 -and @($multiplePortablePreview | Where-Object Name -EQ 'Férias da Júlia').Count -eq 1 -and @($multiplePortablePreview | Where-Object Name -EQ 'Conta Pública').Count -eq 1) 'multiple export resolves renamed and accented display names to internal keys'

    Invoke-CodexUiClick (F ExportAccountsButton)
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Todas')
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi $script:ExportProtectWithPassword 'each export starts with protection enabled'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'ProtectionToggle')
    Invoke-CodexUiClick $script:PopupSaveButton
    Assert-CodexUi ($popup.IsOpen -and (Find-CodexUiButton $popup.Child 'ConfirmUnprotectedExport')) 'unprotected export requires a separate explicit warning confirmation'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Cancelar')
    Assert-CodexUi (-not (Test-Path -LiteralPath $script:PortableTestUnprotectedExportPath) -and $window.IsVisible) 'canceling the unprotected warning creates no file and keeps the UI open'

    Invoke-CodexUiClick (F ExportAccountsButton)
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Todas')
    Invoke-CodexUiClick $script:PopupSaveButton
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'ProtectionToggle')
    Invoke-CodexUiClick $script:PopupSaveButton
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'ConfirmUnprotectedExport')
    Assert-CodexUi (Test-Path -LiteralPath $script:PortableTestUnprotectedExportPath -PathType Leaf) 'explicit confirmation completes unprotected UI export'
    $clearEnvelope = [IO.File]::ReadAllText($script:PortableTestUnprotectedExportPath) | ConvertFrom-Json
    $clearAuth = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($clearEnvelope.Payload[0].auth))
    Assert-CodexUi ($clearAuth.Contains('ui-test-only')) 'unprotected export warns and then carries the synthetic auth payload'

    Invoke-CodexUiClick (F ImportAccountsButton)
    Assert-CodexUi ($popup.IsOpen -and $script:ImportPasswordField) 'deferred import continuation opens password prompt for encrypted fixture'
    $script:ImportPasswordField.Password = 'synthetic-ui-passphrase-2026'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Continuar')
    $countBeforeImport = $script:Accounts.Count
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Cancelar')
    Assert-CodexUi ($script:Accounts.Count -eq $countBeforeImport -and $window.IsVisible) 'canceling portable import selection leaves accounts unchanged and keeps the window open'

    Invoke-CodexUiClick (F ImportAccountsButton)
    $script:ImportPasswordField.Password = 'synthetic-ui-passphrase-2026'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Continuar')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'portable:Restored Fixture')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Importar selecionadas')
    $restoredFixture = @($script:Accounts | Where-Object Name -EQ 'Restored Fixture')[0]
    Assert-CodexUi ($restoredFixture -and (Test-Path -LiteralPath (Join-Path (Join-Path $profilesRoot $restoredFixture.Key) 'auth.json') -PathType Leaf)) 'WPF import decrypts and installs only the selected synthetic account'
    Assert-CodexUi ((Get-CodexSwitcherState -StoreRoot $profilesRoot | ConvertTo-Json -Compress) -eq $uiStateBeforePortable) 'portable import leaves prepared and confirmed identity state unchanged'
    $script:PortableTestImportPath = $script:PortableTestUnprotectedImportPath
    Invoke-CodexUiClick (F ImportAccountsButton)
    Assert-CodexUi (-not $script:ImportPasswordField -and $popup.IsOpen) 'unprotected import auto-detects its format without a password prompt'
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'portable:Restored Clear Fixture')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Importar selecionadas')
    Assert-CodexUi (@($script:Accounts | Where-Object Name -EQ 'Restored Clear Fixture').Count -eq 1) 'unprotected UI import accepts the selected synthetic account without a password'
    Assert-CodexUi $window.IsVisible 'export/import popovers and file selection leave the main window available'

    Invoke-CodexUiClick (F BackButton)
    Invoke-CodexUiClick (F ManageButton)
    Invoke-CodexUiClick $script:Rows[$key].Manage
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Remover conta')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Cancelar')
    Assert-CodexUi (@($script:Accounts | Where-Object Key -EQ $key).Count -eq 1) 'cancelar remoção mantém o registro'

    Invoke-CodexUiClick $script:Rows[$key].Manage
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Remover conta')
    Invoke-CodexUiClick (Find-CodexUiButton $popup.Child 'Remover')
    Assert-CodexUi (@($script:Accounts | Where-Object Key -EQ $key).Count -eq 0) 'remoção confirmada atualiza a lista integrada'
    Assert-CodexUi $window.IsVisible 'nenhum popover ou ação de gerenciamento encerra a janela'

    $closeState = [pscustomobject]@{ Open=$true; Completed=$false }
    $script:SyntheticProcessState = $closeState
    $closeAction = { $closeState.Completed = $true }.GetNewClosure()
    Start-ChatGptCloseMonitor -OnClosed $closeAction
    Assert-CodexUi (-not $window.IsEnabled -and -not $closeState.Completed) 'close monitoring runs asynchronously after the confirmation'
    $dispatcherFrame = New-Object System.Windows.Threading.DispatcherFrame
    $releaseTimer = New-Object System.Windows.Threading.DispatcherTimer
    $releaseTimer.Interval = [TimeSpan]::FromMilliseconds(350)
    $releaseTick = { $closeState.Open = $false; $releaseTimer.Stop() }.GetNewClosure()
    $releaseTimer.Add_Tick($releaseTick)
    $frameTimer = New-Object System.Windows.Threading.DispatcherTimer
    $frameTimer.Interval = [TimeSpan]::FromMilliseconds(50)
    $frameTick = { if ($closeState.Completed) { $frameTimer.Stop(); $dispatcherFrame.Continue = $false } }.GetNewClosure()
    $frameTimer.Add_Tick($frameTick)
    $releaseTimer.Start();$frameTimer.Start();[System.Windows.Threading.Dispatcher]::PushFrame($dispatcherFrame)
    Assert-CodexUi ($closeState.Completed -and $window.IsEnabled) 'app-close completion restores the window and invokes the queued switch action'
    $script:SyntheticProcessState = $null
    $window.Close()
    Write-Output 'PASS: WPF integrated UI interactions (synthetic data only)'
}
