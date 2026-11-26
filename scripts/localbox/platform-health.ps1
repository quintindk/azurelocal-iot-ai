# Run elevated on the Windows outer Hyper-V host via the private management path.
# Inspect is read-only. RepairMoc adds one missing physical node from a healthy peer.
[CmdletBinding()]
param(
    [ValidateSet('Inspect', 'RepairMoc')][string]$Action = 'Inspect',
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$')][string]$ClusterName,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$')][string]$MocLocation,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9-]{0,14}$')][string]$Peer,
    [Parameter(Mandatory)][string]$NodeList,
    [string]$Target,
    [string]$IntentId,
    [PSCredential]$NodeCredential,
    [string]$SmbGuest,
    [string]$SmbShare,
    [PSCredential]$SmbCredential
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$nodes = @($NodeList.Split(',') | ForEach-Object { $_.Trim().ToUpperInvariant() } | Sort-Object -Unique)
if ($nodes.Count -lt 2 -or @($nodes | Where-Object { $_ -notmatch '^[A-Z0-9][A-Z0-9-]{0,14}$' }).Count -or $Peer -notin $nodes) {
    throw 'Specify the complete HCI node set and an expected peer VM, with exact DNS labels.'
}
if ($Action -eq 'RepairMoc' -and ($Target -notin $nodes -or $Target -ieq $Peer -or $IntentId -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{4,63}$')) {
    throw 'Repair requires one explicit target, a different peer and a reviewed intent ID.'
}
if (([bool]$SmbGuest -ne [bool]$SmbShare) -or ($SmbGuest -and $SmbGuest -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]{0,14}$')) {
    throw 'Specify one exact SMB server guest and share together.'
}

function Read-Guest([string]$Name) {
    $guest = Get-VM -Name $Name
    if ($guest.Name -ine $Name -or $guest.State.ToString() -ne 'Running') { throw "Expected running VM: $Name" }
    $guest
}
function Open-Guest($Guest, [PSCredential]$Credential) {
    New-PSSession -VMId $Guest.Id -Credential $Credential
}
function Read-Cluster($Session) {
    Invoke-Command -Session $Session -ArgumentList $ClusterName, $Peer, $MocLocation -ScriptBlock {
        param($ExpectedCluster, $ExpectedPeer, $Location)
        $ErrorActionPreference = 'Stop'
        if ((Get-Cluster).Name -ine $ExpectedCluster -or $env:COMPUTERNAME -ine $ExpectedPeer) { throw 'Wrong HCI cluster or peer identity' }
        $pool = @(Get-StoragePool -IsPrimordial $false | Where-Object { $_.FriendlyName -like 'S2D*' -or $_.FriendlyName -like 'SU1_*' })
        if ($pool.Count -ne 1) { throw 'Expected exactly one S2D or SU1 storage pool' }
        Import-Module Moc -ErrorAction Stop
        function Read-MemberNames($Value) {
            if ($Value -is [Collections.IList]) {
                foreach ($item in $Value) { Read-MemberNames $item }
            } else {
                if (!$Value -or !$Value.name -or $Value.location -cne $Location) { throw 'Incomplete MOC membership identity' }
                $Value.name.ToUpperInvariant()
            }
        }
        $membership = @(Read-MemberNames (Get-MocNode -location $Location -timeoutSeconds 30) | Sort-Object -Unique)
        [ordered]@{
            nodes = @(Get-ClusterNode | Sort-Object Name | ForEach-Object { @{ name = $_.Name.ToUpperInvariant(); state = $_.State.ToString() } })
            mocMembers = $membership
            pool = @{ health = $pool[0].HealthStatus.ToString(); sizeBytes = $pool[0].Size; allocatedBytes = $pool[0].AllocatedSize }
            disks = @($pool[0] | Get-PhysicalDisk | ForEach-Object { @{ health = $_.HealthStatus.ToString(); operational = @($_.OperationalStatus | ForEach-Object { $_.ToString() }) } })
            csvs = @(Get-ClusterSharedVolume | ForEach-Object { @{
                name = $_.Name; state = $_.State.ToString(); owner = $_.OwnerNode.Name
                volumes = @($_.SharedVolumeInfo | ForEach-Object { @{ path = $_.FriendlyVolumeName; sizeBytes = $_.Partition.Size; freeBytes = $_.Partition.FreeSpace } })
            } })
            pendingStorageJobs = @(Get-StorageJob | Where-Object JobState -NotIn @('Completed', 'Terminated') | ForEach-Object { @{ name = $_.Name; state = $_.JobState.ToString() } })
        }
    }
}
function Check-Identity($State) {
    if ((($State.nodes.name | Sort-Object) -join ',') -ne ($nodes -join ',')) { throw 'Windows cluster node set differs from the requested node set' }
    if (@($State.mocMembers | Where-Object { $_ -notin $nodes }).Count) { throw 'Unexpected MOC member' }
}
function Save-Intent([string]$Path, $State) {
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $file = [IO.FileStream]::new($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Depth 6))
            $file.Write($bytes, 0, $bytes.Length)
            $file.Flush($true)
        } finally { $file.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

$session = $null
$smbSession = $null
$mutex = $null
$locked = $false
try {
    if (!$NodeCredential) { $NodeCredential = Get-Credential -Message 'Existing administrator credential valid on the specified HCI nodes' }
    if (!$NodeCredential) { throw 'HCI credentials were not supplied' }
    if ($Action -eq 'RepairMoc') {
        $mutex = [Threading.Mutex]::new($false, 'Global\GovernedLocalBoxMocRepair')
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another MOC repair is running on this outer host' }
    }
    $peerVm = Read-Guest $Peer
    $session = Open-Guest $peerVm $NodeCredential
    $cluster = Read-Cluster $session
    Check-Identity $cluster
    $missing = @($nodes | Where-Object { $_ -notin $cluster.mocMembers })
    $effect = 'none'
    if ($Action -eq 'RepairMoc') {
        $Target = $Target.ToUpperInvariant()
        if ($Peer -notin $cluster.mocMembers -or $cluster.pool.health -ne 'Healthy' -or
            @($cluster.nodes | Where-Object state -NE 'Up').Count -or !$cluster.csvs.Count -or
            @($cluster.csvs | Where-Object state -NE 'Online').Count -or $cluster.pendingStorageJobs.Count) {
            throw 'Repair requires a surviving MOC peer, healthy S2D pool, online CSVs and no active storage jobs'
        }
        $targetVm = Read-Guest $Target
        # Pre-provision an administrator-only directory outside user profile/repositories.
        # Refuse implicit creation or following a reparse point for the operation ledger.
        $root = Join-Path $env:ProgramData 'GovernedLocalBox\Operations'
        $dir = Get-Item -LiteralPath $root
        if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'A protected, local operation directory is required' }
        $path = Join-Path $root ("moc-$ClusterName-$MocLocation-$Target-$($targetVm.Id).json")
        $prior = $null
        if (Test-Path -LiteralPath $path) {
            if ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Operation record must be a local regular file' }
            $prior = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            if ($prior.cluster -ine $ClusterName -or $prior.location -cne $MocLocation -or $prior.target -ine $Target -or $prior.targetVmId -ne $targetVm.Id.ToString()) { throw 'Operation record scope differs' }
        }
        if ($Target -in $cluster.mocMembers) {
            if ($prior -and $prior.status -ne 'observed-present') {
                $prior.status = 'observed-present'
                $prior.observedAt = [DateTime]::UtcNow.ToString('o')
                Save-Intent $path $prior
            }
            $effect = 'already-present'
        } else {
            if ($prior) { throw 'Prior intent exists. Inspect the cluster and reconcile the operation record separately before attempting another repair.' }
            $targetSession = Open-Guest $targetVm $NodeCredential
            try {
                Invoke-Command -Session $targetSession -ArgumentList $Target -ScriptBlock {
                    param($ExpectedTarget)
                    if ($env:COMPUTERNAME -ine $ExpectedTarget -or
                        @(Get-Service -Name 'mochostagent','wssdagent' -ErrorAction Stop | Where-Object Status -NE 'Running').Count) {
                        throw 'Expected target HCI guest and running node agents; repair agents separately'
                    }
                } -ErrorAction Stop
            } finally { Remove-PSSession $targetSession }
            $intent = [ordered]@{ id = $IntentId; cluster = $ClusterName; location = $MocLocation; peer = $Peer; target = $Target
                targetVmId = $targetVm.Id.ToString(); action = 'New-MocPhysicalNode'; status = 'pending';
                requestedAt = [DateTime]::UtcNow.ToString('o'); observedAt = $null }
            Save-Intent $path $intent
            Invoke-Command -Session $session -ArgumentList $Target, $Peer, $MocLocation, $ClusterName -ScriptBlock {
                param($TargetName, $PeerName, $Location, $ExpectedCluster)
                $ErrorActionPreference = 'Stop'
                if ($env:COMPUTERNAME -ine $PeerName -or $env:COMPUTERNAME -ieq $TargetName -or (Get-Cluster).Name -ine $ExpectedCluster) { throw 'MOC add requires the independently identified surviving peer' }
                Import-Module Moc -ErrorAction Stop
                $members = @(Get-MocNode -location $Location -timeoutSeconds 30 | ForEach-Object { $_ } | ForEach-Object { $_.name })
                if ($PeerName -notin $members) { throw 'Peer membership no longer confirmed' }
                if ($TargetName -notin $members) { New-MocPhysicalNode -NodeName $TargetName | Out-Null }
            } -ErrorAction Stop
            $cluster = Read-Cluster $session
            Check-Identity $cluster
            if ($Target -notin $cluster.mocMembers) { throw 'Membership has not converged. The retained pending intent forbids automatic retries.' }
            $intent.status = 'observed-present'
            $intent.observedAt = [DateTime]::UtcNow.ToString('o')
            Save-Intent $path $intent
            $missing = @($nodes | Where-Object { $_ -notin $cluster.mocMembers })
            $effect = 'observed-present'
        }
    }
    $smb = $null
    if ($SmbGuest) {
        if (!$SmbCredential) { $SmbCredential = Get-Credential -Message 'Existing SMB server administrator credential' }
        if (!$SmbCredential) { throw 'SMB server credentials were not supplied' }
        $smbSession = Open-Guest (Read-Guest $SmbGuest) $SmbCredential
        $smb = Invoke-Command -Session $smbSession -ArgumentList $SmbGuest, $SmbShare -ScriptBlock {
            param($Guest, $ShareName)
            $ErrorActionPreference = 'Stop'
            if ($env:COMPUTERNAME -ine $Guest) { throw 'Wrong SMB server identity' }
            $share = @(Get-SmbShare -Name $ShareName -ErrorAction Stop)
            if ($share.Count -ne 1 -or $share[0].Name -ine $ShareName) { throw 'Expected one exact SMB share' }
            $server = Get-SmbServerConfiguration
            @{
                name = $share[0].Name; pathPresent = (Test-Path -LiteralPath $share[0].Path)
                shareEncryptionEnabled = [bool]$share[0].EncryptData; smb1Enabled = [bool]$server.EnableSMB1Protocol
                rejectsUnencrypted = [bool]$server.RejectUnencryptedAccess
                sessionDialects = @(Get-SmbSession | Select-Object -ExpandProperty Dialect -Unique)
            }
        }
    }
    [ordered]@{ action = $Action; cluster = $cluster; missingMocMembers = $missing; repairEffect = $effect; smb = $smb;
        smbCsiDriver = 'smb.csi.akshci.com'; observedAt = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json -Depth 10
} finally {
    if ($smbSession) { Remove-PSSession $smbSession }
    if ($session) { Remove-PSSession $session }
    if ($locked) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
