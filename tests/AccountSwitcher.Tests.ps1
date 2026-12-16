$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot '..\src\CodexProfiles\CodexSwitcherCore.psm1'

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
}

function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ($Actual -ne $Expected) { throw "FAIL: $Message (expected '$Expected', got '$Actual')" }
}

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw 'FAIL: auth transaction core must exist and be testable without the desktop app.'
}
Import-Module $modulePath -Force

$testRoot = Join-Path $env:TEMP ('codex-switcher-tests-' + [guid]::NewGuid().ToString('N'))
$storeRoot = Join-Path $testRoot 'profiles'
$sharedHome = Join-Path $testRoot 'shared-codex'
$profileHome = Join-Path $storeRoot 'work'
New-Item -ItemType Directory -Path $storeRoot,$sharedHome,$profileHome -Force | Out-Null

try {
    # The writer must replace the file, preserve a protected recovery copy,
    # and mark the credential as prepared without claiming the app is open.
    $oldAuth = Join-Path $testRoot 'old-auth.fixture'
    $newAuth = Join-Path $testRoot 'new-auth.fixture'
    $sharedAuth = Join-Path $sharedHome 'auth.json'
    [IO.File]::WriteAllText($oldAuth, '{"kind":"synthetic-old","token":"not-a-real-token"}')
    [IO.File]::WriteAllText($newAuth, '{"kind":"synthetic-new","token":"not-a-real-token"}')
    [IO.File]::WriteAllText($sharedAuth, [IO.File]::ReadAllText($oldAuth))

    Set-CodexAuthentication -SourcePath $newAuth -DestinationPath $sharedAuth -StoreRoot $storeRoot -PreparedProfile 'work'
    Assert-Equal ([IO.File]::ReadAllText($sharedAuth)) '{"kind":"synthetic-new","token":"not-a-real-token"}' 'successful switch installs the selected synthetic auth file'
    $state = Get-CodexSwitcherState -StoreRoot $storeRoot
    Assert-Equal $state.preparedProfile 'work' 'successful switch records the prepared account'
    Assert-True (-not $state.appLaunchedProfile) 'preparing auth does not claim the app launched'
    Assert-True (-not $state.confirmedProfile) 'preparing auth does not claim identity was confirmed'
    $authAclText = (& (Join-Path $env:SystemRoot 'System32\icacls.exe') $sharedAuth | Out-String)
    Assert-True ($authAclText -notmatch 'S-1-1-0|Everyone') 'protected auth ACL does not grant access to Everyone'
    $backups = @(Get-ChildItem -LiteralPath (Join-Path $storeRoot 'auth-swap\backups') -File)
    Assert-True ($backups.Count -ge 1) 'successful switch retains a recovery backup'
    $duplicateBytesAuth = Join-Path $profileHome 'auth.json'
    Save-CodexAuthSnapshot -SourcePath $newAuth -DestinationPath $duplicateBytesAuth | Out-Null
    $duplicateBytesState = Get-CodexAccountState -StoreRoot $storeRoot -ProfilesRoot $storeRoot -ProfileKey 'work'
    Assert-True (-not $duplicateBytesState.identityConfirmed) 'matching synthetic auth bytes do not identify the active account'

    # A crash while staging must leave the old credential untouched and discard incomplete copies.
    $stagingTemporary = "$sharedAuth.staging.tmp"
    $stagingBackup = Join-Path (Join-Path $storeRoot 'auth-swap\backups') 'auth-staging.json'
    [IO.File]::WriteAllText($sharedAuth, '{"kind":"synthetic-staging-original"}')
    [IO.File]::WriteAllText($stagingTemporary, '{"kind":"synthetic-partial-new"}')
    [IO.File]::WriteAllText($stagingBackup, '{"kind":"synthetic-partial-backup"}')
    $journalDir = Join-Path $storeRoot 'auth-swap'
    New-Item -ItemType Directory -Path $journalDir -Force | Out-Null
    $stagingJournal = [pscustomobject]@{
        version=1; destinationPath=$sharedAuth; sideBackupPath="$sharedAuth.staging-rollback.bak";
        temporaryPath=$stagingTemporary; persistentBackupPath=$stagingBackup; hadDestination=$true;
        phase='staging'; previousState=(Get-CodexSwitcherState -StoreRoot $storeRoot)
    }
    [IO.File]::WriteAllText((Join-Path $journalDir 'transaction.json'), (ConvertTo-Json $stagingJournal -Depth 8))
    $null = Restore-CodexAuthenticationTransaction -StoreRoot $storeRoot
    Assert-Equal ([IO.File]::ReadAllText($sharedAuth)) '{"kind":"synthetic-staging-original"}' 'staging recovery keeps the existing credential unchanged'
    Assert-True (-not (Test-Path -LiteralPath $stagingTemporary)) 'staging recovery removes an incomplete temporary credential'
    Assert-True (-not (Test-Path -LiteralPath $stagingBackup)) 'staging recovery removes an incomplete backup copy'

    # An interruption after replacement must roll the shared file and state back.
    $rollbackPath = Join-Path $sharedHome '.codex-switcher-interrupted.bak'
    [IO.File]::WriteAllText($rollbackPath, '{"kind":"synthetic-before-interruption"}')
    [IO.File]::WriteAllText($sharedAuth, '{"kind":"synthetic-after-interruption"}')
    $journal = [pscustomobject]@{
        version = 1
        destinationPath = $sharedAuth
        sideBackupPath = $rollbackPath
        temporaryPath = "$sharedAuth.synthetic.tmp"
        hadDestination = $true
        phase = 'replacing'
        previousState = [pscustomobject]@{ version=1; preparedProfile = 'personal'; appLaunchedProfile = 'personal'; confirmedProfile = 'personal'; confirmedAt = '2026-12-01T10:00:00Z' }
    }
    [IO.File]::WriteAllText((Join-Path $journalDir 'transaction.json'), (ConvertTo-Json $journal -Depth 5))
    Restore-CodexAuthenticationTransaction -StoreRoot $storeRoot
    Assert-Equal ([IO.File]::ReadAllText($sharedAuth)) '{"kind":"synthetic-before-interruption"}' 'recovery restores the pre-switch file after interruption'
    Assert-Equal (Get-CodexSwitcherState -StoreRoot $storeRoot).preparedProfile 'personal' 'recovery restores the previous account state'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $journalDir 'transaction.json'))) 'recovery clears the completed journal'

    # A missing or corrupt side backup must fall back to the verified persistent copy.
    $persistentRollback = Join-Path (Join-Path $storeRoot 'auth-swap\backups') 'auth-fallback.json'
    $expectedRollbackHash = (Get-FileHash -LiteralPath $oldAuth -Algorithm SHA256).Hash
    foreach ($backupMode in @('missing-side','corrupt-side')) {
        [IO.File]::WriteAllText($sharedAuth, '{"kind":"synthetic-new-after-interruption"}')
        [IO.File]::WriteAllText($persistentRollback, [IO.File]::ReadAllText($oldAuth))
        $fallbackSide = Join-Path $sharedHome ("auth.json.$backupMode.bak")
        if ($backupMode -eq 'corrupt-side') {
            [IO.File]::WriteAllText($fallbackSide, '{"kind":"synthetic-corrupt-backup"}')
        }
        else {
            Remove-Item -LiteralPath $fallbackSide -Force -ErrorAction SilentlyContinue
        }
        $fallbackJournal = [pscustomobject]@{
            version=1; destinationPath=$sharedAuth; sideBackupPath=$fallbackSide;
            temporaryPath="$sharedAuth.fallback.tmp"; persistentBackupPath=$persistentRollback;
            originalDestinationSha256=$expectedRollbackHash; hadDestination=$true; phase='replacing';
            previousState=(Get-CodexSwitcherState -StoreRoot $storeRoot)
        }
        [IO.File]::WriteAllText((Join-Path $journalDir 'transaction.json'), (ConvertTo-Json $fallbackJournal -Depth 8))
        Restore-CodexAuthenticationTransaction -StoreRoot $storeRoot
        Assert-Equal ((Get-FileHash -LiteralPath $sharedAuth -Algorithm SHA256).Hash) $expectedRollbackHash "$backupMode restores the verified original authentication"
        Assert-True (Test-Path -LiteralPath $persistentRollback -PathType Leaf) "$backupMode preserves the verified persistent backup"
        Assert-Equal ((Get-FileHash -LiteralPath $persistentRollback -Algorithm SHA256).Hash) $expectedRollbackHash "$backupMode keeps the backup bytes intact"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $journalDir 'transaction.json'))) "$backupMode clears the journal only after recovery"
    }

    # If no candidate matches the recorded original hash, preserve the journal and every backup.
    $unrecoverableSide = Join-Path $sharedHome 'auth.json.unrecoverable.bak'
    $unrecoverablePersistent = Join-Path (Join-Path $storeRoot 'auth-swap\backups') 'auth-unrecoverable.json'
    [IO.File]::WriteAllText($sharedAuth, '{"kind":"synthetic-uncommitted-new"}')
    [IO.File]::WriteAllText($unrecoverableSide, '{"kind":"synthetic-corrupt-side"}')
    [IO.File]::WriteAllText($unrecoverablePersistent, '{"kind":"synthetic-corrupt-persistent"}')
    $unrecoverableJournal = [pscustomobject]@{
        version=1; destinationPath=$sharedAuth; sideBackupPath=$unrecoverableSide;
        temporaryPath="$sharedAuth.unrecoverable.tmp"; persistentBackupPath=$unrecoverablePersistent;
        originalDestinationSha256=$expectedRollbackHash; hadDestination=$true; phase='replacing';
        previousState=(Get-CodexSwitcherState -StoreRoot $storeRoot)
    }
    [IO.File]::WriteAllText((Join-Path $journalDir 'transaction.json'), (ConvertTo-Json $unrecoverableJournal -Depth 8))
    $unrecoverableRejected = $false
    try { $null = Restore-CodexAuthenticationTransaction -StoreRoot $storeRoot } catch { $unrecoverableRejected = $true }
    Assert-True $unrecoverableRejected 'recovery refuses to install bytes that do not match the original authentication hash'
    Assert-True (Test-Path -LiteralPath (Join-Path $journalDir 'transaction.json')) 'failed recovery preserves the transaction journal'
    Assert-True (Test-Path -LiteralPath $unrecoverableSide) 'failed recovery preserves the side backup for manual diagnosis'
    Assert-True (Test-Path -LiteralPath $unrecoverablePersistent) 'failed recovery preserves the persistent backup for manual diagnosis'

    # A crash during a first-login switch must remove the uncommitted new file.
    Remove-Item -LiteralPath $sharedAuth -Force
    Remove-Item -LiteralPath $rollbackPath -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText($sharedAuth, '{"kind":"synthetic-uncommitted-first-login"}')
    $journal = [pscustomobject]@{
        version = 1
        destinationPath = $sharedAuth
        sideBackupPath = $rollbackPath
        temporaryPath = "$sharedAuth.synthetic.tmp"
        hadDestination = $false
        phase = 'replacing'
        previousState = [pscustomobject]@{ version=1; preparedProfile = $null; appLaunchedProfile = $null; confirmedProfile = $null; confirmedAt = $null }
    }
    [IO.File]::WriteAllText((Join-Path $journalDir 'transaction.json'), (ConvertTo-Json $journal -Depth 5))
    Restore-CodexAuthenticationTransaction -StoreRoot $storeRoot
    Assert-True (-not (Test-Path -LiteralPath $sharedAuth)) 'recovery removes an uncommitted first-login credential'

    # App launch and identity confirmation are separate, explicit states.
    $null = Set-CodexAuthentication -SourcePath $newAuth -DestinationPath $sharedAuth -StoreRoot $storeRoot -PreparedProfile 'work'
    Set-CodexAppLaunched -StoreRoot $storeRoot -ProfileKey 'work'
    $state = Get-CodexSwitcherState -StoreRoot $storeRoot
    Assert-Equal $state.appLaunchedProfile 'work' 'launch records which account was opened'
    Assert-True (-not $state.confirmedProfile) 'launch alone does not verify identity'
    Set-CodexIdentityConfirmed -StoreRoot $storeRoot -ProfileKey 'work' -Confirmed
    Assert-Equal (Get-CodexSwitcherState -StoreRoot $storeRoot).confirmedProfile 'work' 'explicit confirmation records the identity'
    Set-CodexManualIdentityConfirmed -StoreRoot $storeRoot -ProfileKey 'work' -Confirmed
    $manualState = Get-CodexAccountState -StoreRoot $storeRoot -ProfilesRoot $storeRoot -ProfileKey 'work'
    Assert-True $manualState.identityConfirmed 'explicitly saving and confirming a manually opened account records identity confirmation'
    Assert-True (-not $manualState.appLaunched) 'manual identity confirmation does not falsely claim the switcher launched the app'

    # First-run migration keeps the historical Trabalho 2 slot even before login,
    # while importing other legacy profile folders only when they contain auth.
    $migrationRoot = Join-Path $testRoot 'migration-fixture'
    New-Item -ItemType Directory -Path (Join-Path $migrationRoot 'trabalho2'),(Join-Path $migrationRoot 'consultoria') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path (Join-Path $migrationRoot 'consultoria') 'auth.json'), '{"kind":"synthetic-migration"}')
    $migratedAccounts = @(New-CodexAccountStore -Path (Join-Path $migrationRoot 'accounts.json'))
    Assert-True (@($migratedAccounts | Where-Object Key -EQ 'trabalho2' | Where-Object Name -EQ 'Trabalho 2').Count -eq 1) 'first-run migration preserves the legacy Trabalho 2 account even without saved auth'
    Assert-True (@($migratedAccounts | Where-Object Key -EQ 'consultoria').Count -eq 1) 'first-run migration imports an existing synthetic account folder with saved auth'
    Assert-True (@($migratedAccounts | Where-Object Key -EQ 'trabalho').Count -eq 1 -and @($migratedAccounts | Where-Object Key -EQ 'pessoal').Count -eq 1) 'first-run migration retains the two default account entries'

    # Store CRUD uses stable keys, validates names, and can remove test-only credentials.
    $accountsPath = Join-Path $storeRoot 'accounts.json'
    New-CodexAccountStore -Path $accountsPath
    $added = Add-CodexAccountRecord -Path $accountsPath -Name 'Trabalho 2'
    Assert-Equal $added.Key 'trabalho-2' 'new account key is stable and derived from its label'
    Rename-CodexAccountRecord -Path $accountsPath -Key $added.Key -Name 'Consultoria'
    Assert-Equal (@((Get-CodexAccounts -Path $accountsPath) | Where-Object Key -EQ 'trabalho-2')[0].Name) 'Consultoria' 'renaming preserves the account key'
    $accountAuthDir = Join-Path $storeRoot $added.Key
    New-Item -ItemType Directory -Path $accountAuthDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $accountAuthDir 'auth.json'), '{"kind":"synthetic-removal"}')
    Remove-CodexAccountRecord -Path $accountsPath -ProfilesRoot $storeRoot -Key $added.Key -Confirmed
    Assert-True (-not (@(Get-CodexAccounts -Path $accountsPath | Where-Object Key -EQ 'trabalho-2').Count)) 'removing an account removes its record after explicit confirmation'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $accountAuthDir 'auth.json'))) 'removing an account removes its synthetic saved auth'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $storeRoot 'auth-swap\quarantine') -Filter 'trabalho-2-auth-*.json' -File).Count -eq 1) 'removal preserves the synthetic credential in protected quarantine'

    # If the account-list commit fails after quarantine moves the auth file, removal must compensate it back.
    $rollbackAccount = Add-CodexAccountRecord -Path $accountsPath -Name 'Remoção segura'
    $rollbackAccountDir = Join-Path $storeRoot $rollbackAccount.Key
    New-Item -ItemType Directory -Path $rollbackAccountDir -Force | Out-Null
    $rollbackAccountAuth = Join-Path $rollbackAccountDir 'auth.json'
    [IO.File]::WriteAllText($rollbackAccountAuth, '{"kind":"synthetic-remove-rollback"}')
    $coreModule = Get-Module -Name CodexSwitcherCore
    & $coreModule {
        param($TargetPath)
        $script:TestRealAtomicJson = (Get-Command Write-CodexAtomicJson).ScriptBlock
        $script:TestAtomicJsonPath = [IO.Path]::GetFullPath($TargetPath)
        Set-Item Function:Write-CodexAtomicJson -Value {
            param($Value, [string]$Path)
            if ([IO.Path]::GetFullPath($Path) -eq $script:TestAtomicJsonPath) { throw 'synthetic account-list commit failure' }
            & $script:TestRealAtomicJson -Value $Value -Path $Path
        }
    } $accountsPath
    $removeFailureObserved = $false
    try { Remove-CodexAccountRecord -Path $accountsPath -ProfilesRoot $storeRoot -Key $rollbackAccount.Key -Confirmed } catch { $removeFailureObserved = $true }
    finally { & $coreModule { Set-Item Function:Write-CodexAtomicJson -Value $script:TestRealAtomicJson; Remove-Variable TestRealAtomicJson,TestAtomicJsonPath -Scope Script } }
    Assert-True $removeFailureObserved 'synthetic account-list write failure is surfaced'
    Assert-True (Test-Path -LiteralPath $rollbackAccountAuth -PathType Leaf) 'failed removal restores auth to the still-listed account directory'
    Assert-True (@(Get-CodexAccounts -Path $accountsPath | Where-Object Key -EQ $rollbackAccount.Key).Count -eq 1) 'failed removal leaves the account record intact'
    # Saving a newly configured login uses an atomic, ACL-protected snapshot.
    $snapshotPath = Join-Path $profileHome 'auth.json'
    Save-CodexAuthSnapshot -SourcePath $newAuth -DestinationPath $snapshotPath | Out-Null
    Assert-Equal ([IO.File]::ReadAllText($snapshotPath)) ([IO.File]::ReadAllText($newAuth)) 'saving the current login preserves the synthetic auth bytes'
    Assert-True (-not (Get-ChildItem -LiteralPath $profileHome -Filter '*.tmp' -File).Count) 'successful auth snapshot leaves no temporary files'

    # Portable export/import is exercised only with synthetic auth in isolated roots.
    $portableSource = Join-Path $testRoot 'portable-source'; $portableTarget = Join-Path $testRoot 'portable-target'; $portableSingleTarget = Join-Path $testRoot 'portable-single-target'
    New-Item -ItemType Directory -Path $portableSource,$portableTarget,$portableSingleTarget -Force | Out-Null
    $portableSourceAccounts = Join-Path $portableSource 'accounts.json'; $null = New-CodexAccountStore -Path $portableSourceAccounts
    $portableA = Add-CodexAccountRecord -Path $portableSourceAccounts -Name 'Synthetic Alpha'
    $portableB = Add-CodexAccountRecord -Path $portableSourceAccounts -Name 'Synthetic Beta'
    foreach ($record in @($portableA,$portableB)) {
        $accountDirectory = Join-Path $portableSource $record.Key; New-Item -ItemType Directory -Path $accountDirectory -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $accountDirectory 'auth.json'), ('{"fixture":"ONLY_SYNTHETIC_' + $record.Key + '"}'), (New-Object System.Text.UTF8Encoding($false)))
        Set-CodexSecretAcl -Path (Join-Path $accountDirectory 'auth.json')
    }
    $portablePassword = ConvertTo-SecureString 'synthetic-fixture-passphrase-2026' -AsPlainText -Force
    $portableBundle = Join-Path $testRoot 'synthetic-accounts.codexaccounts'
    Export-CodexPortableAccounts -ProfilesRoot $portableSource -Keys @($portableA.Key,$portableB.Key) -Password $portablePassword -Path $portableBundle | Out-Null
    Assert-True ((Get-CodexPortableBundleKind -Path $portableBundle).Encrypted) 'encrypted format is identified without attempting decryption'
    Assert-True (([IO.File]::ReadAllText($portableBundle)).Contains('ONLY_SYNTHETIC_') -eq $false) 'encrypted export does not expose synthetic auth text in plaintext'
    $invalidPortableKeyBundle = Join-Path $testRoot 'invalid-display-name-as-key.codexaccounts'
    $invalidPortableKeyMessage = ''
    try { Export-CodexPortableAccounts -ProfilesRoot $portableSource -Keys @($portableA.Name) -Password $portablePassword -Path $invalidPortableKeyBundle | Out-Null } catch { $invalidPortableKeyMessage = $_.Exception.Message }
    Assert-True ($invalidPortableKeyMessage -match 'conta selecionada não existe' -and -not (Test-Path -LiteralPath $invalidPortableKeyBundle)) 'core rejects a display name passed as an internal key with a clear error before creating an export'
    $vectorPassword = [Text.Encoding]::ASCII.GetBytes('password'); $vectorSalt = [Text.Encoding]::ASCII.GetBytes('salt')
    $vectorKey = [CodexProfiles.NativePbkdf2]::Derive($vectorPassword,$vectorSalt,1,32)
    Assert-Equal ([BitConverter]::ToString($vectorKey).Replace('-','').ToLowerInvariant()) '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b' 'Windows CNG PBKDF2-HMAC-SHA-256 matches the RFC test vector'
    [Array]::Clear($vectorPassword,0,$vectorPassword.Length);[Array]::Clear($vectorSalt,0,$vectorSalt.Length);[Array]::Clear($vectorKey,0,$vectorKey.Length)
    $preview = @(Get-CodexPortableAccountPreview -Path $portableBundle -Password $portablePassword)
    Assert-Equal $preview.Count 2 'portable preview lists all authenticated accounts without modifying a store'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $portableTarget 'accounts.json'))) 'preview leaves the isolated destination untouched'
    $wrongPasswordRejected = $false
    try { $null = Get-CodexPortableAccountPreview -Path $portableBundle -Password (ConvertTo-SecureString 'wrong-synthetic-passphrase' -AsPlainText -Force) } catch { $wrongPasswordRejected = $true }
    Assert-True $wrongPasswordRejected 'portable bundle rejects an incorrect password before destination writes'
    $tamperedBundle = Join-Path $testRoot 'tampered.codexaccounts'; $tampered = [IO.File]::ReadAllText($portableBundle) | ConvertFrom-Json; $cipherBytes = [Convert]::FromBase64String($tampered.Ciphertext); $cipherBytes[0] = $cipherBytes[0] -bxor 1; $tampered.Ciphertext = [Convert]::ToBase64String($cipherBytes); [IO.File]::WriteAllText($tamperedBundle,(ConvertTo-Json $tampered -Compress),(New-Object System.Text.UTF8Encoding($false)))
    $tamperRejected = $false; try { $null = Get-CodexPortableAccountPreview -Path $tamperedBundle -Password $portablePassword } catch { $tamperRejected = $true }
    Assert-True $tamperRejected 'portable bundle rejects ciphertext tampering before decryption or writes'
    $cryptoAsPlain = Join-Path $testRoot 'crypto-not-plain-fallback.codexaccounts'; $cryptoAsPlainEnvelope = [IO.File]::ReadAllText($portableBundle) | ConvertFrom-Json; $cryptoAsPlainEnvelope.Cipher = 'NONE'; [IO.File]::WriteAllText($cryptoAsPlain,(ConvertTo-Json $cryptoAsPlainEnvelope -Compress),(New-Object System.Text.UTF8Encoding($false)))
    $cryptoFallbackRejected = $false; try { $null = Get-CodexPortableAccountPreview -Path $cryptoAsPlain } catch { $cryptoFallbackRejected = $true }
    Assert-True $cryptoFallbackRejected 'encrypted envelope relabeled as unprotected is rejected rather than treated as a cryptographic fallback'
    $unsupportedBundle = Join-Path $testRoot 'unsupported.codexaccounts'; $tampered.Version = 99; [IO.File]::WriteAllText($unsupportedBundle,(ConvertTo-Json $tampered -Compress),(New-Object System.Text.UTF8Encoding($false)))
    $unsupportedRejected = $false; try { $null = Get-CodexPortableAccountPreview -Path $unsupportedBundle -Password $portablePassword } catch { $unsupportedRejected = $true }
    Assert-True $unsupportedRejected 'portable bundle rejects unsupported versions before key derivation'
    $oversizedBundle = Join-Path $testRoot 'oversized.codexaccounts'; $oversizedStream = [IO.File]::Open($oversizedBundle,[IO.FileMode]::CreateNew); try { $oversizedStream.SetLength(16MB + 1) } finally { $oversizedStream.Dispose() }
    $oversizedRejected = $false; try { $null = Get-CodexPortableAccountPreview -Path $oversizedBundle -Password $portablePassword } catch { $oversizedRejected = $true }
    Assert-True $oversizedRejected 'portable reader rejects oversized inputs before parsing or deriving keys'
    $targetAccountsPath = Join-Path $portableTarget 'accounts.json'; $null = New-CodexAccountStore -Path $targetAccountsPath
    $targetExisting = Add-CodexAccountRecord -Path $targetAccountsPath -Name 'Existing Synthetic'
    $targetExistingDir = Join-Path $portableTarget $targetExisting.Key; New-Item -ItemType Directory -Path $targetExistingDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $targetExistingDir 'auth.json'),'{"fixture":"KEEP_EXISTING_AUTH"}')
    $null = Set-CodexAuthentication -SourcePath (Join-Path $targetExistingDir 'auth.json') -DestinationPath (Join-Path $portableTarget '.codex\auth.json') -StoreRoot $portableTarget -PreparedProfile $targetExisting.Key
    $stateBeforePortableImport = (Get-CodexSwitcherState -StoreRoot $portableTarget | ConvertTo-Json -Compress)
    Import-CodexPortableAccounts -ProfilesRoot $portableTarget -Path $portableBundle -Password $portablePassword -Names @('Synthetic Alpha','Synthetic Beta') | Out-Null
    $importedRecords = @(Get-CodexAccounts -Path $targetAccountsPath)
    Assert-Equal $importedRecords.Count 5 'multi-account import adds selected accounts alongside the two default fixture accounts'
    Assert-Equal ([IO.File]::ReadAllText((Join-Path $targetExistingDir 'auth.json'))) '{"fixture":"KEEP_EXISTING_AUTH"}' 'portable import preserves existing authentication bytes'
    foreach($importedRecord in @($importedRecords | Where-Object { $_.Name -like 'Synthetic *' })) { $aclText = (& (Join-Path $env:SystemRoot 'System32\icacls.exe') (Join-Path (Join-Path $portableTarget $importedRecord.Key) 'auth.json') | Out-String); Assert-True ($LASTEXITCODE -eq 0 -and $aclText -notmatch 'S-1-1-0|Everyone') 'imported synthetic credential receives a restrictive local ACL' }
    Assert-Equal ((Get-CodexSwitcherState -StoreRoot $portableTarget | ConvertTo-Json -Compress)) $stateBeforePortableImport 'portable import does not change the active/prepared identity state'
    $singleTargetAccounts = Join-Path $portableSingleTarget 'accounts.json'; $null = New-CodexAccountStore -Path $singleTargetAccounts
    Import-CodexPortableAccounts -ProfilesRoot $portableSingleTarget -Path $portableBundle -Password $portablePassword -Names @('Synthetic Beta') | Out-Null
    Assert-Equal @(Get-CodexAccounts -Path $singleTargetAccounts).Count 3 'single-account selection imports only the selected fixture alongside the two defaults'
    $conflictRejected = $false; try { Import-CodexPortableAccounts -ProfilesRoot $portableTarget -Path $portableBundle -Password $portablePassword -Names @('Synthetic Alpha') | Out-Null } catch { $conflictRejected = $_.Exception.Message -match 'Conflito de nome' }
    Assert-True $conflictRejected 'name conflict is explicit and does not overwrite the saved credential'

    # Explicit import decisions cover filling an empty record, replacing only after
    # an explicit choice, importing under another name, ignoring, and rollback.
    $choiceTarget = Join-Path $testRoot 'portable-choice-target'; New-Item -ItemType Directory -Path $choiceTarget -Force | Out-Null
    $choiceAccountsPath = Join-Path $choiceTarget 'accounts.json'; $null = New-CodexAccountStore -Path $choiceAccountsPath
    $fillRecord = Add-CodexAccountRecord -Path $choiceAccountsPath -Name 'Synthetic Alpha'
    $replaceRecord = Add-CodexAccountRecord -Path $choiceAccountsPath -Name 'Synthetic Beta'
    $replaceAuthPath = Join-Path (Join-Path $choiceTarget $replaceRecord.Key) 'auth.json'; New-Item -ItemType Directory -Path (Split-Path -Parent $replaceAuthPath) -Force | Out-Null
    [IO.File]::WriteAllText($replaceAuthPath,'{"fixture":"OLD_REPLACE_AUTH"}')
    $filled = @(Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @(
        [pscustomobject]@{Name='Synthetic Alpha';Action='Fill';TargetKey=$fillRecord.Key}
    ))
    Assert-Equal $filled.Count 1 'explicit Fill reports the imported synthetic account'
    Assert-True (Test-Path -LiteralPath (Join-Path (Join-Path $choiceTarget $fillRecord.Key) 'auth.json')) 'Fill populates an existing account record without creating a duplicate'
    $beforeReplaceHash = (Get-FileHash -LiteralPath $replaceAuthPath -Algorithm SHA256).Hash
    $replaced = @(Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @(
        [pscustomobject]@{Name='Synthetic Beta';Action='Replace';TargetKey=$replaceRecord.Key}
    ))
    Assert-Equal $replaced.Count 1 'explicit Replace reports the imported synthetic account'
    Assert-True ((Get-FileHash -LiteralPath $replaceAuthPath -Algorithm SHA256).Hash -ne $beforeReplaceHash) 'Replace changes the existing auth only after explicit action selection'
    $renamed = @(Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @(
        [pscustomobject]@{Name='Synthetic Alpha';Action='Rename';NewName='Conta portátil separada'}
    ))
    Assert-Equal $renamed.Count 1 'explicit Rename imports the selected fixture under another display name'
    Assert-Equal @((Get-CodexAccounts -Path $choiceAccountsPath | Where-Object Name -EQ 'Conta portátil separada').Count) 1 'renamed import preserves spaces and display-name/key separation'
    $ignoredBefore = (Get-FileHash -LiteralPath $choiceAccountsPath -Algorithm SHA256).Hash
    $ignored = @(Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @(
        [pscustomobject]@{Name='Synthetic Beta';Action='Ignore';TargetKey=$replaceRecord.Key}
    ))
    Assert-Equal $ignored.Count 0 'Ignore performs no writes'
    Assert-Equal (Get-FileHash -LiteralPath $choiceAccountsPath -Algorithm SHA256).Hash $ignoredBefore 'Ignore leaves the account registry unchanged'
    $emptyTargetRecord = Add-CodexAccountRecord -Path $choiceAccountsPath -Name 'Empty Synthetic Destination'
    $replaceRejected = $false; try { Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @([pscustomobject]@{Name='Synthetic Alpha';Action='Replace';TargetKey=$emptyTargetRecord.Key}) | Out-Null } catch { $replaceRejected = $_.Exception.Message -match 'não possui login salvo' }
    Assert-True $replaceRejected 'Replace is rejected for an account without saved auth'
    $fillRejected = $false; try { Import-CodexPortableAccounts -ProfilesRoot $choiceTarget -Path $portableBundle -Password $portablePassword -Choices @([pscustomobject]@{Name='Synthetic Beta';Action='Fill';TargetKey=$replaceRecord.Key}) | Out-Null } catch { $fillRejected = $_.Exception.Message -match 'já possui login salvo' }
    Assert-True $fillRejected 'Fill is rejected for an account that already has saved auth'

    $choiceRecoveryRoot = Join-Path $testRoot 'portable-choice-recovery'; New-Item -ItemType Directory -Path $choiceRecoveryRoot -Force | Out-Null
    $choiceRecoveryAccounts = Join-Path $choiceRecoveryRoot 'accounts.json'; $null = New-CodexAccountStore -Path $choiceRecoveryAccounts
    $recoveryTarget = Add-CodexAccountRecord -Path $choiceRecoveryAccounts -Name 'Synthetic Replace Recovery'
    $recoveryTargetDir = Join-Path $choiceRecoveryRoot $recoveryTarget.Key; New-Item -ItemType Directory -Path $recoveryTargetDir -Force | Out-Null
    $recoveryTargetAuth = Join-Path $recoveryTargetDir 'auth.json'; [IO.File]::WriteAllText($recoveryTargetAuth,'{"fixture":"AUTH_BEFORE_INTERRUPTION"}')
    $recoveryAuthBackupRoot = Join-Path $choiceRecoveryRoot '.portable-import'; New-Item -ItemType Directory -Path $recoveryAuthBackupRoot -Force | Out-Null; Set-CodexSecretAcl -Path $recoveryAuthBackupRoot
    $recoveryChoiceStage = Join-Path $recoveryAuthBackupRoot ('stage-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $recoveryChoiceStage -Force | Out-Null
    $recoveryNewAuth = '{"fixture":"AUTH_DURING_INTERRUPTION"}'; [IO.File]::WriteAllText($recoveryTargetAuth,$recoveryNewAuth)
    $recoveryAuthBackup = Join-Path $recoveryAuthBackupRoot ('auth-before-' + $recoveryTarget.Key + '.bin'); [IO.File]::WriteAllText($recoveryAuthBackup,'{"fixture":"AUTH_BEFORE_INTERRUPTION"}')
    $recoveryAccountsBackup = Join-Path $recoveryAuthBackupRoot 'accounts-before.json'; [IO.File]::Copy($choiceRecoveryAccounts,$recoveryAccountsBackup)
    $recoveryAccountsHash = (Get-FileHash $recoveryAccountsBackup -Algorithm SHA256).Hash
    $recoveryNewHash = (Get-FileHash $recoveryTargetAuth -Algorithm SHA256).Hash
    $recoveryOldHash = (Get-FileHash $recoveryAuthBackup -Algorithm SHA256).Hash
    $recoveryJournalV2 = [pscustomobject]@{version=2;phase='prepared';accountsPath=$choiceRecoveryAccounts;originalPath=$recoveryAccountsBackup;originalHash=$recoveryAccountsHash;stage=$recoveryChoiceStage;keys=@();writeKeys=@($recoveryTarget.Key);authHashes=[pscustomobject]@{$recoveryTarget.Key=$recoveryNewHash};originalAuth=[pscustomobject]@{$recoveryTarget.Key=[pscustomobject]@{existed=$true;hash=$recoveryOldHash;backup=$recoveryAuthBackup}}}
    [IO.File]::WriteAllText((Join-Path $recoveryAuthBackupRoot 'transaction.json'),(ConvertTo-Json $recoveryJournalV2 -Depth 8),(New-Object System.Text.UTF8Encoding($false)))
    $null = Restore-CodexPortableImportTransaction -ProfilesRoot $choiceRecoveryRoot
    Assert-Equal ([IO.File]::ReadAllText($recoveryTargetAuth)) '{"fixture":"AUTH_BEFORE_INTERRUPTION"}' 'v2 rollback restores the prior auth bytes for an interrupted replacement'
    Assert-True (-not (Test-Path -LiteralPath $recoveryAuthBackupRoot)) 'v2 rollback removes only the completed synthetic transaction directory'

    $externalChangeRoot=Join-Path $testRoot 'portable-recovery-external-change';New-Item -ItemType Directory -Path $externalChangeRoot -Force|Out-Null
    $externalAccounts=Join-Path $externalChangeRoot 'accounts.json';$null=New-CodexAccountStore -Path $externalAccounts;$externalRecord=Add-CodexAccountRecord -Path $externalAccounts -Name 'External Change Fixture'
    $externalDir=Join-Path $externalChangeRoot $externalRecord.Key;New-Item -ItemType Directory -Path $externalDir -Force|Out-Null;$externalAuth=Join-Path $externalDir 'auth.json';$priorExternalAuth='{"fixture":"ORIGINAL_AUTH"}';$changedExternalAuth='{"fixture":"CHANGED_OUTSIDE_TRANSACTION"}';[IO.File]::WriteAllText($externalAuth,$changedExternalAuth)
    $externalTx=Join-Path $externalChangeRoot '.portable-import';New-Item -ItemType Directory -Path $externalTx -Force|Out-Null;Set-CodexSecretAcl -Path $externalTx;$externalStage=Join-Path $externalTx ('stage-'+[guid]::NewGuid().ToString('N'));New-Item -ItemType Directory -Path $externalStage -Force|Out-Null
    $externalAccountsBackup=Join-Path $externalTx 'accounts-before.json';[IO.File]::Copy($externalAccounts,$externalAccountsBackup);$externalAuthBackup=Join-Path $externalTx ('auth-before-'+$externalRecord.Key+'.bin');[IO.File]::WriteAllText($externalAuthBackup,$priorExternalAuth)
    $externalExpectedNew='{"fixture":"EXPECTED_TRANSACTION_AUTH"}';$externalJournal=[pscustomobject]@{version=2;phase='prepared';accountsPath=$externalAccounts;originalPath=$externalAccountsBackup;originalHash=(Get-FileHash $externalAccountsBackup -Algorithm SHA256).Hash;stage=$externalStage;keys=@();writeKeys=@($externalRecord.Key);authHashes=[pscustomobject]@{$externalRecord.Key=(Get-FileHash (Join-Path $testRoot 'new-auth.fixture') -Algorithm SHA256).Hash};originalAuth=[pscustomobject]@{$externalRecord.Key=[pscustomobject]@{existed=$true;hash=(Get-FileHash $externalAuthBackup -Algorithm SHA256).Hash;backup=$externalAuthBackup}}}
    [IO.File]::WriteAllText((Join-Path $externalTx 'transaction.json'),(ConvertTo-Json $externalJournal -Depth 8),(New-Object System.Text.UTF8Encoding($false)))
    $externalRecoveryRejected=$false;try{$null=Restore-CodexPortableImportTransaction -ProfilesRoot $externalChangeRoot}catch{$externalRecoveryRejected=$_.Exception.Message -match 'mudou após a interrupção'}
    Assert-True $externalRecoveryRejected 'v2 recovery refuses to overwrite auth changed outside the interrupted transaction'
    Assert-Equal ([IO.File]::ReadAllText($externalAuth)) $changedExternalAuth 'external auth bytes remain untouched when rollback detects an unexpected change'
    Assert-True (Test-Path -LiteralPath (Join-Path $externalTx 'transaction.json')) 'recovery journal and backups remain available after a conflict'
    $emptySelectionRejected = $false; try { Import-CodexPortableAccounts -ProfilesRoot $portableSingleTarget -Path $portableBundle -Password $portablePassword -Names @() | Out-Null } catch { $emptySelectionRejected = $true }
    Assert-True $emptySelectionRejected 'empty import selection is rejected without changing the target'

    $unprotectedBundle = Join-Path $testRoot 'synthetic-accounts-unprotected.codexaccounts'
    $implicitUnprotectedRejected = $false; try { Export-CodexPortableAccounts -ProfilesRoot $portableSource -Keys @($portableA.Key) -Path $unprotectedBundle | Out-Null } catch { $implicitUnprotectedRejected = $true }
    Assert-True $implicitUnprotectedRejected 'export without password is never selected implicitly'
    Export-CodexPortableAccounts -ProfilesRoot $portableSource -Keys @($portableA.Key) -Unprotected -Path $unprotectedBundle | Out-Null
    Assert-True (-not (Get-CodexPortableBundleKind -Path $unprotectedBundle).Encrypted) 'unprotected format is identified without requesting a password'
    $unprotectedEnvelope = [IO.File]::ReadAllText($unprotectedBundle) | ConvertFrom-Json
    Assert-Equal $unprotectedEnvelope.Payload.Count 1 'unprotected export includes only the selected account'
    Assert-True ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($unprotectedEnvelope.Payload[0].auth)).Contains('ONLY_SYNTHETIC_')) 'explicit unprotected export contains the selected synthetic auth payload'
    $unprotectedPreview = @(Get-CodexPortableAccountPreview -Path $unprotectedBundle)
    Assert-Equal $unprotectedPreview.Count 1 'unprotected preview works without a password'
    $unprotectedTarget = Join-Path $testRoot 'portable-unprotected-target'; New-Item -ItemType Directory -Path $unprotectedTarget -Force | Out-Null
    $unprotectedTargetAccounts = Join-Path $unprotectedTarget 'accounts.json'; $null = New-CodexAccountStore -Path $unprotectedTargetAccounts
    Import-CodexPortableAccounts -ProfilesRoot $unprotectedTarget -Path $unprotectedBundle -Names @('Synthetic Alpha') | Out-Null
    Assert-Equal @(Get-CodexAccounts -Path $unprotectedTargetAccounts).Count 3 'unprotected import is detected and installed without a password'

    # Recovery fixture models interruption after an imported account directory was promoted.
    $recoveryPortableRoot = Join-Path $testRoot 'portable-recovery'; New-Item -ItemType Directory -Path $recoveryPortableRoot -Force | Out-Null
    $recoveryAccounts = Join-Path $recoveryPortableRoot 'accounts.json'; $null = New-CodexAccountStore -Path $recoveryAccounts
    $recoveryBefore = [IO.File]::ReadAllBytes($recoveryAccounts); $recoveryBackupRoot = Join-Path $recoveryPortableRoot '.portable-import'; $recoveryStage = Join-Path $recoveryBackupRoot ('stage-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $recoveryStage -Force | Out-Null; Set-CodexSecretAcl -Path $recoveryBackupRoot
    $recoveryRecord = Add-CodexAccountRecord -Path $recoveryAccounts -Name 'Recovered Fixture'; $recoveryDir = Join-Path $recoveryPortableRoot $recoveryRecord.Key; New-Item -ItemType Directory -Path $recoveryDir -Force | Out-Null; $recoveryAuth = Join-Path $recoveryDir 'auth.json'; [IO.File]::WriteAllText($recoveryAuth,'{"fixture":"RECOVERY_ONLY"}'); $recoveryAuthHash=(Get-FileHash $recoveryAuth -Algorithm SHA256).Hash
    $recoveryBackup = Join-Path $recoveryBackupRoot 'accounts-before.json'; [IO.File]::WriteAllBytes($recoveryBackup,$recoveryBefore); Set-CodexSecretAcl -Path $recoveryBackup
    $recoveryJournal = [pscustomobject]@{version=1;phase='prepared';accountsPath=$recoveryAccounts;originalPath=$recoveryBackup;originalHash=(Get-FileHash $recoveryBackup -Algorithm SHA256).Hash;stage=$recoveryStage;keys=@($recoveryRecord.Key);authHashes=[pscustomobject]@{'recovered-fixture'=$recoveryAuthHash}}
    [IO.File]::WriteAllText((Join-Path $recoveryBackupRoot 'transaction.json'),(ConvertTo-Json $recoveryJournal -Depth 8),(New-Object System.Text.UTF8Encoding($false))); Set-CodexSecretAcl -Path (Join-Path $recoveryBackupRoot 'transaction.json')
    $null = Restore-CodexPortableImportTransaction -ProfilesRoot $recoveryPortableRoot
    Assert-Equal @(Get-CodexAccounts -Path $recoveryAccounts).Count 2 'interrupted import restores the original two-account list'
    Assert-True (-not (Test-Path -LiteralPath $recoveryDir)) 'interrupted import removes only the verified synthetic staged account'
    Assert-True (-not (Test-Path -LiteralPath $recoveryBackupRoot)) 'successful import recovery removes its completed private journal and staging area'

    $prePromotionRoot = Join-Path $testRoot 'portable-prepromotion-recovery'; New-Item -ItemType Directory -Path $prePromotionRoot -Force | Out-Null
    $prePromotionAccounts = Join-Path $prePromotionRoot 'accounts.json'; $null = New-CodexAccountStore -Path $prePromotionAccounts; $prePromotionBefore = [IO.File]::ReadAllBytes($prePromotionAccounts)
    $prePromotionTx = Join-Path $prePromotionRoot '.portable-import'; $prePromotionStage = Join-Path $prePromotionTx ('stage-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $prePromotionStage -Force | Out-Null; Set-CodexSecretAcl -Path $prePromotionTx
    $prePromotionBackup = Join-Path $prePromotionTx 'accounts-before.json'; [IO.File]::WriteAllBytes($prePromotionBackup,$prePromotionBefore); Set-CodexSecretAcl -Path $prePromotionBackup
    $prePromotionStageKey = Join-Path $prePromotionStage 'partial-fixture'; New-Item -ItemType Directory -Path $prePromotionStageKey -Force | Out-Null; [IO.File]::WriteAllText((Join-Path $prePromotionStageKey 'auth.json'),'{"fixture":"PARTIAL_STAGE_ONLY"}')
    $prePromotionJournal = [pscustomobject]@{version=1;phase='prepared';accountsPath=$prePromotionAccounts;originalPath=$prePromotionBackup;originalHash=(Get-FileHash $prePromotionBackup -Algorithm SHA256).Hash;stage=$prePromotionStage;keys=@();authHashes=[pscustomobject]@{}}
    [IO.File]::WriteAllText((Join-Path $prePromotionTx 'transaction.json'),(ConvertTo-Json $prePromotionJournal -Depth 8),(New-Object System.Text.UTF8Encoding($false))); Set-CodexSecretAcl -Path (Join-Path $prePromotionTx 'transaction.json')
    $null = Restore-CodexPortableImportTransaction -ProfilesRoot $prePromotionRoot
    Assert-True (-not (Test-Path -LiteralPath $prePromotionTx)) 'interrupted pre-promotion import clears its protected staging files without touching account directories'
    Assert-Equal ([IO.File]::ReadAllText($prePromotionAccounts)) ([Text.Encoding]::UTF8.GetString($prePromotionBefore)) 'pre-promotion recovery preserves the original account store'

    $badJournalRoot = Join-Path $testRoot 'portable-bad-journal'; New-Item -ItemType Directory -Path $badJournalRoot -Force | Out-Null
    $badJournalAccounts = Join-Path $badJournalRoot 'accounts.json'; $null = New-CodexAccountStore -Path $badJournalAccounts; $badJournalTx = Join-Path $badJournalRoot '.portable-import'; New-Item -ItemType Directory -Path $badJournalTx -Force | Out-Null
    $outsidePath = Join-Path $testRoot 'must-preserve-outside'; New-Item -ItemType Directory -Path $outsidePath -Force | Out-Null
    $badJournal = [pscustomobject]@{version=1;phase='prepared';accountsPath=$badJournalAccounts;originalPath=(Join-Path $badJournalTx 'accounts-before.json');originalHash=('0'*64);stage=$outsidePath;keys=@();authHashes=[pscustomobject]@{}}
    [IO.File]::WriteAllText((Join-Path $badJournalTx 'transaction.json'),(ConvertTo-Json $badJournal -Depth 8),(New-Object System.Text.UTF8Encoding($false)))
    $badJournalRejected=$false;try{$null=Restore-CodexPortableImportTransaction -ProfilesRoot $badJournalRoot}catch{$badJournalRejected=$true}
    Assert-True ($badJournalRejected -and (Test-Path -LiteralPath $outsidePath)) 'malformed recovery journal paths are rejected without touching out-of-root data'

    # The integrated WPF window exercises the real click handlers against an isolated synthetic store.
    $uiRoot = Join-Path $testRoot 'ui-only-store'
    $uiExportPath = Join-Path $uiRoot 'ui-export.codexaccounts'
    $uiImportSource = Join-Path $testRoot 'ui-import-source'
    New-Item -ItemType Directory -Path $uiImportSource -Force | Out-Null
    $uiImportAccountsPath = Join-Path $uiImportSource 'accounts.json'; $null = New-CodexAccountStore -Path $uiImportAccountsPath
    $uiImportRecord = Add-CodexAccountRecord -Path $uiImportAccountsPath -Name 'Restored Fixture'
    $uiImportAccountDir = Join-Path $uiImportSource $uiImportRecord.Key; New-Item -ItemType Directory -Path $uiImportAccountDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $uiImportAccountDir 'auth.json'),'{"fixture":"UI_IMPORT_ONLY"}')
    $uiPortablePassword = ConvertTo-SecureString 'synthetic-ui-passphrase-2026' -AsPlainText -Force
    $uiImportBundle = Join-Path $testRoot 'ui-import.codexaccounts'
    Export-CodexPortableAccounts -ProfilesRoot $uiImportSource -Keys @($uiImportRecord.Key) -Password $uiPortablePassword -Path $uiImportBundle | Out-Null
    $uiLauncher = Join-Path (Join-Path $PSScriptRoot '..') 'scripts\windows\Start-CodexAccountSwitcher.ps1'
    $uiUnprotectedExportPath = Join-Path $uiRoot 'ui-export-unprotected.codexaccounts'
    $uiImportUnprotectedBundle = Join-Path $testRoot 'ui-import-unprotected.codexaccounts'
    $uiClearRecord = Add-CodexAccountRecord -Path $uiImportAccountsPath -Name 'Restored Clear Fixture'
    $uiClearDir = Join-Path $uiImportSource $uiClearRecord.Key; New-Item -ItemType Directory -Path $uiClearDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $uiClearDir 'auth.json'),'{"fixture":"UI_CLEAR_IMPORT_ONLY"}')
    Export-CodexPortableAccounts -ProfilesRoot $uiImportSource -Keys @($uiClearRecord.Key) -Unprotected -Path $uiImportUnprotectedBundle | Out-Null
    & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $uiLauncher -TestDataRoot $uiRoot -TestPortableExportPath $uiExportPath -TestPortableUnprotectedExportPath $uiUnprotectedExportPath -TestPortableImportPath $uiImportBundle -TestPortableUnprotectedImportPath $uiImportUnprotectedBundle -ProfileKey pessoal -UiSelfTest
    Assert-Equal $LASTEXITCODE 0 'integrated WPF controls complete account management and portable export/import with synthetic data'

    # A legacy destination may carry a broad ACL. Restrict it before File.Replace
    # so an interruption cannot leave the old credential exposed in the .bak.
    $snapshotRollbackPath = Join-Path $profileHome 'auth-rollback-fixture.json'
    [IO.File]::WriteAllText($snapshotRollbackPath, '{"kind":"synthetic-snapshot-before"}')
    & (Join-Path $env:SystemRoot 'System32\icacls.exe') $snapshotRollbackPath '/grant' '*S-1-1-0:F' | Out-Null
    Assert-Equal $LASTEXITCODE 0 'synthetic legacy auth fixture can be given a broad ACL for the regression test'
    $snapshotBeforeHash = (Get-FileHash -LiteralPath $snapshotRollbackPath -Algorithm SHA256).Hash
    $coreModule = Get-Module -Name CodexSwitcherCore
    & $coreModule {
        param($destinationPath)
        $script:TestRealSecretAcl = (Get-Command Set-CodexSecretAcl).ScriptBlock
        $script:TestSnapshotDestinationPath = [IO.Path]::GetFullPath($destinationPath)
        $script:TestSnapshotBackupAclRestricted = $false
        $script:TestSnapshotFaultInjected = $false
        Set-Item Function:Set-CodexSecretAcl -Value {
            param([string]$Path)
            $snapshotBackups = @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:TestSnapshotDestinationPath) -Filter 'auth-rollback-fixture.json.*.bak' -File -ErrorAction SilentlyContinue)
            if (-not $script:TestSnapshotFaultInjected -and [IO.Path]::GetFullPath($Path) -eq $script:TestSnapshotDestinationPath -and $snapshotBackups.Count) {
                $script:TestSnapshotFaultInjected = $true
                $backupAclText = (& (Join-Path $env:SystemRoot 'System32\icacls.exe') $snapshotBackups[0].FullName | Out-String)
                $script:TestSnapshotBackupAclRestricted = ($LASTEXITCODE -eq 0 -and $backupAclText -notmatch 'S-1-1-0|Everyone')
                throw 'synthetic post-replace interruption'
            }
            & $script:TestRealSecretAcl -Path $Path
        }
    } $snapshotRollbackPath
    $snapshotFaultObserved = $false
    $snapshotBackupAclRestricted = $false
    try { Save-CodexAuthSnapshot -SourcePath $newAuth -DestinationPath $snapshotRollbackPath | Out-Null } catch { $snapshotFaultObserved = $true }
    finally {
        $snapshotBackupAclRestricted = & $coreModule { $script:TestSnapshotBackupAclRestricted }
        & $coreModule { Set-Item Function:Set-CodexSecretAcl -Value $script:TestRealSecretAcl; Remove-Variable TestRealSecretAcl,TestSnapshotDestinationPath,TestSnapshotBackupAclRestricted,TestSnapshotFaultInjected -Scope Script }
    }
    Assert-True $snapshotFaultObserved 'snapshot fault injection interrupts immediately after atomic replacement'
    Assert-True $snapshotBackupAclRestricted 'the old synthetic auth backup has a restricted ACL before post-replace recovery runs'
    Assert-Equal ((Get-FileHash -LiteralPath $snapshotRollbackPath -Algorithm SHA256).Hash) $snapshotBeforeHash 'snapshot rollback restores the previous auth bytes after a post-replace failure'
    Assert-True (-not (Get-ChildItem -LiteralPath $profileHome -Filter 'auth-rollback-fixture.json.*.bak' -File).Count) 'snapshot rollback cleans the side backup after verifying restoration'
    Assert-True (-not (Get-ChildItem -LiteralPath $profileHome -Filter 'auth-rollback-fixture.json.*.tmp' -File).Count) 'snapshot rollback cleans temporary files after recovery'
    # A second PowerShell process cannot enter the account-switch mutex.
    $readyPath = Join-Path $testRoot 'mutex-ready.txt'
    $childPath = Join-Path $testRoot 'mutex-holder.ps1'
    $childSource = @'
param($ModulePath, $ReadyPath)
Import-Module $ModulePath -Force -DisableNameChecking
$held = New-CodexSwitcherMutex
[IO.File]::WriteAllText($ReadyPath, 'ready')
Start-Sleep -Seconds 8
$held.ReleaseMutex()
$held.Dispose()
'@
    [IO.File]::WriteAllText($childPath, $childSource, (New-Object System.Text.UTF8Encoding($true)))
    $childArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',("`"{0}`"" -f $childPath),("`"{0}`"" -f $modulePath),("`"{0}`"" -f $readyPath))
    $child = Start-Process -FilePath 'powershell.exe' -ArgumentList $childArgs -PassThru -WindowStyle Hidden
    try {
        $waitUntil = (Get-Date).AddSeconds(5)
        while (-not (Test-Path -LiteralPath $readyPath) -and (Get-Date) -lt $waitUntil) { Start-Sleep -Milliseconds 100 }
        Assert-True (Test-Path -LiteralPath $readyPath) 'mutex holder process acquired the shared lock'
        $secondRejected = $false
        try { $unusedLock = New-CodexSwitcherMutex } catch { $secondRejected = $true }
        Assert-True $secondRejected 'a concurrent process is rejected while the first owns the mutex'
    }
    finally {
        if ($child -and -not $child.HasExited) { $child.WaitForExit(10000) | Out-Null }
    }

    # Installation copies the runnable bundle into a stable location, not a checkout path.
    $sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $installRoot = Join-Path $testRoot 'installed-app'
    Install-CodexSwitcherFiles -SourceRoot $sourceRoot -InstallRoot $installRoot
    $installedLauncher = Join-Path $installRoot 'scripts\windows\Start-CodexAccountSwitcher.ps1'
    Assert-True (Test-Path -LiteralPath $installedLauncher -PathType Leaf) 'installation places launcher in stable local app directory'
    Assert-True (Test-Path -LiteralPath (Join-Path $installRoot 'src\CodexProfiles\CodexSwitcherCore.psm1') -PathType Leaf) 'installation carries its required modules'
    Assert-True (Test-Path -LiteralPath (Join-Path $installRoot 'scripts\windows\Start-CodexAccountSwitcher.vbs') -PathType Leaf) 'installation includes the no-console shortcut wrapper'
    $installedCoreText = [IO.File]::ReadAllText((Join-Path $installRoot 'src\CodexProfiles\CodexSwitcherCore.psm1'))
    $installedUiText = [IO.File]::ReadAllText($installedLauncher)
    Assert-True ($installedCoreText.Contains('Export-CodexPortableAccounts') -and $installedCoreText.Contains('Import-CodexPortableAccounts')) 'stable installation includes portable account operations'
    Assert-True ($installedUiText.Contains('ExportAccountsButton') -and $installedUiText.Contains('ImportAccountsButton')) 'stable installation includes the WPF portable account controls'

    # An interrupted directory promotion restores the previous bundle before applying the next update.
    $recoveryRoot = Join-Path $testRoot 'recovery-install'
    $recoveryParent = Split-Path -Parent $recoveryRoot
    $recoveryLeaf = Split-Path -Leaf $recoveryRoot
    $interruptedBackup = Join-Path $recoveryParent (".$recoveryLeaf.backup-$([guid]::NewGuid().ToString('N'))")
    $interruptedStage = Join-Path $recoveryParent (".$recoveryLeaf.stage-$([guid]::NewGuid().ToString('N'))")
    New-Item -ItemType Directory -Path $interruptedBackup,$interruptedStage -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $interruptedBackup 'old-version.txt'), 'previous install')
    $journal = [pscustomobject]@{ version=1; installRoot=$recoveryRoot; backup=$interruptedBackup; stage=$interruptedStage; hadInstall=$true; files=@() }
    [IO.File]::WriteAllText((Join-Path $recoveryParent ".$recoveryLeaf.update.json"), (ConvertTo-Json $journal), (New-Object System.Text.UTF8Encoding($false)))
    Install-CodexSwitcherFiles -SourceRoot $sourceRoot -InstallRoot $recoveryRoot | Out-Null
    Assert-True (Test-Path -LiteralPath (Join-Path $recoveryRoot 'scripts\windows\Start-CodexAccountSwitcher.ps1')) 'interrupted package promotion recovers and completes a verified update'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $recoveryRoot 'old-version.txt'))) 'the recovered old bundle is replaced only after staging the complete new bundle'

    # The public installer entry point can update a disposable install without writing shortcuts.
    $installerRoot = Join-Path $testRoot 'installer-entrypoint'
    $installerPath = Join-Path $sourceRoot 'scripts\windows\Install-CodexDesktopProfiles.ps1'
    $shortcutRoot = Join-Path $testRoot 'shortcut-targets'
    & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $installerPath -InstallRoot $installerRoot -ShortcutRoot $shortcutRoot -CreateDesktopShortcuts -CreateStartMenuShortcuts
    Assert-Equal $LASTEXITCODE 0 'installer entry point succeeds with temporary install and shortcut roots'
    Assert-True (Test-Path -LiteralPath (Join-Path $installerRoot 'scripts\windows\Start-CodexAccountSwitcher.ps1') -PathType Leaf) 'installer entry point copies the runnable switcher'
    $shortcutShell = New-Object -ComObject WScript.Shell
    foreach ($shortcutPath in @((Join-Path $shortcutRoot 'Desktop\Codex Alternar Conta.lnk'),(Join-Path $shortcutRoot 'Programs\Codex Profiles\Codex Alternar Conta.lnk'))) {
        Assert-True (Test-Path -LiteralPath $shortcutPath -PathType Leaf) 'installer creates a shortcut in the requested target directory'
        $shortcut = $shortcutShell.CreateShortcut($shortcutPath)
        Assert-True ($shortcut.Arguments.Contains($installerRoot)) 'shortcut points to the stable install path'
        Assert-True ($shortcut.TargetPath.EndsWith('wscript.exe',[StringComparison]::OrdinalIgnoreCase)) 'shortcut uses the Windows Script Host wrapper instead of leaving a PowerShell console open'
    }

    # The installed Store app identifier must be a single official ChatGPT entry.
    $resolvedAppId = Resolve-CodexStoreAppId -Applications @(
        [pscustomobject]@{ Name = 'ChatGPT'; AppID = 'OpenAI.Codex_test!App' },
        [pscustomobject]@{ Name = 'Other'; AppID = 'Other.App!App' }
    )
    Assert-Equal $resolvedAppId 'OpenAI.Codex_test!App' 'official app resolver chooses the ChatGPT MSIX entry'
    $ambiguousAppRejected = $false
    try { $null = Resolve-CodexStoreAppId -Applications @([pscustomobject]@{ Name='ChatGPT'; AppID='OpenAI.Codex_a!App' },[pscustomobject]@{ Name='ChatGPT'; AppID='OpenAI.Codex_b!App' }) } catch { $ambiguousAppRejected = $true }
    Assert-True $ambiguousAppRejected 'official app resolver refuses ambiguous installations'

    $legacyModuleText = [IO.File]::ReadAllText((Join-Path $sourceRoot 'src\CodexProfiles\CodexProfiles.psm1'), [Text.Encoding]::UTF8)
    Assert-True ($legacyModuleText.Contains('Local\CodexProfiles.AccountSwitcher')) 'legacy launcher uses the same cross-process auth mutex'
    Assert-True (-not $legacyModuleText.Contains('Local\CodexProfiles.SharedHome.AuthSwap')) 'legacy launcher no longer uses an independent auth mutex'

    $invalidAccountsPath = Join-Path $testRoot 'invalid-accounts.json'
    [IO.File]::WriteAllText($invalidAccountsPath, '{"Version":1,"Accounts":[{"Key":"..\\outside","Name":"Bad"}]}')
    $invalidAccountKeyRejected = $false
    try { $null = Get-CodexAccounts -Path $invalidAccountsPath } catch { $invalidAccountKeyRejected = $true }
    Assert-True $invalidAccountKeyRejected 'account list rejects path traversal keys'

    # New PowerShell files with non-ASCII UI text carry a UTF-8 BOM for Windows PowerShell 5.1.
    foreach ($relative in @('src\CodexProfiles\CodexSwitcherCore.psm1','scripts\windows\Start-CodexAccountSwitcher.ps1','scripts\windows\Switch-CodexDesktopAccount.ps1','scripts\windows\Install-CodexDesktopProfiles.ps1','tests\CodexSwitcherUi.Tests.ps1')) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $sourceRoot $relative))
        Assert-True ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) "UTF-8 BOM protects PS 5.1 text in $relative"
    }

    foreach ($relative in @('src\CodexProfiles\CodexSwitcherCore.psm1','scripts\windows\Start-CodexAccountSwitcher.ps1','scripts\windows\Switch-CodexDesktopAccount.ps1','scripts\windows\Install-CodexDesktopProfiles.ps1','src\CodexProfiles\CodexProfiles.psm1','tests\CodexSwitcherUi.Tests.ps1')) {
        $tokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $sourceRoot $relative), [ref]$tokens, [ref]$parseErrors) | Out-Null
        Assert-Equal $parseErrors.Count 0 "PowerShell 5.1 parser accepts $relative"
    }

    # Credential and backup files are excluded by Git inside an isolated synthetic repository.
    $gitRoot = Join-Path $testRoot 'git-check'
    New-Item -ItemType Directory -Path $gitRoot -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $sourceRoot '.gitignore') -Destination (Join-Path $gitRoot '.gitignore')
    & git -C $gitRoot init --quiet
    Assert-Equal $LASTEXITCODE 0 'temporary fixture repository initializes'
    New-Item -ItemType Directory -Path (Join-Path $gitRoot 'auth-swap\backups') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $gitRoot 'auth-swap\quarantine') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $gitRoot '.portable-import') -Force | Out-Null
    foreach($relative in @('auth.json','auth-swap\backups\work-previous-auth.json','auth-swap\quarantine\removed-auth.json','auth-swap\transaction.json','export.codexaccounts','.portable-import\accounts-before.json')) {
        [IO.File]::WriteAllText((Join-Path $gitRoot $relative), '{"token":"synthetic-only"}')
        & git -C $gitRoot check-ignore --quiet -- $relative
        Assert-Equal $LASTEXITCODE 0 "Git ignores $relative"
    }

    'PASS: account-switcher behavior suite'
}
finally {
    Remove-Module CodexSwitcherCore -ErrorAction SilentlyContinue
    $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
    $tempPrefix = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    if ($resolvedTestRoot.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase) -and $env:CODEX_KEEP_TEST_FIXTURES -ne '1') {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    } elseif ($resolvedTestRoot.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Output "Synthetic test fixtures preserved at $resolvedTestRoot"
    }
}
