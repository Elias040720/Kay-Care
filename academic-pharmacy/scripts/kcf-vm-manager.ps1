<#
.SYNOPSIS
  Kay Care Farmacia - aplicacion de gerenciamiento de la maquina virtual en Azure.

.DESCRIPTION
  Menu interactivo (o -Accion para usarlo sin menu) que administra la VM de la
  tienda con Azure CLI dentro de Docker (sin instalar nada en Windows):
  ciclo de vida (encender, apagar, reiniciar, cambiar tamano, snapshot),
  monitoreo (Azure Monitor y contenedores), escalado de la API, prueba de
  tolerancia a fallas, respaldos en Blob Storage y vista de la base de datos.

  La sesion de Azure vive en el volumen Docker "kcf-azure-cli". Si caduca:
    docker run --rm -it -v kcf-azure-cli:/root/.azure mcr.microsoft.com/azure-cli:2.91.0 az login --use-device-code --scope https://management.core.windows.net//.default --claims-challenge eyJhY2Nlc3NfdG9rZW4iOnsiYWNycyI6eyJlc3NlbnRpYWwiOnRydWUsInZhbHVlcyI6WyJwMSJdfX19
    (la claims-challenge obliga a pedir MFA, que Azure exige para crear o cambiar recursos)

.EXAMPLE
  .\scripts\kcf-vm-manager.ps1
.EXAMPLE
  .\scripts\kcf-vm-manager.ps1 -Accion estado
  .\scripts\kcf-vm-manager.ps1 -Accion escalar -Replicas 3
#>
[CmdletBinding()]
param(
    [ValidateSet('menu', 'estado', 'encender', 'apagar', 'reiniciar', 'tamano', 'metricas', 'contenedores',
        'escalar', 'fallas', 'respaldo', 'respaldos', 'restaurar', 'bd', 'snapshot', 'alertas', 'instalar')]
    [string]$Accion = 'menu',
    [ValidateRange(1, 4)][int]$Replicas = 2,
    [string]$Tamano = '',
    [string]$ResourceGroup = 'kaycare-farmacia-expo-rg',
    [string]$VmName = 'kcf-expo-vm'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$AzImage = 'mcr.microsoft.com/azure-cli:2.91.0'
$AzVolume = 'kcf-azure-cli'
$Root = Split-Path -Parent $PSScriptRoot   # academic-pharmacy/

function Write-Title([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }

function Invoke-Az {
    # Sin param(): con un bloque param los -g/-n/-o de az chocan con los parametros comunes de PowerShell.
    $AzArgs = $args
    $ErrorActionPreference = 'Continue'   # en PowerShell 5.1, stderr de un .exe con 2>&1 no debe detener el script
    $out = & docker run --rm -v "${AzVolume}:/root/.azure" $AzImage az @AzArgs 2>&1
    $code = $LASTEXITCODE
    $text = ($out | ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^WARNING:' }) -join "`n"
    if ($code -ne 0) {
        if ($text -match 'AADSTS|az login|MFA|expired') {
            throw "La sesion de Azure caduco o necesita MFA. Ejecuta:`n  docker run --rm -it -v ${AzVolume}:/root/.azure $AzImage az login --use-device-code --scope https://management.core.windows.net//.default --claims-challenge eyJhY2Nlc3NfdG9rZW4iOnsiYWNycyI6eyJlc3NlbnRpYWwiOnRydWUsInZhbHVlcyI6WyJwMSJdfX19"
        }
        throw "Azure CLI fallo:`n$text"
    }
    return $text
}

function Invoke-InVm([string]$Command) {
    Write-Host "  (ejecutando dentro de la VM con 'az vm run-command'; tarda ~20-40 s)" -ForegroundColor DarkGray
    $msg = Invoke-Az vm run-command invoke -g $ResourceGroup -n $VmName --command-id RunShellScript `
        --scripts $Command --query 'value[0].message' -o tsv
    $msg = $msg -replace 'Enable succeeded:\s*', '' -replace '\[stdout\]\s*', '' -replace '\[stderr\]\s*$', ''
    Write-Host $msg.TrimEnd()
}

function Get-PowerState {
    return (Invoke-Az vm get-instance-view -g $ResourceGroup -n $VmName `
            --query "instanceView.statuses[?starts_with(code,'PowerState/')].displayStatus | [0]" -o tsv).Trim()
}

function Assert-Running {
    $state = Get-PowerState
    if ($state -ne 'VM running') { throw "La VM esta '$state'. Enciendela primero (opcion 2)." }
}

function Show-Estado {
    Write-Title 'Estado de la maquina virtual'
    $json = Invoke-Az vm show -d -g $ResourceGroup -n $VmName --query `
        '{estado:powerState, tamano:hardwareProfile.vmSize, region:location, ip_publica:publicIps, ip_privada:privateIps, fqdn:fqdns, imagen:storageProfile.imageReference.offer, disco_tipo:storageProfile.osDisk.managedDisk.storageAccountType, disco_nombre:storageProfile.osDisk.name, identidad:identity.type}' -o json
    $vm = $json | ConvertFrom-Json
    $vm | Format-List | Out-String | Write-Host
    $gb = (Invoke-Az disk show -g $ResourceGroup -n $vm.disco_nombre --query diskSizeGB -o tsv).Trim()
    Write-Host "  Disco del sistema: $gb GB ($($vm.disco_tipo))"
    $shutdown = Invoke-Az resource show -g $ResourceGroup --resource-type Microsoft.DevTestLab/schedules `
        -n "shutdown-computevm-$VmName" --query 'properties.dailyRecurrence.time' -o tsv
    Write-Host "  Apagado automatico diario: $shutdown UTC (23:59 hora de Lima)"
    if ($vm.fqdn) { Write-Host "  Tienda: http://$($vm.fqdn)" -ForegroundColor Green }
}

function Set-Power([string]$Op) {
    switch ($Op) {
        'encender' { Write-Title 'Encendiendo la VM'; Invoke-Az vm start -g $ResourceGroup -n $VmName -o none | Out-Null }
        'apagar' {
            Write-Title 'Apagando y desasignando la VM (deja de cobrar computo)'
            Invoke-Az vm deallocate -g $ResourceGroup -n $VmName -o none | Out-Null
        }
        'reiniciar' { Write-Title 'Reiniciando la VM'; Invoke-Az vm restart -g $ResourceGroup -n $VmName -o none | Out-Null }
    }
    Write-Host "  Estado actual: $(Get-PowerState)" -ForegroundColor Green
    if ($Op -ne 'apagar') { Write-Host '  La tienda vuelve sola en 1-2 minutos (Docker reinicia los contenedores).' }
}

function Set-Tamano([string]$Size) {
    Write-Title 'Escalado vertical (cambiar el tamano de la VM)'
    $opciones = [ordered]@{
        '1' = @('Standard_B2ats_v2', '2 vCPU, 1 GiB  - incluida en las 750 h gratuitas (actual)')
        '2' = @('Standard_B2s', '2 vCPU, 4 GiB  - ~US$ 0,05/h')
        '3' = @('Standard_B2ms', '2 vCPU, 8 GiB  - ~US$ 0,09/h')
    }
    if (-not $Size) {
        $opciones.GetEnumerator() | ForEach-Object { Write-Host ("  {0}) {1,-18} {2}" -f $_.Key, $_.Value[0], $_.Value[1]) }
        $k = Read-Host '  Elige (Enter para cancelar)'
        if (-not $opciones.Contains($k)) { Write-Host '  Cancelado.'; return }
        $Size = $opciones[$k][0]
    }
    Write-Host "  Cambiando a $Size (la VM se reinicia)..."
    Invoke-Az vm resize -g $ResourceGroup -n $VmName --size $Size -o none | Out-Null
    Write-Host "  Listo. Tamano actual: $((Invoke-Az vm show -g $ResourceGroup -n $VmName --query hardwareProfile.vmSize -o tsv).Trim())" -ForegroundColor Green
}

function Show-Metricas {
    Write-Title 'Azure Monitor - metricas de la VM (ultima hora, promedio cada 5 min)'
    $id = (Invoke-Az vm show -g $ResourceGroup -n $VmName --query id -o tsv).Trim()
    foreach ($m in @('Percentage CPU', 'Available Memory Bytes', 'Network In Total', 'Network Out Total')) {
        $agg = if ($m -like 'Network*') { 'Total' } else { 'Average' }
        $raw = Invoke-Az monitor metrics list --resource $id --metric $m --interval PT5M --aggregation $agg `
            --offset 1h -o json | ConvertFrom-Json
        $key = $agg.ToLower()
        $nums = @(foreach ($d in @($raw.value[0].timeseries | ForEach-Object { $_.data })) {
                $p = $d.PSObject.Properties[$key]
                if ($p -and $null -ne $p.Value) { [double]$p.Value }
            })
        if (-not $nums) { Write-Host ("  {0,-24} sin datos (VM apagada?)" -f $m); continue }
        $last = $nums[-1]
        $fmt = switch -Wildcard ($m) {
            'Percentage*' { '{0:N1} %' -f $last }
            'Available*' { '{0:N0} MB' -f ($last / 1MB) }
            default { '{0:N1} KB' -f ($last / 1KB) }
        }
        $bars = ($nums | Select-Object -Last 12 | ForEach-Object {
                $max = ($nums | Measure-Object -Maximum).Maximum; if ($max -le 0) { $max = 1 }
                ' _.-=+*#'[[math]::Min(7, [int](7 * $_ / $max))] }) -join ''
        Write-Host ("  {0,-24} ultimo: {1,-12} tendencia: [{2}]" -f $m, $fmt, $bars)
    }
}

function Show-Alertas {
    Write-Title 'Alertas de Azure Monitor'
    Invoke-Az monitor metrics alert list -g $ResourceGroup --query `
        '[].{alerta:name, activa:enabled, severidad:severity, condicion:criteria.allOf[0].metricName, umbral:criteria.allOf[0].threshold}' -o table | Write-Host
}

function New-Snapshot {
    Write-Title 'Snapshot incremental del disco del sistema'
    $disk = (Invoke-Az vm show -g $ResourceGroup -n $VmName --query storageProfile.osDisk.managedDisk.id -o tsv).Trim()
    $name = "kcf-snap-$(Get-Date -Format yyyyMMdd-HHmm)"
    Invoke-Az snapshot create -g $ResourceGroup -n $name --source $disk --incremental true --sku Standard_LRS `
        --tags proyecto=kaycare-farmacia -o none | Out-Null
    Invoke-Az snapshot list -g $ResourceGroup --query '[].{snapshot:name, GB:diskSizeGb, creado:timeCreated}' -o table | Write-Host
    Write-Host '  Un snapshot incremental cobra solo los GB cambiados (centavos). Borralo cuando no lo necesites:' -ForegroundColor Yellow
    Write-Host "  docker run --rm -v ${AzVolume}:/root/.azure $AzImage az snapshot delete -g $ResourceGroup -n $name"
}

function Install-Tools {
    Write-Title 'Instalando/actualizando las herramientas de operacion en la VM'
    $sa = (Invoke-Az storage account list -g $ResourceGroup --query "[?tags.uso=='exposicion-academica'].name | [0]" -o tsv).Trim()
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "kcf-tools-$PID"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        $tgz = Join-Path $tmp 'tools.tgz'
        & tar -czf $tgz -C (Join-Path $Root 'infra') vm
        $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($tgz))
        $script = "set -e`nrm -rf /opt/kcf-tools && mkdir -p /opt/kcf-tools`necho '$b64' | base64 -d | tar -xz -C /opt/kcf-tools`nsed -i 's/\r$//' /opt/kcf-tools/vm/bin/* /opt/kcf-tools/vm/*.sh /opt/kcf-tools/vm/*.sql`nKCF_STORAGE_ACCOUNT='$sa' bash /opt/kcf-tools/vm/install-tools.sh`n"
        [IO.File]::WriteAllText((Join-Path $tmp 'install.sh'), $script.Replace("`r", ''))
        Write-Host '  (ejecutando dentro de la VM; tarda ~30 s)' -ForegroundColor DarkGray
        $ErrorActionPreference = 'Continue'
        $out = & docker run --rm -v "${AzVolume}:/root/.azure" -v "${tmp}:/work" $AzImage az vm run-command invoke `
            -g $ResourceGroup -n $VmName --command-id RunShellScript --scripts '@/work/install.sh' --query 'value[0].message' -o tsv 2>&1
        ($out | ForEach-Object { "$_" }) -join "`n" -replace 'Enable succeeded:\s*', '' -replace '\[stdout\]\s*', '' | Write-Host
    }
    finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

function Invoke-Accion([string]$A) {
    switch ($A) {
        'estado' { Show-Estado }
        'encender' { Set-Power 'encender' }
        'apagar' { Set-Power 'apagar' }
        'reiniciar' { Set-Power 'reiniciar' }
        'tamano' { Set-Tamano $Tamano }
        'metricas' { Show-Metricas }
        'alertas' { Show-Alertas }
        'snapshot' { New-Snapshot }
        'instalar' { Assert-Running; Install-Tools }
        'contenedores' { Write-Title 'Contenedores y recursos dentro de la VM'; Assert-Running; Invoke-InVm 'kcf-status' }
        'escalar' { Write-Title "Escalado horizontal de la API a $Replicas replica(s)"; Assert-Running; Invoke-InVm "kcf-scale $Replicas" }
        'fallas' { Write-Title 'Prueba de tolerancia a fallas'; Assert-Running; Invoke-InVm 'kcf-chaos' }
        'respaldo' { Write-Title 'Respaldo de PostgreSQL a Azure Blob Storage'; Assert-Running; Invoke-InVm 'kcf-backup' }
        'respaldos' { Write-Title 'Respaldos guardados en Azure Blob Storage'; Assert-Running; Invoke-InVm 'kcf-backup --listar' }
        'restaurar' { Write-Title 'Prueba de restauracion (base temporal)'; Assert-Running; Invoke-InVm 'kcf-restore-test' }
        'bd' { Write-Title 'Base de datos de la tienda'; Assert-Running; Invoke-InVm 'kcf-db-ver' }
    }
}

if ($Accion -ne 'menu') { Invoke-Accion $Accion; return }

$menu = [ordered]@{
    '1' = @('estado', 'Estado de la VM');                 '2' = @('encender', 'Encender')
    '3' = @('apagar', 'Apagar (desasignar)');             '4' = @('reiniciar', 'Reiniciar')
    '5' = @('tamano', 'Cambiar tamano (vertical)');      '6' = @('metricas', 'Metricas de Azure Monitor')
    '7' = @('alertas', 'Alertas configuradas');           '8' = @('contenedores', 'Contenedores y consumo')
    '9' = @('escalar', 'Escalar la API (horizontal)');   '10' = @('fallas', 'Prueba de tolerancia a fallas')
    '11' = @('respaldo', 'Respaldar BD a Blob Storage'); '12' = @('respaldos', 'Listar respaldos')
    '13' = @('restaurar', 'Probar restauracion');        '14' = @('bd', 'Ver la base de datos')
    '15' = @('snapshot', 'Snapshot del disco');          '16' = @('instalar', 'Instalar herramientas en la VM')
}
while ($true) {
    Write-Host ''
    Write-Host '  KAY CARE FARMACIA - GERENCIAMIENTO DE LA MAQUINA VIRTUAL' -ForegroundColor Green
    Write-Host "  $VmName  ($ResourceGroup)" -ForegroundColor DarkGray
    $keys = @($menu.Keys)
    for ($i = 0; $i -lt $keys.Count; $i += 2) {
        $l = $keys[$i]; $line = '  {0,3}) {1,-32}' -f $l, $menu[$l][1]
        if ($i + 1 -lt $keys.Count) { $r = $keys[$i + 1]; $line += ' {0,3}) {1}' -f $r, $menu[$r][1] }
        Write-Host $line
    }
    Write-Host '    0) Salir'
    $k = Read-Host '  Opcion'
    if ($k -eq '0' -or $k -eq '') { break }
    if (-not $menu.Contains($k)) { continue }
    if ($menu[$k][0] -eq 'escalar') { $Replicas = [int](Read-Host '  Replicas (1-4)') }
    try { Invoke-Accion $menu[$k][0] } catch { Write-Host "  ERROR: $($_.Exception.Message)" -ForegroundColor Red }
}
